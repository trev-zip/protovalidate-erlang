%% @doc CEL timestamps and durations: parsing, formatting, arithmetic within
%% their ranges, and the calendar fields of a timestamp in a time zone.
%%
%% Both are nanosecond counts: a timestamp since the Unix epoch, from
%% 0001-01-01T00:00:00Z to 9999-12-31T23:59:59.999999999Z, and a duration
%% within 10000 years either way, as `google.protobuf.Timestamp' and
%% `google.protobuf.Duration' allow.
-module(cel_expr_time).

-export([
    parse_timestamp/1,
    format_timestamp/1,
    parse_duration/1,
    format_duration/1,
    timestamp/1,
    duration/1,
    timestamp_field/3,
    duration_field/2,
    floor_div/2
]).

-define(NANOS, 1000000000).
%% Seconds from 0000-01-01 (the Gregorian calendar's day 0) to the Unix epoch.
-define(EPOCH, 62167219200).
-define(MIN_TIMESTAMP, -62135596800 * ?NANOS).
-define(MAX_TIMESTAMP, (253402300799 * ?NANOS + 999999999)).
-define(MAX_DURATION, (315576000000 * ?NANOS + 999999999)).

%% @doc A timestamp, or an error when it is out of range.
-spec timestamp(integer()) -> {timestamp, integer()}.
timestamp(Nanos) when Nanos >= ?MIN_TIMESTAMP, Nanos =< ?MAX_TIMESTAMP -> {timestamp, Nanos};
timestamp(_) -> cel_expr_value:error(<<"timestamp out of range">>).

%% @doc A duration, or an error when it is out of range.
-spec duration(integer()) -> {duration, integer()}.
duration(Nanos) when abs(Nanos) =< ?MAX_DURATION -> {duration, Nanos};
duration(_) -> cel_expr_value:error(<<"duration out of range">>).

%%% Timestamps

%% @doc Parses an RFC 3339 timestamp, such as `2009-02-13T23:31:30Z' or
%% `2009-02-13T15:31:30.5-08:00'.
-spec parse_timestamp(binary()) -> {timestamp, integer()}.
parse_timestamp(
    <<Y:4/binary, $-, Mo:2/binary, $-, D:2/binary, T, H:2/binary, $:, Mi:2/binary, $:, S:2/binary,
        Rest/binary>> = Text
) when T =:= $T; T =:= $t ->
    try
        [Year, Month, Day, Hour, Minute, Second] = [digits(F) || F <- [Y, Mo, D, H, Mi, S]],
        {Frac, Zone} = fraction(Rest),
        Offset = zone_offset(Zone),
        true = calendar:valid_date(Year, Month, Day),
        true = Hour < 24 andalso Minute < 60 andalso Second < 60,
        Seconds =
            calendar:datetime_to_gregorian_seconds({{Year, Month, Day}, {Hour, Minute, Second}}) -
                ?EPOCH - Offset,
        timestamp(Seconds * ?NANOS + Frac)
    catch
        error:_ -> bad_timestamp(Text)
    end;
parse_timestamp(Text) ->
    bad_timestamp(Text).

-spec bad_timestamp(binary()) -> no_return().
bad_timestamp(Text) ->
    cel_expr_value:error(<<"invalid timestamp: '", Text/binary, "'">>).

digits(Bin) ->
    true = lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Bin)),
    binary_to_integer(Bin).

%% The nanoseconds of a fraction of a second, if there is one, and the zone
%% after it.
fraction(<<$., Rest/binary>>) ->
    {Digits, Zone} = lists:splitwith(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Rest)),
    true = Digits =/= [] andalso length(Digits) =< 9,
    Padded = Digits ++ lists:duplicate(9 - length(Digits), $0),
    {list_to_integer(Padded), list_to_binary(Zone)};
fraction(Zone) ->
    {0, Zone}.

%% @doc Formats a timestamp in UTC as RFC 3339, with as many fractional
%% digits as it needs.
-spec format_timestamp(integer()) -> binary().
format_timestamp(Nanos) ->
    Seconds = floor_div(Nanos, ?NANOS),
    Frac = Nanos - Seconds * ?NANOS,
    {{Y, Mo, D}, {H, Mi, S}} = calendar:gregorian_seconds_to_datetime(Seconds + ?EPOCH),
    Date = io_lib:format("~4..0b-~2..0b-~2..0bT~2..0b:~2..0b:~2..0b", [Y, Mo, D, H, Mi, S]),
    iolist_to_binary([Date, fraction_text(Frac), $Z]).

fraction_text(0) ->
    [];
fraction_text(Frac) ->
    [$. | string:trim(io_lib:format("~9..0b", [Frac]), trailing, "0")].

%% @doc The calendar field `Field' of a timestamp in the time zone `Zone':
%% `UTC', a fixed offset such as `+05:30', or `undefined' for UTC.
-spec timestamp_field(binary(), integer(), binary() | undefined) -> integer().
timestamp_field(Field, Nanos, Zone) ->
    Seconds = floor_div(Nanos, ?NANOS),
    Offset =
        case Zone of
            undefined -> 0;
            _ -> zone_offset(Zone, Seconds)
        end,
    {{Y, Mo, D} = Date, {H, Mi, S}} = calendar:gregorian_seconds_to_datetime(
        Seconds + Offset + ?EPOCH
    ),
    case Field of
        <<"getFullYear">> ->
            Y;
        <<"getMonth">> ->
            Mo - 1;
        <<"getDate">> ->
            D;
        <<"getDayOfMonth">> ->
            D - 1;
        <<"getDayOfWeek">> ->
            calendar:day_of_the_week(Date) rem 7;
        <<"getDayOfYear">> ->
            calendar:date_to_gregorian_days(Date) - calendar:date_to_gregorian_days(Y, 1, 1);
        <<"getHours">> ->
            H;
        <<"getMinutes">> ->
            Mi;
        <<"getSeconds">> ->
            S;
        <<"getMilliseconds">> ->
            (Nanos - Seconds * ?NANOS) div 1000000
    end.

%% The offset from UTC of a time zone at an instant, in seconds: a fixed
%% offset (`+05:30', or `05:30'), or an IANA zone.
zone_offset(Zone, UnixSeconds) ->
    case fixed_offset(Zone) of
        {ok, Offset} ->
            Offset;
        error ->
            case cel_expr_tz:offset(Zone, UnixSeconds) of
                {ok, Offset} -> Offset;
                error -> unknown_zone(Zone)
            end
    end.

%% The offset from UTC of an RFC 3339 zone, `Z' or `+05:30', in seconds.
zone_offset(<<S, _/binary>> = Zone) when S =:= $+; S =:= $-; S =:= $Z; S =:= $z ->
    case fixed_offset(Zone) of
        {ok, Offset} -> Offset;
        error -> unknown_zone(Zone)
    end;
zone_offset(Zone) ->
    unknown_zone(Zone).

fixed_offset(<<H:2/binary, $:, M:2/binary>>) ->
    fixed_offset(<<$+, H/binary, $:, M/binary>>);
fixed_offset(Zone) when Zone =:= <<"Z">>; Zone =:= <<"z">>; Zone =:= <<"UTC">> ->
    {ok, 0};
fixed_offset(<<Sign, H:2/binary, $:, M:2/binary>>) when Sign =:= $+; Sign =:= $- ->
    try
        Hours = digits(H),
        Minutes = digits(M),
        true = Hours < 24 andalso Minutes < 60,
        Offset = Hours * 3600 + Minutes * 60,
        case Sign of
            $+ -> {ok, Offset};
            $- -> {ok, -Offset}
        end
    catch
        error:_ -> error
    end;
fixed_offset(_Zone) ->
    error.

-spec unknown_zone(binary()) -> no_return().
unknown_zone(Zone) ->
    cel_expr_value:error(<<"unknown time zone: '", Zone/binary, "'">>).

%%% Durations

%% @doc Parses a duration as Go's `time.ParseDuration' does: a signed
%% sequence of decimal numbers with units, such as `1h30m' or `-1.5s'.
%% The units are `h', `m', `s', `ms', `us' (or `µs'), and `ns'.
-spec parse_duration(binary()) -> {duration, integer()}.
parse_duration(Text) ->
    {Sign, Rest} =
        case Text of
            <<$-, R/binary>> -> {-1, R};
            <<$+, R/binary>> -> {1, R};
            _ -> {1, Text}
        end,
    case Rest of
        <<"0">> ->
            {duration, 0};
        <<>> ->
            bad_duration(Text);
        _ ->
            try duration_parts(Rest, 0) of
                Nanos -> duration(Sign * Nanos)
            catch
                error:_ -> bad_duration(Text)
            end
    end.

-spec bad_duration(binary()) -> no_return().
bad_duration(Text) ->
    cel_expr_value:error(<<"invalid duration: '", Text/binary, "'">>).

duration_parts(<<>>, Acc) ->
    Acc;
duration_parts(Bin, Acc) ->
    {Int, Rest1} = take_digits(Bin),
    {Frac, Rest2} =
        case Rest1 of
            <<$., R/binary>> -> take_digits(R);
            _ -> {<<>>, Rest1}
        end,
    true = Int =/= <<>> orelse Frac =/= <<>>,
    {Unit, Rest3} = unit(Rest2),
    %% The part's value in nanoseconds, exactly, truncating what is below
    %% one.
    Whole = int_or_zero(Int) * Unit,
    Fraction = int_or_zero(Frac) * Unit div pow10(byte_size(Frac)),
    duration_parts(Rest3, Acc + Whole + Fraction).

take_digits(Bin) ->
    take_digits(Bin, 0).

take_digits(Bin, N) ->
    case Bin of
        <<_:N/binary, C, _/binary>> when C >= $0, C =< $9 -> take_digits(Bin, N + 1);
        _ -> split_binary(Bin, N)
    end.

int_or_zero(<<>>) -> 0;
int_or_zero(Digits) -> binary_to_integer(Digits).

pow10(N) -> pow10(N, 1).
pow10(0, Acc) -> Acc;
pow10(N, Acc) -> pow10(N - 1, Acc * 10).

unit(<<"ns", Rest/binary>>) -> {1, Rest};
unit(<<"us", Rest/binary>>) -> {1000, Rest};
unit(<<"µs"/utf8, Rest/binary>>) -> {1000, Rest};
unit(<<"μs"/utf8, Rest/binary>>) -> {1000, Rest};
unit(<<"ms", Rest/binary>>) -> {1000000, Rest};
unit(<<"s", Rest/binary>>) -> {?NANOS, Rest};
unit(<<"m", Rest/binary>>) -> {60 * ?NANOS, Rest};
unit(<<"h", Rest/binary>>) -> {3600 * ?NANOS, Rest}.

%% @doc Formats a duration as seconds, with as many fractional digits as it
%% needs: `1.5s', `-0.000000001s'.
-spec format_duration(integer()) -> binary().
format_duration(Nanos) ->
    Sign =
        case Nanos < 0 of
            true -> "-";
            false -> ""
        end,
    Abs = abs(Nanos),
    iolist_to_binary([Sign, integer_to_binary(Abs div ?NANOS), fraction_text(Abs rem ?NANOS), $s]).

%% @doc A field of a duration: its whole hours, minutes or seconds, or the
%% milliseconds of its last second, truncated toward zero.
-spec duration_field(binary(), integer()) -> integer().
duration_field(<<"getHours">>, Nanos) -> trunc_div(Nanos, 3600 * ?NANOS);
duration_field(<<"getMinutes">>, Nanos) -> trunc_div(Nanos, 60 * ?NANOS);
duration_field(<<"getSeconds">>, Nanos) -> trunc_div(Nanos, ?NANOS);
duration_field(<<"getMilliseconds">>, Nanos) -> Nanos rem 1000000000 div 1000000.

trunc_div(A, B) -> A div B.

%% @doc Integer division rounding toward negative infinity.
-spec floor_div(integer(), pos_integer()) -> integer().
floor_div(A, B) when A >= 0 -> A div B;
floor_div(A, B) -> -((-A + B - 1) div B).
