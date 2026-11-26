%% @doc IANA time zones, read from the system's TZif files: the directory
%% `TZDIR' names, or `/usr/share/zoneinfo' and the other usual places.
%%
%% A zone's offset at an instant comes from its transitions, and after the
%% last of them from the POSIX TZ rule at the file's end, which slim TZif
%% files rely on for every date since the rule took effect. Each zone is
%% read once and kept in a `persistent_term'.
-module(cel_expr_tz).

-export([offset/2]).

-define(DIRS, [
    "/usr/share/zoneinfo", "/usr/lib/zoneinfo", "/usr/share/lib/zoneinfo", "/etc/zoneinfo"
]).

%% A zone: its transitions as `{UnixSeconds, Offset}' in order, the offset
%% before the first, and the rule after the last.
-record(zone, {
    transitions :: [{integer(), integer()}],
    initial :: integer(),
    rule :: rule() | none
}).

%% A POSIX TZ rule: a standard offset, and the daylight saving offset and
%% when it starts and ends, each as a date rule and a local time.
-type rule() :: {integer(), {integer(), date_rule(), integer(), date_rule(), integer()} | none}.

-type date_rule() :: {julian, 1..365} | {day, 0..365} | {month, 1..12, 1..5, 0..6}.

%% @doc The offset from UTC, in seconds, of the zone `Name' at the instant
%% `UnixSeconds', or `error' for a zone there are no files for.
-spec offset(binary(), integer()) -> {ok, integer()} | error.
offset(Name, UnixSeconds) ->
    case zone(Name) of
        {ok, Zone} -> {ok, zone_offset(Zone, UnixSeconds)};
        error -> error
    end.

zone(Name) ->
    Key = {?MODULE, Name},
    case persistent_term:get(Key, undefined) of
        undefined ->
            case load(Name) of
                {ok, Zone} ->
                    persistent_term:put(Key, Zone),
                    {ok, Zone};
                error ->
                    error
            end;
        Zone ->
            {ok, Zone}
    end.

load(Name) ->
    case valid_name(Name) of
        true ->
            Dirs = [Dir || Dir <- [os:getenv("TZDIR") | ?DIRS], Dir =/= false],
            read_first([filename:join(Dir, Name) || Dir <- Dirs]);
        false ->
            error
    end.

%% Names are paths below the zone directory, which must not climb out.
valid_name(Name) ->
    Name =/= <<>> andalso
        binary:first(Name) =/= $/ andalso
        binary:match(Name, <<"..">>) =:= nomatch andalso
        lists:all(
            fun(C) ->
                (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
                    (C >= $0 andalso C =< $9) orelse lists:member(C, "/_-+")
            end,
            binary_to_list(Name)
        ).

read_first([]) ->
    error;
read_first([Path | Paths]) ->
    case file:read_file(Path) of
        {ok, Data} ->
            try
                {ok, parse(Data)}
            catch
                error:_ -> read_first(Paths)
            end;
        {error, _} ->
            read_first(Paths)
    end.

%%% TZif

parse(<<"TZif", Version, _:15/binary, Rest/binary>>) ->
    {Counts, Body} = counts(Rest),
    case Version of
        0 ->
            {Zone, _} = data(Body, Counts, 4),
            Zone;
        _ ->
            %% Version 2 and later repeat the data with 64-bit times, then
            %% the rule.
            V1Size = v1_size(Counts),
            <<_:V1Size/binary, "TZif", _, _:15/binary, Rest2/binary>> = Body,
            {Counts2, Body2} = counts(Rest2),
            {Zone, Footer} = data(Body2, Counts2, 8),
            case binary:split(Footer, <<"\n">>, [global]) of
                [<<>>, <<>> | _] -> Zone;
                [<<>>, TZ | _] -> Zone#zone{rule = posix_rule(TZ)};
                _ -> Zone
            end
    end.

counts(<<IsUt:32, IsStd:32, Leap:32, Time:32, Type:32, Char:32, Rest/binary>>) ->
    {{IsUt, IsStd, Leap, Time, Type, Char}, Rest}.

v1_size({IsUt, IsStd, Leap, Time, Type, Char}) ->
    Time * 5 + Type * 6 + Char + Leap * 8 + IsStd + IsUt.

data(Body, {IsUt, IsStd, Leap, Time, Type, Char}, TimeSize) ->
    Bits = TimeSize * 8,
    TimesSize = Time * TimeSize,
    TypesSize = Type * 6,
    LeapSize = Leap * (TimeSize + 4),
    <<Times:TimesSize/binary, Indices:Time/binary, Types:TypesSize/binary, _Chars:Char/binary,
        _Leaps:LeapSize/binary, _:IsStd/binary, _:IsUt/binary, Footer/binary>> = Body,
    Offsets = list_to_tuple([{Off, Dst} || <<Off:32/signed, Dst, _Index>> <= Types]),
    Transitions = [
        {T, element(1, element(I + 1, Offsets))}
     || {T, I} <- lists:zip([T || <<T:Bits/signed>> <= Times], binary_to_list(Indices))
    ],
    {#zone{transitions = Transitions, initial = initial_offset(Offsets), rule = none}, Footer}.

%% The offset before the first transition: the first standard time type.
initial_offset(Offsets) ->
    case [Off || {Off, 0} <- tuple_to_list(Offsets)] of
        [Off | _] -> Off;
        [] -> element(1, element(1, Offsets))
    end.

zone_offset(#zone{transitions = Transitions, initial = Initial, rule = Rule}, T) ->
    case [Offset || {Start, Offset} <- Transitions, Start =< T] of
        [] when Transitions =:= [], Rule =/= none ->
            rule_offset(Rule, T);
        [] ->
            Initial;
        Before when Rule =:= none; length(Before) < length(Transitions) ->
            lists:last(Before);
        _ ->
            rule_offset(Rule, T)
    end.

%%% POSIX TZ rules

%% Parses a rule such as `EST5EDT,M3.2.0,M11.1.0' or `<+0545>-5:45'. POSIX
%% offsets count west of UTC, so they are negated.
posix_rule(TZ) ->
    {_Std, Rest1} = zone_name(TZ),
    {StdWest, Rest2} = posix_offset(Rest1),
    Std = -StdWest,
    case Rest2 of
        <<>> ->
            {Std, none};
        _ ->
            {_Dst, Rest3} = zone_name(Rest2),
            {Dst, Rest4} =
                case Rest3 of
                    <<$,, _/binary>> ->
                        {Std + 3600, Rest3};
                    _ ->
                        {DstWest, R} = posix_offset(Rest3),
                        {-DstWest, R}
                end,
            <<$,, Dates/binary>> = Rest4,
            [StartText, EndText] = binary:split(Dates, <<",">>),
            {StartDate, StartTime} = transition(StartText),
            {EndDate, EndTime} = transition(EndText),
            {Std, {Dst, StartDate, StartTime, EndDate, EndTime}}
    end.

zone_name(<<$<, Rest/binary>>) ->
    [Name, After] = binary:split(Rest, <<">">>),
    {Name, After};
zone_name(Bin) ->
    IsLetter = fun(C) -> (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) end,
    Len = length(lists:takewhile(IsLetter, binary_to_list(Bin))),
    true = Len >= 3,
    split_binary(Bin, Len).

%% `[+-]hh[:mm[:ss]]' in seconds.
posix_offset(<<$-, Rest/binary>>) ->
    {Seconds, After} = posix_time(Rest),
    {-Seconds, After};
posix_offset(<<$+, Rest/binary>>) ->
    posix_time(Rest);
posix_offset(Bin) ->
    posix_time(Bin).

posix_time(Bin) ->
    {Parts, Rest} = time_parts(Bin, []),
    [H | MS] = Parts ++ [0, 0],
    [M, S | _] = MS,
    {H * 3600 + M * 60 + S, Rest}.

time_parts(Bin, Acc) ->
    {Digits, Rest} = lists:splitwith(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Bin)),
    true = Digits =/= [],
    Acc1 = [list_to_integer(Digits) | Acc],
    case Rest of
        [$: | More] when length(Acc1) < 3 -> time_parts(list_to_binary(More), Acc1);
        _ -> {lists:reverse(Acc1), list_to_binary(Rest)}
    end.

%% A transition's date rule and local time of day (02:00 by default; it may
%% be negative or past 24 hours).
transition(Text) ->
    {DateText, Time} =
        case binary:split(Text, <<"/">>) of
            [D, T] ->
                {Seconds, <<>>} = posix_offset(T),
                {D, Seconds};
            [D] ->
                {D, 7200}
        end,
    Date =
        case DateText of
            <<$M, Spec/binary>> ->
                [Month, Week, Day] = [
                    binary_to_integer(P)
                 || P <- binary:split(Spec, <<".">>, [global])
                ],
                {month, Month, Week, Day};
            <<$J, N/binary>> ->
                {julian, binary_to_integer(N)};
            N ->
                {day, binary_to_integer(N)}
        end,
    {Date, Time}.

%% The offset at `T' under a rule: daylight saving time from its start (in
%% standard time) to its end (in daylight saving time), which in the
%% southern hemisphere spans the new year.
rule_offset({Std, none}, _T) ->
    Std;
rule_offset({Std, {Dst, StartDate, StartTime, EndDate, EndTime}}, T) ->
    {{Year, _, _}, _} = calendar:gregorian_seconds_to_datetime(T + Std + 62167219200),
    Start = rule_seconds(Year, StartDate) + StartTime - Std,
    End = rule_seconds(Year, EndDate) + EndTime - Dst,
    InDst =
        case Start < End of
            true -> T >= Start andalso T < End;
            false -> T < End orelse T >= Start
        end,
    case InDst of
        true -> Dst;
        false -> Std
    end.

%% The Unix seconds of local midnight of a rule's date in `Year'.
rule_seconds(Year, Date) ->
    Days =
        case Date of
            {julian, N} ->
                %% 1 to 365, never counting 29 February.
                Leap = calendar:is_leap_year(Year) andalso N >= 60,
                day1(Year) + N - 1 +
                    case Leap of
                        true -> 1;
                        false -> 0
                    end;
            {day, N} ->
                day1(Year) + N;
            {month, Month, Week, Day} ->
                First = calendar:date_to_gregorian_days(Year, Month, 1),
                %% calendar's days of the week run from Monday (1) to Sunday
                %% (7); POSIX's from Sunday (0).
                FirstDay = calendar:day_of_the_week(Year, Month, 1) rem 7,
                Nth = First + (Day - FirstDay + 7) rem 7 + (Week - 1) * 7,
                Last = First + calendar:last_day_of_the_month(Year, Month) - 1,
                case Nth > Last of
                    true -> Nth - 7;
                    false -> Nth
                end
        end,
    Days * 86400 - 62167219200.

day1(Year) -> calendar:date_to_gregorian_days(Year, 1, 1).
