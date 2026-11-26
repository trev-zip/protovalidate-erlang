%% @doc Parsed CEL expressions.
%%
%% An expression is a tree of nodes, each with an ID unique within the
%% expression, as in `cel.expr.Expr'. Operators are calls of functions with
%% reserved names, such as `_+_' for addition, `_?_:_' for the conditional
%% and `@in' for `in', and macros are expanded: `has(m.f)' is a select that
%% only tests for presence, and the comprehension macros (`all', `exists',
%% `exists_one', `map', `filter') are comprehensions.
-module(cel_expr_ast).

-export([id/1, debug/1]).

-export_type([
    ast/0,
    expr/0,
    id/0,
    constant/0,
    map_entry/0,
    struct_field/0,
    comprehension/0,
    source_info/0
]).

-type id() :: pos_integer().

%% An int is from -2^63 to 2^63 - 1 and a uint from 0 to 2^64 - 1. A double
%% literal is always finite.
-type constant() ::
    null
    | true
    | false
    | {int, integer()}
    | {uint, non_neg_integer()}
    | {double, float()}
    | {string, binary()}
    | {bytes, binary()}.

-type expr() ::
    {const, id(), constant()}
    | {ident, id(), Name :: binary()}
    | {select, id(), Operand :: expr(), Field :: binary(), TestOnly :: boolean()}
    | {call, id(), Target :: expr() | undefined, Function :: binary(), Args :: [expr()]}
    | {list, id(), Elements :: [expr()], OptionalIndices :: [non_neg_integer()]}
    | {map, id(), [map_entry()]}
    | {struct, id(), MessageName :: binary(), [struct_field()]}
    | {comprehension, id(), comprehension()}.

-type map_entry() :: {id(), Key :: expr(), Value :: expr(), Optional :: boolean()}.

-type struct_field() :: {id(), Field :: binary(), Value :: expr(), Optional :: boolean()}.

%% A loop over `iter_range' (with `iter_var2' for two-variable
%% comprehensions): `accu_var' starts as `accu_init', and becomes
%% `loop_step' for each element while `loop_condition' holds; the
%% comprehension is then `result'.
-type comprehension() :: #{
    iter_var := binary(),
    iter_var2 => binary(),
    iter_range := expr(),
    accu_var := binary(),
    accu_init := expr(),
    loop_condition := expr(),
    loop_step := expr(),
    result := expr()
}.

%% Where each node starts in the source, as a code point offset, and where
%% each line starts.
-type source_info() :: #{
    positions := #{id() => non_neg_integer()},
    line_offsets := [non_neg_integer()]
}.

-type ast() :: #{expr := expr(), source_info := source_info()}.

%% @doc The ID of an expression's root node.
-spec id(expr()) -> id().
id(Expr) -> element(2, Expr).

%% @doc A readable rendering of an expression's tree, in the format of
%% cel-go's debug output: calls as `function(args)', comprehensions as
%% `__comprehension__(...)', and presence tests marked `~test-only~'. As
%% in cel-go's, optional list elements are not marked.
-spec debug(expr()) -> binary().
debug(Expr) ->
    iolist_to_binary(debug(Expr, 0)).

debug({const, _, Value}, _Indent) ->
    constant(Value);
debug({ident, _, Name}, _Indent) ->
    Name;
debug({select, _, Operand, Field, TestOnly}, Indent) ->
    [
        debug(Operand, Indent),
        $.,
        Field,
        case TestOnly of
            true -> <<"~test-only~">>;
            false -> []
        end
    ];
debug({call, _, Target, Function, Args}, Indent) ->
    Receiver =
        case Target of
            undefined -> [];
            _ -> [debug(Target, Indent), $.]
        end,
    [Receiver, Function, $(, items([debug(Arg, Indent + 1) || Arg <- Args], Indent), $)];
debug({list, _, Elements, _Optional}, Indent) ->
    [$[, items([debug(Element, Indent + 1) || Element <- Elements], Indent), $]];
debug({map, _, Entries}, Indent) ->
    Items = [
        [optional(Opt), debug(Key, Indent + 1), $:, debug(Value, Indent + 1)]
     || {_, Key, Value, Opt} <- Entries
    ],
    [${, items(Items, Indent), $}];
debug({struct, _, Name, Fields}, Indent) ->
    Items = [
        [optional(Opt), Field, $:, debug(Value, Indent + 1)]
     || {_, Field, Value, Opt} <- Fields
    ],
    [Name, ${, items(Items, Indent), $}];
debug({comprehension, _, C}, Indent) ->
    I = Indent + 1,
    Var2 =
        case C of
            #{iter_var2 := V2} -> [V2, $,, newline(I)];
            _ -> []
        end,
    [
        <<"__comprehension__(">>,
        newline(I),
        [<<"// Variable">>, newline(I), map_get(iter_var, C), $,, newline(I)],
        Var2,
        [<<"// Target">>, newline(I), debug(map_get(iter_range, C), I), $,, newline(I)],
        [<<"// Accumulator">>, newline(I), map_get(accu_var, C), $,, newline(I)],
        [<<"// Init">>, newline(I), debug(map_get(accu_init, C), I), $,, newline(I)],
        [<<"// LoopCondition">>, newline(I), debug(map_get(loop_condition, C), I), $,, newline(I)],
        [<<"// LoopStep">>, newline(I), debug(map_get(loop_step, C), I), $,, newline(I)],
        [<<"// Result">>, newline(I), debug(map_get(result, C), I), $)]
    ].

items([], _Indent) ->
    [];
items(Items, Indent) ->
    [newline(Indent + 1), lists:join([$,, newline(Indent + 1)], Items), newline(Indent)].

newline(Indent) ->
    [$\n, lists:duplicate(Indent, <<"  ">>)].

optional(true) -> $?;
optional(false) -> [].

constant(null) -> <<"null">>;
constant(true) -> <<"true">>;
constant(false) -> <<"false">>;
constant({int, I}) -> integer_to_binary(I);
constant({uint, U}) -> [integer_to_binary(U), $u];
constant({double, F}) -> format_double(F);
constant({string, S}) -> quote(S);
constant({bytes, B}) -> [$b, quote(B)].

%% A double as Go's `%v' formats it: the shortest digits that read back as
%% the same value, in exponent form below 1e-4 and from 1e21.
format_double(F) ->
    {Digits, Exp} = shortest_digits(F),
    Sign =
        case F < 0 orelse (F == 0 andalso <<F/float>> =/= <<0.0/float>>) of
            true -> "-";
            false -> ""
        end,
    N = length(Digits),
    Text =
        if
            Digits =:= "0" ->
                "0";
            Exp < -4; Exp >= 21 ->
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
                Mantissa ++ "e" ++ ExpSign ++ lists:duplicate(max(0, 2 - length(ExpDigits)), $0) ++
                    ExpDigits;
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
            Trimmed = lists:reverse(
                lists:dropwhile(fun(C) -> C =:= $0 end, lists:reverse(Significant))
            ),
            {Trimmed, Exp + length(Int) - 1 - Leading}
    end.

%% A string or bytes in double quotes, with the escapes of Go's
%% `strconv.Quote' for quotes, backslashes and control characters.
quote(Bin) ->
    [$", quote_chars(Bin), $"].

quote_chars(<<>>) ->
    [];
quote_chars(<<$", Rest/binary>>) ->
    [<<"\\\"">> | quote_chars(Rest)];
quote_chars(<<$\\, Rest/binary>>) ->
    [<<"\\\\">> | quote_chars(Rest)];
quote_chars(<<7, Rest/binary>>) ->
    [<<"\\a">> | quote_chars(Rest)];
quote_chars(<<8, Rest/binary>>) ->
    [<<"\\b">> | quote_chars(Rest)];
quote_chars(<<12, Rest/binary>>) ->
    [<<"\\f">> | quote_chars(Rest)];
quote_chars(<<10, Rest/binary>>) ->
    [<<"\\n">> | quote_chars(Rest)];
quote_chars(<<13, Rest/binary>>) ->
    [<<"\\r">> | quote_chars(Rest)];
quote_chars(<<9, Rest/binary>>) ->
    [<<"\\t">> | quote_chars(Rest)];
quote_chars(<<11, Rest/binary>>) ->
    [<<"\\v">> | quote_chars(Rest)];
quote_chars(<<C, Rest/binary>>) when C < 16#20; C =:= 16#7F ->
    [io_lib:format("\\x~2.16.0b", [C]) | quote_chars(Rest)];
quote_chars(<<C/utf8, Rest/binary>>) ->
    [<<C/utf8>> | quote_chars(Rest)];
quote_chars(<<C, Rest/binary>>) ->
    [io_lib:format("\\x~2.16.0b", [C]) | quote_chars(Rest)].
