%% @doc CEL's optional types, as cel-go's `cel.OptionalTypes' has them at
%% its latest version: `optional.of', `optional.ofNonZeroValue',
%% `optional.none', `value', `hasValue', `optional.unwrap', `unwrapOpt',
%% `first' and `last'. The evaluator implements the rest: optional field
%% selection and indexing (`a.?b', `a[?b]', and selections on optionals),
%% optional entries in list, map and message literals, and `or' and
%% `orValue', which evaluate their argument only when they need it.
%%
%% An optional is `{optional, Value}', or `optional_none'.
-module(cel_expr_ext_optional).

-export([functions/1, is_zero/1]).

%% @doc The extension's functions, comparing values with `Provider'.
-spec functions(cel_expr_provider:provider()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions(Provider) ->
    #{
        {<<"optional.of">>, global} => fun optional_of/1,
        {<<"optional.ofNonZeroValue">>, global} => fun of_non_zero_value/1,
        {<<"optional.none">>, global} => fun none/1,
        {<<"value">>, receiver} => fun value/1,
        {<<"hasValue">>, receiver} => fun(Args) -> has_value(Args, Provider) end,
        {<<"optional.unwrap">>, global} => fun unwrap/1,
        {<<"unwrapOpt">>, receiver} => fun unwrap/1,
        {<<"first">>, receiver} => fun first/1,
        {<<"last">>, receiver} => fun last/1
    }.

optional_of([V]) -> {optional, V}.

of_non_zero_value([V]) ->
    case is_zero(V) of
        true -> optional_none;
        false -> {optional, V}
    end.

none([]) -> optional_none.

value([{optional, V}]) -> V;
value([optional_none]) -> cel_expr:error(<<"optional.none() dereference">>).

has_value([{optional, _}], _Provider) ->
    true;
has_value([optional_none], _Provider) ->
    false;
has_value([{optional, V}, Other], Provider) ->
    cel_expr_value:equal(V, Other, Provider);
has_value([optional_none, _Other], _Provider) ->
    false.

%% The values of a list of optionals that have one.
unwrap([List]) when is_list(List) ->
    lists:filtermap(
        fun
            ({optional, V}) -> {true, V};
            (optional_none) -> false;
            (_) -> cel_expr:error(<<"optional.unwrap: elements must be optionals">>)
        end,
        List
    ).

first([[]]) -> optional_none;
first([[V | _]]) -> {optional, V}.

last([[]]) -> optional_none;
last([List]) when is_list(List) -> {optional, lists:last(List)}.

%% @doc Whether a value is its type's zero value, which
%% `optional.ofNonZeroValue' leaves out.
-spec is_zero(cel_expr_value:value()) -> boolean().
is_zero(null) -> true;
is_zero(false) -> true;
is_zero(0) -> true;
is_zero({uint, 0}) -> true;
is_zero(D) when is_float(D) -> D == 0;
is_zero(<<>>) -> true;
is_zero({bytes, <<>>}) -> true;
is_zero([]) -> true;
is_zero(M) when M =:= #{} -> true;
is_zero({duration, 0}) -> true;
is_zero({timestamp, 0}) -> true;
is_zero({message, _, {pb, <<>>, _}}) -> true;
is_zero(optional_none) -> true;
is_zero(_) -> false.
