%% @doc CEL's strings extension, as cel-go's `ext.Strings' has it at its
%% latest version: `charAt', `indexOf', `lastIndexOf', `lowerAscii',
%% `upperAscii', `replace', `split', `substring', `trim', `join',
%% `reverse', `format' and `strings.quote'. Indices count code points.
-module(cel_expr_ext_strings).

-export([functions/0]).

-define(DEFAULT_PRECISION, 6).
-define(MAX_PRECISION, 100).

%% @doc The extension's functions, for an environment's `functions'.
-spec functions() -> #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions() ->
    #{
        {<<"charAt">>, receiver} => fun char_at/1,
        {<<"indexOf">>, receiver} => fun index_of/1,
        {<<"lastIndexOf">>, receiver} => fun last_index_of/1,
        {<<"lowerAscii">>, receiver} => fun lower_ascii/1,
        {<<"upperAscii">>, receiver} => fun upper_ascii/1,
        {<<"replace">>, receiver} => fun replace/1,
        {<<"split">>, receiver} => fun split/1,
        {<<"substring">>, receiver} => fun substring/1,
        {<<"trim">>, receiver} => fun trim/1,
        {<<"join">>, receiver} => fun join/1,
        {<<"reverse">>, receiver} => fun reverse/1,
        {<<"format">>, receiver} => fun format/1,
        {<<"strings.quote">>, global} => fun quote/1
    }.

%%% Functions

char_at([S, I]) when is_binary(S), is_integer(I) ->
    Chars = chars(S),
    if
        I < 0; I > length(Chars) -> out_of_range(I);
        I =:= length(Chars) -> <<>>;
        true -> unicode:characters_to_binary([lists:nth(I + 1, Chars)])
    end.

index_of([S, Sub]) when is_binary(S), is_binary(Sub) ->
    index_of([S, Sub, 0]);
index_of([S, Sub, Offset]) when is_binary(S), is_binary(Sub), is_integer(Offset) ->
    Chars = chars(S),
    SubChars = chars(Sub),
    if
        Offset < 0; Offset > length(Chars) -> out_of_range(Offset);
        SubChars =:= [] -> Offset;
        true -> find_forward(lists:nthtail(Offset, Chars), SubChars, Offset)
    end.

find_forward(Chars, Sub, _I) when length(Chars) < length(Sub) ->
    -1;
find_forward(Chars, Sub, I) ->
    case lists:prefix(Sub, Chars) of
        true -> I;
        false -> find_forward(tl(Chars), Sub, I + 1)
    end.

last_index_of([S, Sub]) when is_binary(S), is_binary(Sub) ->
    Chars = chars(S),
    case chars(Sub) of
        [] -> length(Chars);
        _ when byte_size(S) < byte_size(Sub) -> -1;
        _ -> last_index_of([S, Sub, length(Chars) - 1])
    end;
last_index_of([S, Sub, Offset]) when is_binary(S), is_binary(Sub), is_integer(Offset) ->
    Chars = chars(S),
    SubChars = chars(Sub),
    if
        Offset < 0; Offset > length(Chars) -> out_of_range(Offset);
        SubChars =:= [] -> Offset;
        true -> find_backward(Chars, SubChars, min(Offset, length(Chars) - length(SubChars)))
    end.

find_backward(_Chars, _Sub, I) when I < 0 ->
    -1;
find_backward(Chars, Sub, I) ->
    case lists:prefix(Sub, lists:nthtail(I, Chars)) of
        true -> I;
        false -> find_backward(Chars, Sub, I - 1)
    end.

lower_ascii([S]) when is_binary(S) ->
    <<<<(ascii_lower(C))>> || <<C>> <= S>>.

upper_ascii([S]) when is_binary(S) ->
    <<<<(ascii_upper(C))>> || <<C>> <= S>>.

ascii_lower(C) when C >= $A, C =< $Z -> C + 32;
ascii_lower(C) -> C.

ascii_upper(C) when C >= $a, C =< $z -> C - 32;
ascii_upper(C) -> C.

%% Go's strings.Replace: n < 0 replaces every match, and an empty match is
%% at each code point boundary.
replace([S, Old, New]) when is_binary(S), is_binary(Old), is_binary(New) ->
    replace([S, Old, New, -1]);
replace([S, Old, New, N]) when is_binary(S), is_binary(Old), is_binary(New), is_integer(N) ->
    Parts =
        case Old of
            <<>> -> [<<>> | [unicode:characters_to_binary([C]) || C <- chars(S)]] ++ [<<>>];
            _ -> binary:split(S, Old, [global])
        end,
    replace_parts(Parts, Old, New, N).

replace_parts(Parts, <<>>, New, N) ->
    %% The pieces between boundaries are the code points themselves.
    Chars = lists:droplast(tl(Parts)),
    Count = length(Chars) + 1,
    Limit = limit(N, Count),
    {Replaced, Rest} = lists:split(min(Limit, length(Chars)), Chars),
    Tail =
        case Limit > length(Chars) of
            true -> New;
            false -> <<>>
        end,
    iolist_to_binary([[[New, C] || C <- Replaced], Rest, Tail]);
replace_parts(Parts, Old, New, N) ->
    Limit = limit(N, length(Parts) - 1),
    {Head, Tail} = lists:split(Limit + 1, Parts),
    iolist_to_binary([lists:join(New, Head), [[Old, P] || P <- Tail]]).

limit(N, Max) when N < 0 -> Max;
limit(N, Max) -> min(N, Max).

%% Go's strings.SplitN: n = 0 is no parts, n < 0 every part, and an empty
%% separator splits into code points.
split([S, Sep]) when is_binary(S), is_binary(Sep) ->
    split([S, Sep, -1]);
split([S, Sep, N]) when is_binary(S), is_binary(Sep), is_integer(N) ->
    Parts =
        case Sep of
            <<>> -> [unicode:characters_to_binary([C]) || C <- chars(S)];
            _ -> binary:split(S, Sep, [global])
        end,
    if
        N =:= 0 ->
            [];
        N < 0; N >= length(Parts) ->
            Parts;
        true ->
            {Head, Tail} = lists:split(N - 1, Parts),
            Head ++ [iolist_to_binary(lists:join(Sep, Tail))]
    end.

substring([S, Start]) when is_binary(S), is_integer(Start) ->
    Chars = chars(S),
    case Start < 0 orelse Start > length(Chars) of
        true -> out_of_range(Start);
        false -> unicode:characters_to_binary(lists:nthtail(Start, Chars))
    end;
substring([S, Start, End]) when is_binary(S), is_integer(Start), is_integer(End) ->
    Chars = chars(S),
    if
        Start > End ->
            cel_expr_value:error(
                <<"invalid substring range. start: ", (integer_to_binary(Start))/binary, ", end: ",
                    (integer_to_binary(End))/binary>>
            );
        Start < 0; Start > length(Chars) ->
            out_of_range(Start);
        End < 0; End > length(Chars) ->
            out_of_range(End);
        true ->
            unicode:characters_to_binary(lists:sublist(Chars, Start + 1, End - Start))
    end.

%% Go's strings.TrimSpace: Unicode white space at either end.
trim([S]) when is_binary(S) ->
    Chars = chars(S),
    Trimmed = lists:reverse(
        lists:dropwhile(fun is_space/1, lists:reverse(lists:dropwhile(fun is_space/1, Chars)))
    ),
    unicode:characters_to_binary(Trimmed).

is_space(C) ->
    lists:member(C, [
        $\t,
        $\n,
        $\v,
        $\f,
        $\r,
        $\s,
        16#85,
        16#A0,
        16#1680,
        16#2028,
        16#2029,
        16#202F,
        16#205F,
        16#3000
    ]) orelse
        (C >= 16#2000 andalso C =< 16#200A).

join([List]) when is_list(List) ->
    join([List, <<>>]);
join([List, Sep]) when is_list(List), is_binary(Sep) ->
    case lists:all(fun is_binary/1, List) of
        true -> iolist_to_binary(lists:join(Sep, List));
        false -> cel_expr_value:error(<<"join: elements must be strings">>)
    end.

reverse([S]) when is_binary(S) ->
    unicode:characters_to_binary(lists:reverse(chars(S))).

quote([S]) when is_binary(S) ->
    iolist_to_binary([$", [quote_char(C) || C <- chars(S)], $"]).

quote_char(7) -> <<"\\a">>;
quote_char(8) -> <<"\\b">>;
quote_char(12) -> <<"\\f">>;
quote_char(10) -> <<"\\n">>;
quote_char(13) -> <<"\\r">>;
quote_char(9) -> <<"\\t">>;
quote_char(11) -> <<"\\v">>;
quote_char($\\) -> <<"\\\\">>;
quote_char($") -> <<"\\\"">>;
quote_char(C) -> <<C/utf8>>.

%%% format

format([Format, Args]) when is_binary(Format), is_list(Args) ->
    iolist_to_binary(format(Format, Args, 0)).

format(<<>>, _Args, _I) ->
    [];
format(<<"%%", Rest/binary>>, Args, I) ->
    [$% | format(Rest, Args, I)];
format(<<"%">>, _Args, _I) ->
    format_error(<<"unexpected end of string">>);
format(<<"%", Rest/binary>>, Args, I) ->
    I < length(Args) orelse
        format_error(<<"index ", (integer_to_binary(I))/binary, " out of range">>),
    {Precision, Rest1} = precision(Rest),
    case Rest1 of
        <<Verb, Rest2/binary>> ->
            [clause(Verb, Precision, lists:nth(I + 1, Args)) | format(Rest2, Args, I + 1)];
        <<>> ->
            format_error(<<"could not find end of precision specifier">>)
    end;
format(<<C, Rest/binary>>, Args, I) ->
    [C | format(Rest, Args, I)].

precision(<<".", Rest/binary>>) ->
    {Digits, After} = lists:splitwith(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Rest)),
    After =/= [] orelse format_error(<<"could not find end of precision specifier">>),
    Precision =
        case Digits of
            [] -> 0;
            _ -> list_to_integer(Digits)
        end,
    Precision =< ?MAX_PRECISION orelse format_error(<<"precision exceeds the maximum allowed">>),
    {Precision, list_to_binary(After)};
precision(Rest) ->
    {?DEFAULT_PRECISION, Rest}.

clause($s, _P, V) -> string(V);
clause($d, _P, V) -> decimal(V);
clause($f, P, V) -> fixed(P, V);
clause($e, P, V) -> scientific(P, V);
clause($b, _P, V) -> radix(2, V, <<"binary">>);
clause($o, _P, V) -> radix(8, V, <<"octal">>);
clause($x, _P, V) -> hex(V, lower);
clause($X, _P, V) -> hex(V, upper);
clause(Verb, _P, _V) -> format_error(<<"unrecognized formatting clause \"", Verb, "\"">>).

%% A value as `%s' writes it.
string(V) when is_binary(V) -> V;
string(V) when is_boolean(V) -> atom_to_binary(V);
string(V) when is_integer(V) -> integer_to_binary(V);
string({uint, N}) ->
    integer_to_binary(N);
string({bytes, B}) ->
    B;
string(null) ->
    <<"null">>;
string({type, Name}) ->
    Name;
string({duration, N}) ->
    [plain_seconds(N), $s];
string({timestamp, N}) ->
    cel_expr_time:format_timestamp(N);
string(L) when is_list(L) -> [$[, lists:join(<<", ">>, [string(E) || E <- L]), $]];
string(M) when is_map(M) ->
    Entries = lists:sort([{iolist_to_binary(string(K)), iolist_to_binary(string(V))} || K := V <- M]),
    [${, lists:join(<<", ">>, [[K, <<": ">>, V] || {K, V} <- Entries]), $}];
string(V) ->
    case cel_expr_value:is_double(V) of
        true -> double(V);
        false -> type_error(<<"string">>, V)
    end.

decimal(V) when is_integer(V) -> integer_to_binary(V);
decimal({uint, N}) ->
    integer_to_binary(N);
decimal(V) ->
    case cel_expr_value:is_double(V) of
        true -> double(V);
        false -> type_error(<<"decimal">>, V)
    end.

%% A double in plain decimal with the shortest digits, as Go's
%% `FormatFloat(d, 'f', -1, 64)'.
double(nan) -> <<"NaN">>;
double(infinity) -> <<"Infinity">>;
double('-infinity') -> <<"-Infinity">>;
double(F) -> cel_expr_value:format_double_plain(F).

fixed(P, V) ->
    case number(V, <<"fixed-point">>) of
        F when is_float(F) -> fixed_exact(F, P);
        Special -> double(Special)
    end.

scientific(P, V) ->
    case number(V, <<"scientific">>) of
        F when is_float(F) -> go_scientific(F, P);
        Special -> double(Special)
    end.

%% A double with `P' decimals, rounding its exact value half to even, as
%% Go's `%.<P>f' does.
fixed_exact(F, P) ->
    <<Sign:1, Exponent:11, Fraction:52>> = <<F/float>>,
    {Mantissa, Exp} =
        case Exponent of
            0 -> {Fraction, -1074};
            _ -> {Fraction bor (1 bsl 52), Exponent - 1075}
        end,
    Scaled = Mantissa * pow10(P),
    N =
        case Exp >= 0 of
            true -> Scaled bsl Exp;
            false -> round_half_even(Scaled, 1 bsl -Exp)
        end,
    Digits = integer_to_list(N),
    Padded = lists:duplicate(max(0, P + 1 - length(Digits)), $0) ++ Digits,
    {Int, Frac} = lists:split(length(Padded) - P, Padded),
    Minus =
        case Sign of
            1 -> "-";
            0 -> ""
        end,
    case Frac of
        [] -> list_to_binary([Minus, Int]);
        _ -> list_to_binary([Minus, Int, $., Frac])
    end.

round_half_even(Num, Den) ->
    Q = Num div Den,
    R = Num rem Den,
    if
        2 * R > Den -> Q + 1;
        2 * R < Den -> Q;
        Q rem 2 =:= 1 -> Q + 1;
        true -> Q
    end.

pow10(N) -> pow10(N, 1).
pow10(0, Acc) -> Acc;
pow10(N, Acc) -> pow10(N - 1, Acc * 10).

%% Go's `%1.<P>e': a mantissa with P decimals and an exponent of at least
%% two digits.
go_scientific(F, P) ->
    [Mantissa, Exp] = string:split(float_to_list(F, [{scientific, P}]), "e"),
    E = list_to_integer(Exp),
    Sign =
        case E < 0 of
            true -> "-";
            false -> "+"
        end,
    Digits = integer_to_list(abs(E)),
    list_to_binary([Mantissa, $e, Sign, lists:duplicate(max(0, 2 - length(Digits)), $0), Digits]).

number(V, _Kind) when is_integer(V) -> float(V);
number({uint, N}, _Kind) ->
    float(N);
number(V, Kind) ->
    case cel_expr_value:is_double(V) of
        true -> V;
        false -> type_error(Kind, V)
    end.

radix(Base, V, _Kind) when is_integer(V) -> lowercase(integer_to_binary(V, Base));
radix(Base, {uint, N}, _Kind) -> lowercase(integer_to_binary(N, Base));
radix(2, true, _Kind) -> <<"1">>;
radix(2, false, _Kind) -> <<"0">>;
radix(_Base, V, Kind) -> type_error(Kind, V).

hex(V, Case) when is_integer(V) -> cased(integer_to_binary(V, 16), Case);
hex({uint, N}, Case) -> cased(integer_to_binary(N, 16), Case);
hex(V, Case) when is_binary(V) -> cased(binary:encode_hex(V), Case);
hex({bytes, B}, Case) -> cased(binary:encode_hex(B), Case);
hex(V, _Case) -> type_error(<<"hex">>, V).

cased(Hex, upper) -> string:uppercase(Hex);
cased(Hex, lower) -> lowercase(Hex).

lowercase(Bin) -> string:lowercase(Bin).

plain_seconds(N) ->
    Sign =
        case N < 0 of
            true -> "-";
            false -> ""
        end,
    Abs = abs(N),
    Frac =
        case Abs rem 1000000000 of
            0 -> "";
            R -> [$. | string:trim(io_lib:format("~9..0b", [R]), trailing, "0")]
        end,
    [Sign, integer_to_list(Abs div 1000000000), Frac].

%%% Helpers

chars(S) ->
    case unicode:characters_to_list(S) of
        L when is_list(L) -> L;
        _ -> cel_expr_value:error(<<"invalid UTF-8">>)
    end.

-spec out_of_range(integer()) -> no_return().
out_of_range(I) ->
    cel_expr_value:error(<<"index out of range: ", (integer_to_binary(I))/binary>>).

-spec format_error(binary()) -> no_return().
format_error(Message) ->
    cel_expr_value:error(<<"could not parse formatting clause: ", Message/binary>>).

-spec type_error(binary(), cel_expr_value:value()) -> no_return().
type_error(Kind, V) ->
    cel_expr_value:error(
        <<"error during formatting: ", Kind/binary, " clause can only be used on ",
            "values of matching types, was given ", (cel_expr_value:type_name(V))/binary>>
    ).
