%% @doc The CEL evaluator: plans a parsed expression once, as nested
%% closures, then evaluates the plan against activations.
%%
%% Planning resolves what does not depend on the activation: comprehension
%% variables, the candidates a qualified name may refer to in the
%% container, types and enum values, functions, and regular expressions
%% with constant patterns. Calls of standard functions whose arguments are
%% all constant, and selections and `has()' tests of constants, are
%% evaluated while planning, unless they fail, so that their errors still
%% happen only if evaluation reaches them; so are `&&', `||' and `?:' with
%% sides that decide them.
%%
%% Errors are thrown as `{cel_expr_error, Message}' and caught where CEL
%% absorbs them: `false && error' is `false', `true || error' is `true',
%% and `@not_strictly_false(error)', the loop condition of `all' and
%% `exists', is `true'.
-module(cel_expr_eval).

-export([plan/2, eval/2, folded/1]).

-export_type([env/0, program/0, activation/0, function_impl/0, extension/0]).

%% Implementations of functions by name and call style, called with the
%% arguments' values (a receiver first). A function returns a value, fails
%% with {@link cel_expr:error/1}, or has no clause for the arguments, which
%% is a "no such overload" error.
-type function_impl() :: fun(([cel_expr_value:value()]) -> cel_expr_value:value()).

%% `container' is the protobuf package or message names are resolved in,
%% `provider' reads messages, `extensions' adds extension libraries (see
%% {@link cel_expr}), `functions' adds or replaces functions, `constants'
%% binds variables whose values are known when the expression is planned,
%% which planning folds into it, and `regex' is what runs `matches' and the
%% regex extension (`re' unless it says otherwise, or `re2'; see
%% {@link cel_expr}).
-type env() :: #{
    container => binary(),
    constants => #{binary() => cel_expr_value:value()},
    provider => cel_expr_provider:provider(),
    extensions => [extension()],
    functions => #{{binary(), cel_expr_stdlib:style()} => function_impl()},
    regex => cel_expr_stdlib:regex_backend()
}.

-type extension() ::
    bindings
    | block
    | comprehensions
    | encoders
    | lists
    | math
    | network
    | optional
    | protos
    | regex
    | sets
    | strings.

%% Variables by name, or a function that finds them. A variable whose value
%% is `{error, Message}' fails the expressions that use it.
-type activation() ::
    #{binary() => cel_expr_value:value() | {error, binary()}}
    | fun((binary()) -> {ok, cel_expr_value:value() | {error, binary()}} | error).

-opaque program() :: plan().

-type plan() :: {const, cel_expr_value:value()} | {dyn, fun((act()) -> cel_expr_value:value())}.

%% Comprehension variables, and the activation.
-type act() :: {#{binary() => cel_expr_value:value()}, activation()}.

%% Plans that only fail, as they are meant to.
-dialyzer({nowarn_function, [failing/1, unknown_function/2]}).

-record(env, {
    container :: binary(),
    constants :: #{binary() => cel_expr_value:value()},
    provider :: cel_expr_provider:provider(),
    functions :: #{{binary(), cel_expr_stdlib:style()} => function_impl()},
    ctx :: cel_expr_stdlib:context(),
    %% Whether the optional extension's `or' and `orValue' are lazy.
    optional :: boolean(),
    %% Whether `cel.@block' binds its slots (the bindings extension).
    block :: boolean(),
    %% Whether `net.IP' and `net.CIDR' name types (the network extension).
    network :: boolean()
}).

%% @doc Plans an expression.
-spec plan(cel_expr_ast:ast(), env()) -> program().
plan(#{expr := Expr}, Options) ->
    Provider = maps:get(provider, Options, undefined),
    Extensions = maps:get(extensions, Options, []),
    Ctx = #{provider => Provider, regex => maps:get(regex, Options, re)},
    Env = #env{
        container = maps:get(container, Options, <<>>),
        constants = maps:get(constants, Options, #{}),
        provider = Provider,
        functions = maps:merge(
            lists:foldl(
                fun(Extension, Acc) ->
                    %% Extensions may overload the same function, as the
                    %% strings and lists extensions do `reverse'.
                    maps:merge_with(
                        fun(_, First, Second) -> either(First, Second) end,
                        Acc,
                        extension_functions(Extension, Ctx)
                    )
                end,
                #{},
                lists:usort(Extensions)
            ),
            maps:get(functions, Options, #{})
        ),
        ctx = Ctx,
        optional = lists:member(optional, Extensions),
        block = lists:member(bindings, Extensions),
        network = lists:member(network, Extensions)
    },
    p(Expr, #{}, Env).

extension_functions(strings, _Ctx) ->
    cel_expr_ext_strings:functions();
extension_functions(optional, #{provider := Provider}) ->
    cel_expr_ext_optional:functions(Provider);
extension_functions(comprehensions, _Ctx) ->
    #{{<<"cel.@mapInsert">>, global} => fun map_insert/1};
extension_functions(encoders, _Ctx) ->
    cel_expr_ext_encoders:functions();
extension_functions(lists, #{provider := Provider}) ->
    cel_expr_ext_lists:functions(Provider);
extension_functions(math, _Ctx) ->
    cel_expr_ext_math:functions();
extension_functions(network, _Ctx) ->
    cel_expr_ext_network:functions();
extension_functions(regex, #{regex := Backend}) ->
    cel_expr_ext_regex:functions(Backend);
extension_functions(sets, #{provider := Provider}) ->
    cel_expr_ext_sets:functions(Provider);
extension_functions(Extension, _Ctx) when
    Extension =:= bindings; Extension =:= block; Extension =:= protos
->
    #{}.

%% @doc The value of a planned expression that planning found, as it does
%% not depend on the activation, or `error'.
-spec folded(program()) -> {ok, cel_expr_value:value()} | error.
folded({const, Value}) -> {ok, Value};
folded({dyn, _}) -> error.

%% @doc Evaluates a planned expression.
-spec eval(program(), activation()) -> {ok, cel_expr_value:value()} | {error, binary()}.
eval(Program, Activation) ->
    try
        {ok, run(Program, {#{}, Activation})}
    catch
        throw:{cel_expr_error, Message} -> {error, Message}
    end.

run({const, Value}, _Act) -> Value;
run({dyn, Fun}, Act) -> Fun(Act).

%% Runs a plan, catching its error.
try_run(Plan, Act) ->
    try
        run(Plan, Act)
    catch
        throw:{cel_expr_error, _} = Error -> {'$error', Error}
    end.

%% A plan that fails with the error that planning ran into.
failing(Error) ->
    {dyn, fun(_) -> throw(Error) end}.

%%% Planning

p({const, _, Constant}, _Scope, _Env) ->
    {const, constant(Constant)};
p({ident, _, Name}, Scope, Env) ->
    case is_map_key(Name, Scope) of
        true -> {dyn, fun({Vars, _}) -> local(Name, Vars) end};
        false -> qualified(Name, [], Env)
    end;
p({select, _, Operand, Field, false} = Expr, Scope, Env) ->
    case qualified_name(Expr, Scope) of
        {ok, Name, Parts} ->
            qualified(Name, Parts, Env);
        error ->
            select(p(Operand, Scope, Env), Field, Env)
    end;
p({select, _, Operand, Field, true}, Scope, Env) ->
    Provider = Env#env.provider,
    unary(p(Operand, Scope, Env), fun(Value) -> has(Value, Field, Provider) end, true);
p({call, _, undefined, <<"_&&_">>, [L, R]}, Scope, Env) ->
    logic(false, p(L, Scope, Env), p(R, Scope, Env));
p({call, _, undefined, <<"_||_">>, [L, R]}, Scope, Env) ->
    logic(true, p(L, Scope, Env), p(R, Scope, Env));
p({call, _, undefined, <<"_?_:_">>, [C, T, F]}, Scope, Env) ->
    conditional(p(C, Scope, Env), p(T, Scope, Env), p(F, Scope, Env));
p({call, _, undefined, <<"@not_strictly_false">>, [A]}, Scope, Env) ->
    case p(A, Scope, Env) of
        {const, Value} ->
            {const, Value =/= false};
        Plan ->
            {dyn, fun(Act) ->
                case try_run(Plan, Act) of
                    false -> false;
                    _ -> true
                end
            end}
    end;
p(
    {call, _, undefined, <<"cel.@block">>, [{list, _, Slots, []}, Body]},
    Scope,
    #env{block = true} = Env
) ->
    block(Slots, Body, Scope, Env);
p({call, _, undefined, <<"_?._">>, [Operand, {const, _, {string, Field}}]}, Scope, Env) ->
    Provider = Env#env.provider,
    unary(p(Operand, Scope, Env), fun(Value) -> optional_select(Value, Field, Provider) end, true);
p({call, _, Target, Name, [Arg]}, Scope, #env{optional = true} = Env) when
    Target =/= undefined, (Name =:= <<"or">> orelse Name =:= <<"orValue">>)
->
    optional_or(Name, p(Target, Scope, Env), p(Arg, Scope, Env));
p({call, _, Target, Name, Args}, Scope, Env) ->
    case namespaced_function(Target, Name, Scope, Env) of
        {ok, FullName} ->
            call(FullName, global, [p(A, Scope, Env) || A <- Args], Env);
        error when Target =:= undefined ->
            call(Name, global, [p(A, Scope, Env) || A <- Args], Env);
        error ->
            call(Name, receiver, [p(A, Scope, Env) || A <- [Target | Args]], Env)
    end;
p({list, _, Elements, []}, Scope, Env) ->
    all([p(E, Scope, Env) || E <- Elements], fun(Values) -> Values end);
p({list, _, Elements, Optional}, Scope, Env) ->
    Flags = [lists:member(I, Optional) || I <- lists:seq(0, length(Elements) - 1)],
    all([p(E, Scope, Env) || E <- Elements], fun(Values) ->
        [V || {Opt, Value} <- lists:zip(Flags, Values), {ok, V} <- [optional_entry(Opt, Value)]]
    end);
p({map, _, Entries}, Scope, Env) ->
    Flags = [Opt || {_, _, _, Opt} <- Entries],
    Plans = lists:append([[p(K, Scope, Env), p(V, Scope, Env)] || {_, K, V, _} <- Entries]),
    all(Plans, fun(KeysAndValues) -> new_map(present_pairs(Flags, KeysAndValues)) end);
p({struct, _, Name, Fields}, Scope, Env) ->
    Names = [F || {_, F, _, _} <- Fields],
    Flags = [Opt || {_, _, _, Opt} <- Fields],
    Plans = [p(V, Scope, Env) || {_, _, V, _} <- Fields],
    case message_type(Name, Env) of
        {ok, Type} ->
            Provider = Env#env.provider,
            all(Plans, fun(Values) ->
                Present = [
                    {N, V}
                 || {N, Opt, Value} <- lists:zip3(Names, Flags, Values),
                    {ok, V} <- [optional_entry(Opt, Value)]
                ],
                new_message(Type, Present, Provider)
            end);
        error ->
            failing(err(<<"unknown type: ", Name/binary>>))
    end;
p({comprehension, _, C}, Scope, Env) ->
    comprehension(C, Scope, Env).

constant({int, I}) -> I;
constant({uint, U}) -> {uint, U};
constant({double, D}) -> D;
constant({string, S}) -> S;
constant({bytes, B}) -> {bytes, B};
constant(Atom) -> Atom.

err(Message) ->
    {cel_expr_error, Message}.

%% A comprehension variable: an accumulator may hold an error, which an
%% `&&' or `||' in the next step may still absorb.
local(Name, Vars) ->
    case map_get(Name, Vars) of
        {'$error', Error} -> throw(Error);
        Value -> Value
    end.

%% A plan applying `Fun' to one operand, folded when the operand is
%% constant and `Fold' allows it.
unary({const, Value}, Fun, true) ->
    fold(fun() -> Fun(Value) end);
unary(Plan, Fun, _Fold) ->
    {dyn, fun(Act) -> Fun(run(Plan, Act)) end}.

%% A plan applying `Fun' to the values of `Plans', folded when they are
%% all constant.
all(Plans, Fun) ->
    case lists:all(fun(P) -> element(1, P) =:= const end, Plans) of
        true -> fold(fun() -> Fun([V || {const, V} <- Plans]) end);
        false -> {dyn, fun(Act) -> Fun([run(P, Act) || P <- Plans]) end}
    end.

fold(Fun) ->
    try
        {const, Fun()}
    catch
        throw:{cel_expr_error, _} = Error -> failing(Error)
    end.

%%% Names

%% A select chain of identifiers as a qualified name, unless it starts with
%% a comprehension variable: its parts, and the full name.
qualified_name(Expr, Scope) ->
    case parts(Expr, Scope, []) of
        {ok, [First | Rest]} -> {ok, First, Rest};
        error -> error
    end.

parts({ident, _, Name}, Scope, Acc) ->
    case is_map_key(Name, Scope) of
        true -> error;
        false -> {ok, [Name | Acc]}
    end;
parts({select, _, Operand, Field, false}, Scope, Acc) ->
    parts(Operand, Scope, [Field | Acc]);
parts(_, _Scope, _Acc) ->
    error.

%% The name `First.Rest...': the longest prefix that names a variable, a
%% type or an enum value in the container, with the rest selecting fields.
qualified(First, Rest, #env{constants = Constants} = Env) when is_map_key(First, Constants) ->
    lists:foldl(
        fun(Field, Plan) -> select(Plan, Field, Env) end, {const, map_get(First, Constants)}, Rest
    );
qualified(First, Rest, Env) ->
    Absolute = binary:first(First) =:= $.,
    Parts = [string:trim(First, leading, ".") | Rest],
    Candidates = [
        {Name, Selects, static(Name, Env)}
     || N <- lists:seq(length(Parts), 1, -1),
        {Prefix, Selects} <- [lists:split(N, Parts)],
        Name <- candidates(join(Prefix), Absolute, Env#env.container)
    ],
    FullName = join(Parts),
    {dyn, fun({_, Activation}) -> resolve(Candidates, Activation, FullName, Env) end}.

resolve([], _Activation, FullName, _Env) ->
    throw(err(<<"no such attribute: ", FullName/binary>>));
resolve([{Name, Selects, Static} | Rest], Activation, FullName, Env) ->
    case lookup(Name, Activation) of
        {ok, {error, Message}} when is_binary(Message) ->
            throw(err(Message));
        {ok, Value} ->
            select_all(Value, Selects, Env);
        error ->
            case Static of
                {ok, Value} -> select_all(Value, Selects, Env);
                error -> resolve(Rest, Activation, FullName, Env)
            end
    end.

lookup(Name, Activation) when is_map(Activation) -> maps:find(Name, Activation);
lookup(Name, Activation) when is_function(Activation, 1) -> Activation(Name).

select_all(Value, Selects, Env) ->
    lists:foldl(fun(Field, V) -> select_field(V, Field, Env#env.provider) end, Value, Selects).

%% What a name refers to regardless of the activation: a type or an enum
%% value.
static(Name, #env{provider = Provider, network = Network}) ->
    case builtin_type(Name) orelse (Network andalso is_network_type(Name)) of
        true ->
            {ok, {type, Name}};
        false ->
            case cel_expr_provider:find_enum_value(Provider, Name) of
                {ok, Number} ->
                    {ok, Number};
                error ->
                    case cel_expr_provider:find_type(Provider, Name) of
                        true -> {ok, {type, Name}};
                        false -> error
                    end
            end
    end.

builtin_type(Name) ->
    lists:member(Name, [
        <<"bool">>,
        <<"int">>,
        <<"uint">>,
        <<"double">>,
        <<"string">>,
        <<"bytes">>,
        <<"list">>,
        <<"map">>,
        <<"null_type">>,
        <<"type">>,
        <<"optional_type">>,
        <<"google.protobuf.Timestamp">>,
        <<"google.protobuf.Duration">>
    ]).

is_network_type(Name) -> Name =:= <<"net.IP">> orelse Name =:= <<"net.CIDR">>.

%% The full names `Name' may stand for in `Container', most specific
%% first: in `a.b', `x' is `a.b.x', `a.x' or `x'.
candidates(Name, true, _Container) ->
    [Name];
candidates(Name, false, <<>>) ->
    [Name];
candidates(Name, false, Container) ->
    Scopes = binary:split(Container, <<".">>, [global]),
    [
        join(lists:sublist(Scopes, N) ++ [Name])
     || N <- lists:seq(length(Scopes), 1, -1)
    ] ++ [Name].

join(Parts) ->
    iolist_to_binary(lists:join(<<".">>, Parts)).

%%% Fields

select(Plan, Field, Env) ->
    Provider = Env#env.provider,
    unary(Plan, fun(Value) -> select_field(Value, Field, Provider) end, true).

%% Selections on an optional are optional too.
select_field({optional, _} = Optional, Field, Provider) ->
    optional_select(Optional, Field, Provider);
select_field(optional_none, _Field, _Provider) ->
    optional_none;
select_field(Map, Field, _Provider) when is_map(Map) ->
    case maps:find(Field, Map) of
        {ok, Value} -> Value;
        error -> throw(err(<<"no such key: ", Field/binary>>))
    end;
select_field({message, Type, Raw}, Field, Provider) ->
    cel_expr_provider:field(Provider, Type, Raw, Field);
select_field(Value, Field, _Provider) ->
    Type = cel_expr_value:type_name(Value),
    throw(err(<<"type '", Type/binary, "' has no field '", Field/binary, "'">>)).

has(optional_none, _Field, _Provider) ->
    false;
has({optional, Value}, Field, Provider) ->
    has(Value, Field, Provider);
has(Map, Field, _Provider) when is_map(Map) ->
    is_map_key(Field, Map);
has({message, Type, Raw}, Field, Provider) ->
    cel_expr_provider:has_field(Provider, Type, Raw, Field);
has(Value, Field, _Provider) ->
    Type = cel_expr_value:type_name(Value),
    throw(err(<<"type '", Type/binary, "' has no field '", Field/binary, "'">>)).

%%% Optionals

%% `a.?f': `a.f' if `a' has the field (or key) `f', as an optional.
optional_select(optional_none, _Field, _Provider) ->
    optional_none;
optional_select({optional, Value}, Field, Provider) ->
    optional_select(Value, Field, Provider);
optional_select(Map, Field, _Provider) when is_map(Map) ->
    case maps:find(Field, Map) of
        {ok, Value} -> {optional, Value};
        error -> optional_none
    end;
optional_select({message, Type, Raw} = Message, Field, Provider) ->
    case cel_expr_provider:has_field(Provider, Type, Raw, Field) of
        true -> {optional, select_field(Message, Field, Provider)};
        false -> optional_none
    end;
optional_select(Value, Field, _Provider) ->
    Type = cel_expr_value:type_name(Value),
    throw(err(<<"type '", Type/binary, "' has no field '", Field/binary, "'">>)).

%% An entry of a literal: kept if it is not optional, or is an optional
%% with a value, which it is then.
optional_entry(false, Value) ->
    {ok, Value};
optional_entry(true, {optional, Value}) ->
    {ok, Value};
optional_entry(true, optional_none) ->
    skip;
optional_entry(true, Value) ->
    throw(err(<<"optional entry of type ", (cel_expr_value:type_name(Value))/binary>>)).

present_pairs([], []) ->
    [];
present_pairs([Opt | Flags], [K, V | Rest]) ->
    case optional_entry(Opt, V) of
        {ok, Value} -> [K, Value | present_pairs(Flags, Rest)];
        skip -> present_pairs(Flags, Rest)
    end.

%% `o.or(p)' and `o.orValue(v)', which evaluate their argument only when
%% `o' has no value.
optional_or(Name, Target, Arg) ->
    {dyn, fun(Act) ->
        case {run(Target, Act), Name} of
            {{optional, _} = Optional, <<"or">>} ->
                Optional;
            {{optional, Value}, <<"orValue">>} ->
                Value;
            {optional_none, <<"or">>} ->
                optional_result(run(Arg, Act));
            {optional_none, <<"orValue">>} ->
                run(Arg, Act);
            {Other, _} ->
                throw(
                    err(
                        <<"no such overload: ", Name/binary, "(",
                            (cel_expr_value:type_name(Other))/binary, ")">>
                    )
                )
        end
    end}.

optional_result({optional, _} = Optional) ->
    Optional;
optional_result(optional_none) ->
    optional_none;
optional_result(Other) ->
    throw(
        err(
            <<"no such overload: or(optional_type, ", (cel_expr_value:type_name(Other))/binary,
                ")">>
        )
    ).

%%% Logic

%% `&&' (`Absorbing' false) or `||' (true): the absorbing value wins over
%% errors on either side. A constant side is folded: an absorbing one is
%% the result, and a boolean other one leaves the other side, which must
%% be a boolean.
logic(Absorbing, {const, Absorbing}, _R) ->
    {const, Absorbing};
logic(Absorbing, _L, {const, Absorbing}) ->
    {const, Absorbing};
logic(_Absorbing, {const, Left}, R) when is_boolean(Left) ->
    boolean(R);
logic(_Absorbing, L, {const, Right}) when is_boolean(Right) ->
    boolean(L);
logic(Absorbing, L, R) ->
    {dyn, fun(Act) ->
        case try_run(L, Act) of
            Absorbing ->
                Absorbing;
            Left ->
                case try_run(R, Act) of
                    Absorbing -> Absorbing;
                    Right when is_boolean(Left), is_boolean(Right) -> Right;
                    Right -> throw(logic_error(Left, Right))
                end
        end
    end}.

logic_error({'$error', Error}, _Right) -> Error;
logic_error(Left, _Right) when not is_boolean(Left) -> err(no_overload_message(Left));
logic_error(_Left, {'$error', Error}) -> Error;
logic_error(_Left, Right) -> err(no_overload_message(Right)).

%% A plan whose value must be a boolean, as an operand of `&&' or `||'.
boolean({const, Value}) when is_boolean(Value) ->
    {const, Value};
boolean({const, Value}) ->
    failing(err(no_overload_message(Value)));
boolean(Plan) ->
    {dyn, fun(Act) ->
        case run(Plan, Act) of
            Value when is_boolean(Value) -> Value;
            Value -> throw(err(no_overload_message(Value)))
        end
    end}.

no_overload_message(Value) ->
    <<"no such overload: logical operator on ", (cel_expr_value:type_name(Value))/binary>>.

conditional({const, true}, T, _F) ->
    T;
conditional({const, false}, _T, F) ->
    F;
conditional(C, T, F) ->
    {dyn, fun(Act) ->
        case run(C, Act) of
            true ->
                run(T, Act);
            false ->
                run(F, Act);
            Other ->
                throw(
                    err(<<"no such overload: _?_:_ on ", (cel_expr_value:type_name(Other))/binary>>)
                )
        end
    end}.

%%% Calls

%% A receiver call on a qualified name that, with the function's name,
%% names a global function: `math.greatest(1, 2)'.
namespaced_function(undefined, _Name, _Scope, _Env) ->
    error;
namespaced_function(Target, Name, Scope, Env) ->
    case qualified_name(Target, Scope) of
        {ok, First, Rest} ->
            FullName = join([First | Rest] ++ [Name]),
            case function(FullName, global, Env) of
                undefined -> error;
                _ -> {ok, FullName}
            end;
        error ->
            error
    end.

call(<<"matches">> = Name, Style, [S, {const, Pattern}], #env{ctx = #{regex := Backend}} = Env) when
    is_binary(Pattern)
->
    %% The pattern compiles once.
    case fold(fun() -> cel_expr_stdlib:regex(Pattern, Backend) end) of
        {const, Regex} -> call(Name, Style, [S, {const, Regex}], Env);
        Failing -> Failing
    end;
call(Name, Style, Args, Env) ->
    case function(Name, Style, Env) of
        {stdlib, Ctx} ->
            all(Args, fun(Values) -> cel_expr_stdlib:call(Name, Style, Values, Ctx) end);
        {custom, Fun} ->
            Compiled = constant_regex(Name, Fun, Args, Env),
            {dyn, fun(Act) -> custom(Name, Compiled, [run(A, Act) || A <- Args]) end};
        undefined ->
            unknown_function(Name, Args)
    end.

%% A function of the regex extension called with a constant pattern, with
%% the pattern compiled once, or any other function as it is.
constant_regex(Name, Fun, [_, {const, Pattern} | _], #env{ctx = #{regex := Backend}}) when
    is_binary(Pattern)
->
    case erlang:fun_info(Fun, module) of
        {module, cel_expr_ext_regex} -> cel_expr_ext_regex:function(Name, Pattern, Backend);
        _ -> Fun
    end;
constant_regex(_Name, Fun, _Args, _Env) ->
    Fun.

%% A call of a function that is not defined, which fails once its
%% arguments are evaluated without error.
unknown_function(Name, Args) ->
    {dyn, fun(Act) ->
        _ = [run(A, Act) || A <- Args],
        throw(err(<<"unknown function: ", Name/binary>>))
    end}.

function(Name, Style, #env{functions = Functions, ctx = Ctx}) ->
    case maps:find({Name, Style}, Functions) of
        {ok, Fun} ->
            {custom, Fun};
        error ->
            case cel_expr_stdlib:defines(Name, Style) of
                true -> {stdlib, Ctx};
                false -> undefined
            end
    end.

%% Calls a custom function, for which a missing clause in its module is a
%% missing overload.
custom(Name, Fun, Args) ->
    try
        Fun(Args)
    catch
        error:function_clause:Stack ->
            case own_clause(Fun, Stack) of
                true ->
                    Types = lists:join(<<", ">>, [cel_expr_value:type_name(A) || A <- Args]),
                    throw(err(iolist_to_binary([<<"no such overload: ">>, Name, $(, Types, $)])));
                false ->
                    erlang:raise(error, function_clause, Stack)
            end
    end.

%% Whether a function clause error is in the module of `Fun'.
own_clause(Fun, [{Module, _, _, _} | _]) ->
    erlang:fun_info(Fun, module) =:= {module, Module};
own_clause(_Fun, _Stack) ->
    false.

%% Two implementations of a function, as one: the second for arguments the
%% first has no clause for.
either(First, Second) ->
    fun(Args) ->
        try
            First(Args)
        catch
            error:function_clause:Stack ->
                case own_clause(First, Stack) of
                    true -> second(Second, Args);
                    false -> erlang:raise(error, function_clause, Stack)
                end
        end
    end.

second(Second, Args) ->
    try
        Second(Args)
    catch
        error:function_clause:Stack ->
            case own_clause(Second, Stack) of
                true -> erlang:error(function_clause);
                false -> erlang:raise(error, function_clause, Stack)
            end
    end.

%%% Literals

%% `cel.@mapInsert(m, k, v)' and `cel.@mapInsert(m, other)', which the
%% two-variable comprehensions build maps with: `m' with new keys.
map_insert([Map, Other]) when is_map(Map), is_map(Other) ->
    maps:fold(fun(K, V, Acc) -> map_insert([Acc, K, V]) end, Map, Other);
map_insert([Map, K, V]) when is_map(Map) ->
    case is_key(K) of
        false ->
            throw(err(<<"unsupported map key type: ", (cel_expr_value:type_name(K))/binary>>));
        true ->
            case lists:any(fun(Existing) -> same_key(K, Existing) end, maps:keys(Map)) of
                true ->
                    Key =
                        case K of
                            {uint, N} -> integer_to_binary(N);
                            _ when is_integer(K) -> integer_to_binary(K);
                            _ when is_boolean(K) -> atom_to_binary(K);
                            _ -> K
                        end,
                    throw(err(<<"insert failed: key ", Key/binary, " already exists">>));
                false ->
                    Map#{K => V}
            end
    end.

new_map(KeysAndValues) ->
    new_map(KeysAndValues, #{}).

new_map([], Map) ->
    Map;
new_map([K, V | Rest], Map) ->
    case is_key(K) of
        false ->
            throw(err(<<"unsupported map key type: ", (cel_expr_value:type_name(K))/binary>>));
        true ->
            case lists:any(fun(Existing) -> same_key(K, Existing) end, maps:keys(Map)) of
                true -> throw(err(<<"repeated map key">>));
                false -> new_map(Rest, Map#{K => V})
            end
    end.

is_key({uint, _}) -> true;
is_key(K) -> is_integer(K) orelse is_binary(K) orelse is_boolean(K).

same_key({uint, N}, M) -> N =:= M;
same_key(N, {uint, M}) -> N =:= M;
same_key(A, B) -> A =:= B.

%% The type a message literal's name refers to in the container.
message_type(Name, #env{container = Container, provider = Provider}) ->
    Absolute = binary:first(Name) =:= $.,
    Candidates = candidates(string:trim(Name, leading, "."), Absolute, Container),
    case
        [
            C
         || C <- Candidates,
            cel_expr_wkt:is_wkt(C) orelse cel_expr_provider:find_type(Provider, C)
        ]
    of
        [Type | _] -> {ok, Type};
        [] -> error
    end.

new_message(Type, Fields, Provider) ->
    case cel_expr_wkt:is_wkt(Type) of
        true -> cel_expr_wkt:new(Type, Fields);
        false -> cel_expr_provider:new_message(Provider, Type, Fields)
    end.

%%% Blocks

%% `cel.@block([s0, s1, ...], e)': `e' with `@index0', `@index1', ... bound
%% to the slots' values, each slot seeing those before it. A slot that
%% fails fails only the expressions that use it.
block(Slots, Body, Scope, Env) ->
    {Plans, BodyScope} = lists:mapfoldl(
        fun({I, Slot}, S) ->
            Name = <<"@index", (integer_to_binary(I))/binary>>,
            {{Name, p(Slot, S, Env)}, S#{Name => true}}
        end,
        Scope,
        lists:enumerate(0, Slots)
    ),
    BodyPlan = p(Body, BodyScope, Env),
    {dyn, fun({Vars, Activation}) ->
        Bound = lists:foldl(
            fun({Name, Plan}, V) -> V#{Name => try_run(Plan, {V, Activation})} end, Vars, Plans
        ),
        run(BodyPlan, {Bound, Activation})
    end}.

%%% Comprehensions

comprehension(C, Scope, Env) ->
    #{iter_var := Iter, accu_var := Accu} = C,
    Iter2 = maps:get(iter_var2, C, undefined),
    Range = p(maps:get(iter_range, C), Scope, Env),
    Init = p(maps:get(accu_init, C), Scope, Env),
    LoopScope = maps:from_keys([Iter, Accu | [Iter2 || Iter2 =/= undefined]], true),
    Inner = maps:merge(Scope, LoopScope),
    Cond = p(maps:get(loop_condition, C), Inner, Env),
    Step = p(maps:get(loop_step, C), Inner, Env),
    Result = p(maps:get(result, C), maps:merge(Scope, #{Accu => true}), Env),
    {dyn, fun({Vars, Activation} = Act) ->
        Items = items(run(Range, Act), Iter2 =/= undefined),
        Bind =
            case Iter2 of
                undefined -> fun(Item, V) -> V#{Iter => Item} end;
                _ -> fun({K, Item}, V) -> V#{Iter => K, Iter2 => Item} end
            end,
        Final = loop(Items, run(Init, Act), Vars, Activation, Bind, Accu, Cond, Step),
        run(Result, {Vars#{Accu => Final}, Activation})
    end}.

loop([], AccuValue, _Vars, _Activation, _Bind, _Accu, _Cond, _Step) ->
    AccuValue;
loop([Item | Items], AccuValue, Vars, Activation, Bind, Accu, Cond, Step) ->
    Act = {(Bind(Item, Vars))#{Accu => AccuValue}, Activation},
    case run(Cond, Act) of
        false ->
            AccuValue;
        true ->
            loop(Items, try_run(Step, Act), Vars, Activation, Bind, Accu, Cond, Step);
        Other ->
            throw(err(<<"loop condition is a ", (cel_expr_value:type_name(Other))/binary>>))
    end.

%% What a comprehension iterates over: a list's elements, or a map's keys,
%% with their indices or values for two variables.
items(List, false) when is_list(List) -> List;
items(List, true) when is_list(List) -> lists:enumerate(0, List);
items(Map, false) when is_map(Map) -> maps:keys(Map);
items(Map, true) when is_map(Map) -> maps:to_list(Map);
items(Other, _) -> throw(err(<<"cannot iterate over ", (cel_expr_value:type_name(Other))/binary>>)).
