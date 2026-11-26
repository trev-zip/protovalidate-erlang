%% @doc The math extension, as cel-go's `ext.Math' has it at its latest
%% version: `math.greatest' and `math.least' (macros, over `math.@max' and
%% `math.@min'), `math.ceil', `math.floor', `math.round', `math.trunc',
%% `math.isInf', `math.isNaN', `math.isFinite', `math.abs', `math.sign',
%% `math.sqrt', and the bitwise `math.bitAnd', `math.bitOr',
%% `math.bitXor', `math.bitNot', `math.bitShiftLeft' and
%% `math.bitShiftRight', on 64-bit ints and uints.
-module(cel_expr_ext_math).

-export([functions/0]).

-define(INT64_MIN, -16#8000000000000000).
-define(UINT64_MASK, 16#FFFFFFFFFFFFFFFF).
%% Doubles at least this large are integers.
-define(INTEGRAL, 4503599627370496.0).
-define(IS_NUMBER(X),
    (is_integer(X) orelse is_float(X) orelse X =:= nan orelse X =:= infinity orelse
        X =:= '-infinity' orelse
        (is_tuple(X) andalso tuple_size(X) =:= 2 andalso element(1, X) =:= uint))
).

%% @doc The extension's functions.
-spec functions() -> #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions() ->
    Global = #{
        <<"math.@max">> => fun(Args) -> extremum(Args, gt, <<"math.@max">>) end,
        <<"math.@min">> => fun(Args) -> extremum(Args, lt, <<"math.@min">>) end,
        <<"math.ceil">> => fun([D]) -> integral(D, fun erlang:ceil/1) end,
        <<"math.floor">> => fun([D]) -> integral(D, fun erlang:floor/1) end,
        <<"math.round">> => fun([D]) -> integral(D, fun erlang:round/1) end,
        <<"math.trunc">> => fun([D]) -> integral(D, fun erlang:trunc/1) end,
        <<"math.isInf">> => fun is_inf/1,
        <<"math.isNaN">> => fun is_nan/1,
        <<"math.isFinite">> => fun is_finite/1,
        <<"math.abs">> => fun absolute/1,
        <<"math.sign">> => fun sign/1,
        <<"math.sqrt">> => fun sqrt/1,
        <<"math.bitAnd">> => fun(Args) -> bitwise(Args, fun(A, B) -> A band B end) end,
        <<"math.bitOr">> => fun(Args) -> bitwise(Args, fun(A, B) -> A bor B end) end,
        <<"math.bitXor">> => fun(Args) -> bitwise(Args, fun(A, B) -> A bxor B end) end,
        <<"math.bitNot">> => fun bit_not/1,
        <<"math.bitShiftLeft">> => fun shift_left/1,
        <<"math.bitShiftRight">> => fun shift_right/1
    },
    #{{Name, global} => Fun || Name := Fun <- Global}.

%%% Greatest and least

%% The greatest (`gt') or least (`lt') of a number, two, or a list.
extremum([[]], _Order, Function) ->
    cel_expr:error(<<Function/binary, "(list) argument must not be empty">>);
extremum([[First | Rest]], Order, Function) ->
    case lists:foldl(fun(X, Acc) -> pick(Acc, X, Order, Function) end, First, Rest) of
        Result when ?IS_NUMBER(Result) -> Result;
        _ -> cel_expr:error(<<"no such overload: ", Function/binary>>)
    end;
extremum([X], _Order, _Function) when ?IS_NUMBER(X) ->
    X;
extremum([A, B], Order, Function) when ?IS_NUMBER(A), ?IS_NUMBER(B) ->
    pick(A, B, Order, Function).

pick(A, B, Order, Function) ->
    case cel_expr_value:compare(A, B) of
        unordered -> cel_expr:error(<<"NaN values cannot be ordered: ", Function/binary>>);
        Order -> A;
        eq -> A;
        _ -> B
    end.

%%% Doubles

%% A double rounded to an integer by `Round', keeping its sign when it
%% rounds to zero.
integral(D, Round) when is_float(D), abs(D) < ?INTEGRAL ->
    case float(Round(D)) of
        R when R == 0 -> signed_zero(D);
        R -> R
    end;
integral(D, _Round) when is_float(D); D =:= nan; D =:= infinity; D =:= '-infinity' ->
    D.

%% Zero with the sign of `D'.
signed_zero(D) ->
    case <<D/float>> of
        <<1:1, _:63>> -> -0.0;
        _ -> 0.0
    end.

is_inf([D]) when is_float(D); D =:= nan -> false;
is_inf([D]) when D =:= infinity; D =:= '-infinity' -> true.

is_nan([D]) when is_float(D); D =:= infinity; D =:= '-infinity' -> false;
is_nan([nan]) -> true.

is_finite([D]) when is_float(D) -> true;
is_finite([D]) when D =:= nan; D =:= infinity; D =:= '-infinity' -> false.

absolute([D]) when is_float(D), D == 0 -> 0.0;
absolute([D]) when is_float(D) -> erlang:abs(D);
absolute([D]) when D =:= infinity; D =:= '-infinity' -> infinity;
absolute([nan]) -> nan;
absolute([?INT64_MIN]) -> cel_expr:error(<<"integer overflow">>);
absolute([I]) when is_integer(I) -> erlang:abs(I);
absolute([{uint, _} = U]) -> U.

sign([nan]) -> nan;
sign([infinity]) -> 1.0;
sign(['-infinity']) -> -1.0;
sign([D]) when is_float(D), D > 0 -> 1.0;
sign([D]) when is_float(D), D < 0 -> -1.0;
sign([D]) when is_float(D) -> 0.0;
sign([I]) when is_integer(I), I > 0 -> 1;
sign([I]) when is_integer(I), I < 0 -> -1;
sign([I]) when is_integer(I) -> 0;
sign([{uint, 0}]) -> {uint, 0};
sign([{uint, _}]) -> {uint, 1}.

sqrt([D]) when is_float(D), D >= 0 -> math:sqrt(D);
sqrt([D]) when is_float(D) -> nan;
sqrt([infinity]) -> infinity;
sqrt([D]) when D =:= nan; D =:= '-infinity' -> nan;
sqrt([I]) when is_integer(I) -> sqrt([float(I)]);
sqrt([{uint, U}]) -> sqrt([float(U)]).

%%% Bits

bitwise([A, B], Op) when is_integer(A), is_integer(B) -> Op(A, B);
bitwise([{uint, A}, {uint, B}], Op) -> {uint, Op(A, B)}.

bit_not([I]) when is_integer(I) -> bnot I;
bit_not([{uint, U}]) -> {uint, bnot U band ?UINT64_MASK}.

shift_left([V, Bits]) when
    is_integer(Bits), Bits < 0, (is_integer(V) orelse element(1, V) =:= uint)
->
    negative_offset(<<"math.bitShiftLeft()">>, Bits);
shift_left([I, Bits]) when is_integer(I), is_integer(Bits) ->
    int64(shift(I band ?UINT64_MASK, Bits));
shift_left([{uint, U}, Bits]) when is_integer(Bits) ->
    {uint, shift(U, Bits)}.

shift(_V, Bits) when Bits >= 64 -> 0;
shift(V, Bits) -> (V bsl Bits) band ?UINT64_MASK.

%% Right shifts are logical, on ints as on uints.
shift_right([V, Bits]) when
    is_integer(Bits), Bits < 0, (is_integer(V) orelse element(1, V) =:= uint)
->
    negative_offset(<<"math.bitShiftRight()">>, Bits);
shift_right([I, Bits]) when is_integer(I), is_integer(Bits) ->
    int64((I band ?UINT64_MASK) bsr Bits);
shift_right([{uint, U}, Bits]) when is_integer(Bits) ->
    {uint, U bsr Bits}.

int64(U) when U > 16#7FFFFFFFFFFFFFFF -> U - 16#10000000000000000;
int64(U) -> U.

-spec negative_offset(binary(), integer()) -> no_return().
negative_offset(Function, Bits) ->
    cel_expr:error(<<Function/binary, " negative offset: ", (integer_to_binary(Bits))/binary>>).
