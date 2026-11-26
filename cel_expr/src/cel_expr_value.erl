%% @doc CEL values: their types, equality, ordering and formatting.
%%
%% | CEL | Erlang |
%% | --- | --- |
%% | `null' | `null' |
%% | `bool' | `true', `false' |
%% | `int' | an integer from -2^63 to 2^63 - 1 |
%% | `uint' | `{uint, N}', N from 0 to 2^64 - 1 |
%% | `double' | a float, or `nan', `infinity' or `` '-infinity' '', as gpb decodes them |
%% | `string' | a UTF-8 binary |
%% | `bytes' | `{bytes, Binary}' |
%% | `list' | a list |
%% | `map' | a map whose keys are ints, uints, bools or strings |
%% | `google.protobuf.Timestamp' | `{timestamp, Nanos}', since the Unix epoch |
%% | `google.protobuf.Duration' | `{duration, Nanos}' |
%% | `type' | `{type, Name}' |
%% | a message | `{message, TypeName, Raw}', read by a {@link cel_expr_provider} |
%% | `optional_type' (the optional extension) | `{optional, Value}', or `optional_none' |
%% | `net.IP' and `net.CIDR' (the network extension) | see {@link cel_expr_ext_network} |
-module(cel_expr_value).

-export([
    type_name/1,
    type/1,
    equal/3,
    compare/2,
    is_double/1,
    format_double/2,
    format_double_plain/1,
    int/1,
    uint/1,
    error/1,
    error/2
]).

-export_type([value/0, double/0, key/0]).

-compile({no_auto_import, [error/1, error/2]}).

-type double() :: float() | nan | infinity | '-infinity'.

-type key() :: integer() | {uint, non_neg_integer()} | boolean() | binary().

-type value() ::
    null
    | boolean()
    | integer()
    | {uint, non_neg_integer()}
    | double()
    | binary()
    | {bytes, binary()}
    | [value()]
    | #{key() => value()}
    | {timestamp, integer()}
    | {duration, integer()}
    | {type, binary()}
    | {message, binary(), term()}
    | {optional, value()}
    | optional_none
    | {ip, cel_expr_ext_network:address()}
    | {cidr, cel_expr_ext_network:address(), non_neg_integer()}.

-define(INT64_MIN, -16#8000000000000000).
-define(INT64_MAX, 16#7FFFFFFFFFFFFFFF).
-define(UINT64_MAX, 16#FFFFFFFFFFFFFFFF).

%% @doc The name of a value's type.
-spec type_name(value()) -> binary().
type_name(null) -> <<"null_type">>;
type_name(Bool) when is_boolean(Bool) -> <<"bool">>;
type_name(Int) when is_integer(Int) -> <<"int">>;
type_name({uint, _}) -> <<"uint">>;
type_name(Double) when is_float(Double) -> <<"double">>;
type_name(nan) -> <<"double">>;
type_name(infinity) -> <<"double">>;
type_name('-infinity') -> <<"double">>;
type_name(String) when is_binary(String) -> <<"string">>;
type_name({bytes, _}) -> <<"bytes">>;
type_name(List) when is_list(List) -> <<"list">>;
type_name(Map) when is_map(Map) -> <<"map">>;
type_name({timestamp, _}) -> <<"google.protobuf.Timestamp">>;
type_name({duration, _}) -> <<"google.protobuf.Duration">>;
type_name({type, _}) -> <<"type">>;
type_name({message, Name, _}) -> Name;
type_name({optional, _}) -> <<"optional_type">>;
type_name(optional_none) -> <<"optional_type">>;
type_name({ip, _}) -> <<"net.IP">>;
type_name({cidr, _, _}) -> <<"net.CIDR">>.

%% @doc A value's type, as a value.
-spec type(value()) -> {type, binary()}.
type(Value) -> {type, type_name(Value)}.

%% @doc Whether two values are equal: numbers by value whatever their
%% types, lists and maps by their elements, and messages by their
%% provider. Values of different types are not equal, and NaN equals
%% nothing.
-spec equal(value(), value(), cel_expr_provider:provider()) -> boolean().
equal(A, B, _Provider) when is_integer(A), is_integer(B) ->
    A =:= B;
equal(A, B, _Provider) when is_binary(A), is_binary(B) ->
    A =:= B;
equal(A, B, Provider) when is_list(A), is_list(B) ->
    length(A) =:= length(B) andalso
        lists:all(fun({X, Y}) -> equal(X, Y, Provider) end, lists:zip(A, B));
equal(A, B, Provider) when is_map(A), is_map(B) ->
    map_size(A) =:= map_size(B) andalso
        maps:fold(
            fun
                (_K, _V, false) ->
                    false;
                (K, V, true) ->
                    case find_key(K, B) of
                        {ok, W} -> equal(V, W, Provider);
                        error -> false
                    end
            end,
            true,
            A
        );
equal({message, Type, A}, {message, Type, B}, Provider) ->
    cel_expr_provider:equal(Provider, Type, A, B);
equal({optional, A}, {optional, B}, Provider) ->
    equal(A, B, Provider);
equal(A, B, _Provider) ->
    case is_number_value(A) andalso is_number_value(B) of
        true -> compare_numbers(A, B) =:= eq;
        false -> A =:= B
    end.

%% A key of a map equal to `Key', which may differ in numeric type.
find_key(Key, Map) ->
    case maps:find(Key, Map) of
        {ok, _} = Found ->
            Found;
        error ->
            case Key of
                {uint, N} when N =< ?INT64_MAX -> maps:find(N, Map);
                N when is_integer(N), N >= 0 -> maps:find({uint, N}, Map);
                _ -> error
            end
    end.

%% @doc How two values order: numbers whatever their types, and strings,
%% bytes, bools, timestamps and durations with their own kind. Anything
%% involving NaN is `unordered'.
-spec compare(value(), value()) -> lt | eq | gt | unordered.
compare(A, B) when is_binary(A), is_binary(B) -> order(A, B);
compare({bytes, A}, {bytes, B}) ->
    order(A, B);
compare(A, B) when is_boolean(A), is_boolean(B) -> order(A, B);
compare({timestamp, A}, {timestamp, B}) ->
    order(A, B);
compare({duration, A}, {duration, B}) ->
    order(A, B);
compare(A, B) ->
    case is_number_value(A) andalso is_number_value(B) of
        true -> compare_numbers(A, B);
        false -> no_overload(A, B)
    end.

-spec no_overload(value(), value()) -> no_return().
no_overload(A, B) ->
    error(<<"no such overload: ", (type_name(A))/binary, ", ", (type_name(B))/binary>>).

order(A, B) when A < B -> lt;
order(A, B) when A > B -> gt;
order(_, _) -> eq.

is_number_value(N) when is_integer(N) -> true;
is_number_value({uint, _}) -> true;
is_number_value(D) -> is_double(D).

%% Ints and uints compare exactly. Against a double, one within the double's
%% range of its type compares as a double, as cel-go compares them, so that
%% 2^63 - 1 equals 2^63 as a double.
compare_numbers(A, B) when is_integer(A), is_integer(B) -> order(A, B);
compare_numbers({uint, A}, {uint, B}) ->
    order(A, B);
compare_numbers(A, {uint, B}) when is_integer(A) -> order(A, B);
compare_numbers({uint, A}, B) when is_integer(B) -> order(A, B);
compare_numbers(nan, _) ->
    unordered;
compare_numbers(_, nan) ->
    unordered;
compare_numbers(A, B) when is_integer(A); element(1, A) =:= uint -> invert(compare_numbers(B, A));
compare_numbers(infinity, infinity) ->
    eq;
compare_numbers('-infinity', '-infinity') ->
    eq;
compare_numbers(infinity, _) ->
    gt;
compare_numbers('-infinity', _) ->
    lt;
compare_numbers(_, infinity) ->
    lt;
compare_numbers(_, '-infinity') ->
    gt;
compare_numbers(D, I) when is_integer(I) ->
    if
        D < -9223372036854775808.0 -> lt;
        D > 9223372036854775807.0 -> gt;
        true -> order(D, float(I))
    end;
compare_numbers(D, {uint, U}) ->
    if
        D < 0.0 -> lt;
        D > 18446744073709551615.0 -> gt;
        true -> order(D, float(U))
    end;
compare_numbers(X, Y) ->
    order(X, Y).

invert(lt) -> gt;
invert(gt) -> lt;
invert(Order) -> Order.

%% @doc Whether a value is a double.
-spec is_double(term()) -> boolean().
is_double(D) when is_float(D) -> true;
is_double(nan) -> true;
is_double(infinity) -> true;
is_double('-infinity') -> true;
is_double(_) -> false.

%% @doc An int, or an overflow error.
-spec int(integer()) -> integer().
int(N) when N >= ?INT64_MIN, N =< ?INT64_MAX -> N;
int(_) -> error(<<"int overflow">>).

%% @doc A uint, or an overflow error.
-spec uint(integer()) -> {uint, non_neg_integer()}.
uint(N) when N >= 0, N =< ?UINT64_MAX -> {uint, N};
uint(_) -> error(<<"uint overflow">>).

%% @doc Fails the evaluation with `Message'.
-spec error(binary()) -> no_return().
error(Message) ->
    throw({cel_expr_error, Message}).

%% @doc Fails the evaluation with a message formatted from `Format' and
%% `Args'.
-spec error(io:format(), [term()]) -> no_return().
error(Format, Args) ->
    error(unicode:characters_to_binary(io_lib:format(Format, Args))).

%% @doc A double as Go formats it with the shortest digits that read back
%% as the same value: in exponent form when the exponent is below -4 or at
%% least `ExpThreshold' (6 for `%g', 21 for `%v'), and as `NaN', `+Inf' or
%% `-Inf'.
-spec format_double(double(), pos_integer()) -> binary().
format_double(nan, _) ->
    <<"NaN">>;
format_double(infinity, _) ->
    <<"+Inf">>;
format_double('-infinity', _) ->
    <<"-Inf">>;
format_double(F, ExpThreshold) ->
    {Digits, Exp} = shortest_digits(F),
    Sign =
        case <<F/float>> of
            <<1:1, _:63>> -> "-";
            _ -> ""
        end,
    N = length(Digits),
    Text =
        if
            Digits =:= "0" ->
                "0";
            Exp < -4; Exp >= ExpThreshold ->
                Mantissa =
                    case Digits of
                        [D] -> [D];
                        [D | Ds] -> [D, $. | Ds]
                    end,
                ExpSign =
                    case Exp < 0 of
                        true -> "-";
                        false -> "+"
                    end,
                ExpDigits = integer_to_list(abs(Exp)),
                Padding = lists:duplicate(max(0, 2 - length(ExpDigits)), $0),
                Mantissa ++ "e" ++ ExpSign ++ Padding ++ ExpDigits;
            Exp < 0 ->
                "0." ++ lists:duplicate(-Exp - 1, $0) ++ Digits;
            Exp + 1 >= N ->
                Digits ++ lists:duplicate(Exp + 1 - N, $0);
            true ->
                {Int, Frac} = lists:split(Exp + 1, Digits),
                Int ++ "." ++ Frac
        end,
    list_to_binary([Sign, Text]).

%% @doc A finite double in plain decimal with the shortest digits that read
%% back as the same value, as Go's `FormatFloat(d, 'f', -1, 64)'.
-spec format_double_plain(float()) -> binary().
format_double_plain(F) ->
    {Digits, Exp} = shortest_digits(F),
    Sign =
        case <<F/float>> of
            <<1:1, _:63>> -> "-";
            _ -> ""
        end,
    N = length(Digits),
    Text =
        if
            Digits =:= "0" ->
                "0";
            Exp < 0 ->
                "0." ++ lists:duplicate(-Exp - 1, $0) ++ Digits;
            Exp + 1 >= N ->
                Digits ++ lists:duplicate(Exp + 1 - N, $0);
            true ->
                {Int, Frac} = lists:split(Exp + 1, Digits),
                Int ++ "." ++ Frac
        end,
    list_to_binary([Sign, Text]).

%% The significant digits of `abs(F)' and the exponent of its first digit.
shortest_digits(F) ->
    Text = float_to_list(abs(F), [short]),
    {Mantissa, Exp} =
        case string:split(Text, "e") of
            [M, E] -> {M, list_to_integer(E)};
            [M] -> {M, 0}
        end,
    {Int, Frac} =
        case string:split(Mantissa, ".") of
            [I, Fr] -> {I, Fr};
            [I] -> {I, ""}
        end,
    All = Int ++ Frac,
    Leading = length(lists:takewhile(fun(C) -> C =:= $0 end, All)),
    case lists:dropwhile(fun(C) -> C =:= $0 end, All) of
        "" ->
            {"0", 0};
        Significant ->
            Trimmed = string:trim(Significant, trailing, "0"),
            {Trimmed, Exp + length(Int) - 1 - Leading}
    end.
