%% @doc The CEL type checker: the type of each node of a parsed expression,
%% given the types of its variables and functions, as cel-go's checker
%% computes them.
%%
%% Identifiers resolve to variables, comprehension variables, types and
%% enum values; selects to fields, whose types a message's provider knows;
%% calls to the overloads their arguments' types are assignable to, binding
%% type parameters by unification. An expression that refers to anything
%% undeclared, or calls a function with arguments no overload takes, fails
%% to check.
-module(cel_expr_checker).

-export([check/2]).

-export_type([env/0, checked/0]).

%% `variables' declares variables' types, `functions' functions'
%% overloads (beyond the standard library's and the extensions'), and
%% `container' and `provider' are the evaluator's.
-type env() :: #{
    variables := #{binary() => cel_expr_types:type()},
    functions => [cel_expr_decls:overload()],
    extensions => [cel_expr_eval:extension()],
    container => binary(),
    provider => cel_expr_provider:provider()
}.

%% Each node's type, by ID, and the expression's.
-type checked() :: #{
    types := #{cel_expr_ast:id() => cel_expr_types:type()},
    output := cel_expr_types:type()
}.

-record(c, {
    variables :: #{binary() => cel_expr_types:type()},
    functions :: #{binary() => [cel_expr_decls:overload()]},
    container :: binary(),
    provider :: cel_expr_provider:provider(),
    scopes = [] :: [#{binary() => cel_expr_types:type()}],
    types = #{} :: #{cel_expr_ast:id() => cel_expr_types:type()},
    mapping = #{} :: cel_expr_types:mapping(),
    counter = 0 :: non_neg_integer(),
    errors = [] :: [{cel_expr_ast:id(), binary()}],
    %% Whether `cel.@block' binds its slots (the bindings extension).
    block = false :: boolean(),
    %% Whether `net.IP' and `net.CIDR' name types (the network extension).
    network = false :: boolean()
}).

%% @doc Checks a parsed expression.
-spec check(cel_expr_ast:ast(), env()) -> {ok, checked()} | {error, [cel_expr:parse_error()]}.
check(#{expr := Expr, source_info := SourceInfo}, Env) ->
    Extensions = maps:get(extensions, Env, []),
    Functions = lists:foldl(
        fun({Name, _, _, _} = O, Acc) ->
            maps:update_with(Name, fun(Os) -> Os ++ [O] end, [O], Acc)
        end,
        declared(lists:usort(Extensions)),
        maps:get(functions, Env, [])
    ),
    C0 = #c{
        variables = maps:get(variables, Env),
        functions = Functions,
        container = maps:get(container, Env, <<>>),
        provider = maps:get(provider, Env, undefined),
        block = lists:member(bindings, Extensions),
        network = lists:member(network, Extensions)
    },
    C = visit(Expr, C0),
    case C#c.errors of
        [] ->
            Types = maps:map(
                fun(_, T) -> cel_expr_types:substitute(C#c.mapping, T, true) end, C#c.types
            ),
            {ok, #{types => Types, output => maps:get(cel_expr_ast:id(Expr), Types)}};
        Errors ->
            {error, errors(lists:reverse(Errors), SourceInfo)}
    end.

%% The overloads of the standard functions and of the extensions', by
%% name, in declaration order: indexed once per set of extensions (and
%% version of the declarations) and kept.
declared(Extensions) ->
    Key = {?MODULE, Extensions, cel_expr_decls:module_info(md5)},
    case persistent_term:get(Key, undefined) of
        undefined ->
            Overloads =
                cel_expr_decls:standard() ++
                    lists:append([cel_expr_decls:extension(X) || X <- Extensions]),
            Reversed = lists:foldl(
                fun({Name, _, _, _} = O, Acc) ->
                    maps:update_with(Name, fun(Os) -> [O | Os] end, [O], Acc)
                end,
                #{},
                Overloads
            ),
            Functions = maps:map(fun(_, Os) -> lists:reverse(Os) end, Reversed),
            persistent_term:put(Key, Functions),
            Functions;
        Functions ->
            Functions
    end.

errors(Errors, #{positions := Positions, line_offsets := LineOffsets}) ->
    [
        #{message => Message, location => location(maps:get(Id, Positions, none), LineOffsets)}
     || {Id, Message} <- Errors
    ].

location(none, _LineOffsets) ->
    none;
location(Off, LineOffsets) ->
    {Line, Start} = lists:last([{N, O} || {N, O} <- lists:enumerate(1, LineOffsets), O =< Off]),
    {Line, Off - Start}.

%%% Nodes

visit({const, Id, Value}, C) ->
    set(Id, constant_type(Value), C);
visit({ident, Id, Name}, C) ->
    case resolve_simple(Name, C) of
        {ok, Type} -> set(Id, Type, C);
        error -> set(Id, error, undeclared(Id, Name, C))
    end;
visit({select, Id, Operand, Field, TestOnly} = Expr, C0) ->
    Resolved =
        case qualifiers(Expr) of
            {ok, Parts} -> resolve_qualified(Parts, C0);
            error -> error
        end,
    case Resolved of
        {ok, Type} ->
            set(Id, Type, C0);
        error ->
            {Type, C1} = select_field(Id, Operand, Field, false, C0),
            Result =
                case TestOnly of
                    true -> bool;
                    false -> cel_expr_types:substitute(C1#c.mapping, Type, false)
                end,
            set(Id, Result, C1)
    end;
visit({call, Id, undefined, <<"_?._">>, [Operand, {const, _, {string, Field}}]}, C0) ->
    {Type, C1} = select_field(Id, Operand, Field, true, C0),
    set(Id, cel_expr_types:substitute(C1#c.mapping, Type, false), C1);
visit(
    {call, Id, undefined, <<"cel.@block">>, [{list, ListId, Slots, []}, Body]},
    #c{block = true} = C0
) ->
    block(Id, ListId, Slots, Body, C0);
visit({call, Id, _, <<"_?._">>, _}, C) ->
    set(Id, error, error_at(Id, <<"unsupported optional field selection">>, C));
visit({call, Id, Target, Name, Args}, C0) ->
    C1 = lists:foldl(fun visit/2, C0, Args),
    call(Id, Target, Name, Args, C1);
visit({list, Id, Elements, Optional}, C0) ->
    {ElemType, C1} = lists:foldl(
        fun({I, E}, {Prev, C}) ->
            C2 = visit(E, C),
            {Type, C3} = optional_entry(lists:member(I, Optional), E, C2),
            join(Prev, Type, C3)
        end,
        {none, C0},
        lists:enumerate(0, Elements)
    ),
    case ElemType of
        none ->
            {Var, C2} = new_var(C1),
            set(Id, {list, Var}, C2);
        _ ->
            set(Id, {list, ElemType}, C1)
    end;
visit({map, Id, Entries}, C0) ->
    {KeyType, ValueType, C1} = lists:foldl(
        fun({_, K, V, Opt}, {PrevK, PrevV, C}) ->
            C2 = visit(K, C),
            {KT, C3} = join(PrevK, type_of(K, C2), C2),
            C4 = visit(V, C3),
            {ValueType, C5} = optional_entry(Opt, V, C4),
            {VT, C6} = join(PrevV, ValueType, C5),
            {KT, VT, C6}
        end,
        {none, none, C0},
        Entries
    ),
    case KeyType of
        none ->
            {K, C2} = new_var(C1),
            {V, C3} = new_var(C2),
            set(Id, {map, K, V}, C3);
        _ ->
            set(Id, {map, KeyType, ValueType}, C1)
    end;
visit({struct, Id, Name, Fields}, C0) ->
    case resolve_type(Name, C0) of
        error ->
            C1 = lists:foldl(fun({_, _, V, _}, C) -> visit(V, C) end, C0, Fields),
            set(Id, error, undeclared(Id, Name, C1));
        {ok, Type, FullName} ->
            C1 = set(Id, Type, C0),
            lists:foldl(fun(F, C) -> struct_field(FullName, F, C) end, C1, Fields)
    end;
visit({comprehension, Id, Comp}, C0) ->
    comprehension(Id, Comp, C0).

constant_type(null) -> null_type;
constant_type(B) when is_boolean(B) -> bool;
constant_type({Kind, _}) -> Kind.

%%% Names

%% A select chain of identifiers, as its parts.
qualifiers(Expr) ->
    qualifiers(Expr, []).

qualifiers({select, _, Operand, Field, false}, Acc) ->
    qualifiers(Operand, [Field | Acc]);
qualifiers({ident, _, Name}, Acc) ->
    {ok, [Name | Acc]};
qualifiers(_, _Acc) ->
    error.

resolve_simple(Name, C) ->
    Absolute = binary:first(Name) =:= $.,
    case Absolute of
        false ->
            case local(Name, C) of
                {ok, _} = Local -> Local;
                error -> global_candidates(Name, C)
            end;
        true ->
            global_candidates(Name, C)
    end.

resolve_qualified([Name], C) ->
    resolve_simple(Name, C);
resolve_qualified([First | _] = Parts, C) ->
    case binary:first(First) =/= $. andalso local(First, C) =/= error of
        true -> error;
        false -> global_candidates(join(Parts), C)
    end.

local(Name, #c{scopes = Scopes}) ->
    case [maps:get(Name, S) || S <- Scopes, is_map_key(Name, S)] of
        [Type | _] -> {ok, Type};
        [] -> error
    end.

global_candidates(Name, C) ->
    first([fun() -> global(N, C) end || N <- candidates(Name, C#c.container)]).

first([]) ->
    error;
first([F | Rest]) ->
    case F() of
        error -> first(Rest);
        Found -> Found
    end.

%% A global identifier: a variable, a type, or an enum value.
global(Name, #c{variables = Variables, provider = Provider, network = Network}) ->
    case maps:find(Name, Variables) of
        {ok, _} = Found ->
            Found;
        error when Network, (Name =:= <<"net.IP">> orelse Name =:= <<"net.CIDR">>) ->
            {ok, {type, {opaque, Name, []}}};
        error ->
            case cel_expr_decls:type_ident(Name) of
                {ok, Type} ->
                    {ok, {type, Type}};
                error ->
                    case cel_expr_provider:find_type(Provider, Name) of
                        true ->
                            {ok, {type, {message, Name}}};
                        false ->
                            case cel_expr_provider:find_enum_value(Provider, Name) of
                                {ok, _} -> {ok, int};
                                error -> error
                            end
                    end
            end
    end.

%% The type a message literal's name refers to, and its full name.
resolve_type(Name, C) ->
    Absolute = binary:first(Name) =:= $.,
    Bare = string:trim(Name, leading, "."),
    Candidates =
        case Absolute of
            true -> [Bare];
            false -> candidates(Bare, C#c.container)
        end,
    first([
        fun() ->
            case cel_expr_decls:wkt_type(N) of
                {ok, Type} ->
                    {ok, Type, N};
                error ->
                    case cel_expr_provider:find_type(C#c.provider, N) of
                        true -> {ok, {message, N}, N};
                        false -> error
                    end
            end
        end
     || N <- Candidates
    ]).

candidates(Name, Container) ->
    case binary:first(Name) of
        $. ->
            [binary:part(Name, 1, byte_size(Name) - 1)];
        _ when Container =:= <<>> ->
            [Name];
        _ ->
            Scopes = binary:split(Container, <<".">>, [global]),
            [join(lists:sublist(Scopes, N) ++ [Name]) || N <- lists:seq(length(Scopes), 1, -1)] ++
                [Name]
    end.

join(Parts) -> iolist_to_binary(lists:join(<<".">>, Parts)).

%%% Fields

%% A field's type, as an optional when the selection is optional or the
%% operand is one: selections on optionals are optional too.
select_field(Id, Operand, Field, Optional, C0) ->
    C1 = visit(Operand, C0),
    {OperandType, IsOptional} = unwrap_optional(
        cel_expr_types:substitute(C1#c.mapping, type_of(Operand, C1), false)
    ),
    {Type, C2} = field_of(Id, OperandType, Field, C1),
    case Optional orelse IsOptional of
        true -> {optional(Type), C2};
        false -> {Type, C2}
    end.

field_of(Id, OperandType, Field, C1) ->
    case OperandType of
        {map, _, V} ->
            {V, C1};
        {message, Type} ->
            field_type(Id, Type, Field, C1);
        {param, _} ->
            {dyn, assignable(dyn, OperandType, C1)};
        _ ->
            case cel_expr_types:is_dyn_or_error(OperandType) of
                true ->
                    {dyn, C1};
                false ->
                    Message = [
                        <<"type '">>,
                        cel_expr_types:format(OperandType),
                        <<"' does not support field selection">>
                    ],
                    {dyn, error_at(Id, Message, C1)}
            end
    end.

field_type(Id, Type, Field, C) ->
    case wkt_field_type(Type, Field) of
        {ok, T} ->
            {T, C};
        not_wkt ->
            case cel_expr_provider:field_type(C#c.provider, Type, Field) of
                {ok, T} -> {T, C};
                error -> {error, error_at(Id, [<<"undefined field '">>, Field, <<"'">>], C)}
            end
    end.

%% The fields of the well-known types, which a provider may not describe.
wkt_field_type(<<"google.protobuf.", Name/binary>> = Type, Field) ->
    case {Name, Field} of
        {_, <<"value">>} when Name =/= <<"Value">>, Name =/= <<"Any">> ->
            case cel_expr_decls:wkt_type(Type) of
                {ok, {wrapper, P}} -> {ok, P};
                _ -> not_wkt
            end;
        {T, <<"seconds">>} when T =:= <<"Timestamp">>; T =:= <<"Duration">> -> {ok, int};
        {T, <<"nanos">>} when T =:= <<"Timestamp">>; T =:= <<"Duration">> -> {ok, int};
        {<<"Any">>, <<"type_url">>} ->
            {ok, string};
        {<<"Any">>, <<"value">>} ->
            {ok, bytes};
        {<<"Value">>, <<"null_value">>} ->
            {ok, int};
        {<<"Value">>, <<"number_value">>} ->
            {ok, double};
        {<<"Value">>, <<"string_value">>} ->
            {ok, string};
        {<<"Value">>, <<"bool_value">>} ->
            {ok, bool};
        {<<"Value">>, <<"struct_value">>} ->
            {ok, {map, string, dyn}};
        {<<"Value">>, <<"list_value">>} ->
            {ok, {list, dyn}};
        {<<"Struct">>, <<"fields">>} ->
            {ok, {map, string, dyn}};
        {<<"ListValue">>, <<"values">>} ->
            {ok, {list, dyn}};
        _ ->
            not_wkt
    end;
wkt_field_type(_Type, _Field) ->
    not_wkt.

struct_field(TypeName, {FieldId, Field, Value, Optional}, C0) ->
    C1 = visit(Value, C0),
    {FieldType, C2a} = field_type(FieldId, TypeName, Field, C1),
    {ValueType, C2} = optional_entry(Optional, Value, C2a),
    case cel_expr_types:is_assignable(C2#c.mapping, FieldType, ValueType) of
        {true, M} ->
            C2#c{mapping = M};
        false ->
            Message = [
                <<"expected type of field '">>,
                Field,
                <<"' is '">>,
                cel_expr_types:format(FieldType),
                <<"' but provided type is '">>,
                cel_expr_types:format(ValueType),
                <<"'">>
            ],
            error_at(FieldId, Message, C2)
    end.

%%% Optionals

optional(T) -> {opaque, <<"optional_type">>, [T]}.

unwrap_optional({opaque, <<"optional_type">>, [T]}) -> {T, true};
unwrap_optional(T) -> {T, false}.

%% The type of a literal's entry: an optional entry's value must be an
%% optional, whose value's type it is.
optional_entry(false, Expr, C) ->
    {type_of(Expr, C), C};
optional_entry(true, Expr, C) ->
    case unwrap_optional(type_of(Expr, C)) of
        {T, true} ->
            {T, C};
        {T, false} ->
            case cel_expr_types:is_dyn(T) of
                true -> {T, C};
                false -> {T, mismatch(cel_expr_ast:id(Expr), optional(T), T, C)}
            end
    end.

%%% Calls

call(Id, undefined, Name, Args, C) ->
    case lookup_function(Name, C) of
        {ok, Overloads} -> resolve(Id, Name, Overloads, undefined, Args, C);
        error -> set(Id, error, undeclared(Id, Name, C))
    end;
call(Id, Target, Name, Args, C0) ->
    Namespaced =
        case qualifiers(Target) of
            {ok, Parts} -> lookup_function(join(Parts ++ [Name]), C0);
            error -> error
        end,
    case Namespaced of
        {ok, Overloads} ->
            resolve(Id, Name, Overloads, undefined, Args, C0);
        error ->
            C1 = visit(Target, C0),
            case lookup_function(Name, C1) of
                {ok, Overloads} -> resolve(Id, Name, Overloads, Target, Args, C1);
                error -> set(Id, error, undeclared(Id, Name, C1))
            end
    end.

lookup_function(Name, #c{functions = Functions, container = Container}) ->
    first([
        fun() ->
            case maps:find(N, Functions) of
                {ok, _} = Found -> Found;
                error -> error
            end
        end
     || N <- candidates(Name, Container)
    ]).

%% The overload a call resolves to: `&&' and `||' take bools; any other
%% call takes the overloads its arguments are assignable to, whose results,
%% if they differ, make it `dyn'.
resolve(Id, Name, _Overloads, undefined, Args, C0) when Name =:= <<"_&&_">>; Name =:= <<"_||_">> ->
    C1 = lists:foldl(
        fun(Arg, C) ->
            ArgType = type_of(Arg, C),
            case cel_expr_types:is_assignable(C#c.mapping, ArgType, bool) of
                {true, M} -> C#c{mapping = M};
                false -> mismatch(cel_expr_ast:id(Arg), bool, ArgType, C)
            end
        end,
        C0,
        Args
    ),
    set(Id, bool, C1);
resolve(Id, Name, Overloads, Target, Args, C0) ->
    Style =
        case Target of
            undefined -> global;
            _ -> receiver
        end,
    ArgTypes = [type_of(A, C0) || A <- [Target || Target =/= undefined] ++ Args],
    {Result, C1} = lists:foldl(
        fun({_, S, Params, ResultType}, {Acc, C}) ->
            case S =:= Style andalso length(Params) =:= length(ArgTypes) of
                false ->
                    {Acc, C};
                true ->
                    {[ResultT | ParamTs], C2} = instantiate([ResultType | Params], C),
                    case cel_expr_types:is_assignable_list(C2#c.mapping, ArgTypes, ParamTs) of
                        {true, M} ->
                            C3 = C2#c{mapping = M},
                            FnResult = cel_expr_types:substitute(M, ResultT, false),
                            {combine(Acc, FnResult), C3};
                        false ->
                            {Acc, C2}
                    end
            end
        end,
        {none, C0},
        Overloads
    ),
    case Result of
        none ->
            Shown = [
                cel_expr_types:format(cel_expr_types:substitute(C1#c.mapping, T, true))
             || T <- ArgTypes
            ],
            Signature =
                case Style of
                    receiver -> [hd(Shown), <<".(">>, lists:join(<<", ">>, tl(Shown)), <<")">>];
                    global -> [<<"(">>, lists:join(<<", ">>, Shown), <<")">>]
                end,
            Message = [
                <<"found no matching overload for '">>,
                Name,
                <<"' applied to '">>,
                Signature,
                <<"'">>
            ],
            set(Id, error, error_at(Id, Message, C1));
        _ ->
            set(Id, Result, C1)
    end.

combine(none, T) ->
    T;
combine(Acc, T) ->
    case cel_expr_types:is_dyn(Acc) orelse cel_expr_types:is_exact(T, Acc) of
        true -> Acc;
        false -> dyn
    end.

%% An overload's types with its type parameters as fresh variables.
instantiate(Types, C0) ->
    case lists:usort(lists:append([params_in(T) || T <- Types])) of
        [] -> {Types, C0};
        Params -> instantiate(Types, Params, C0)
    end.

instantiate(Types, Params, C0) ->
    {Subs, C1} = lists:mapfoldl(
        fun(P, C) ->
            {Var, C2} = new_var(C),
            {{P, Var}, C2}
        end,
        C0,
        Params
    ),
    M = maps:from_list(Subs),
    {[cel_expr_types:substitute(M, T, false) || T <- Types], C1}.

params_in({param, _} = P) -> [P];
params_in({list, T}) -> params_in(T);
params_in({map, K, V}) -> params_in(K) ++ params_in(V);
params_in({type, T}) -> params_in(T);
params_in({opaque, _, Ps}) -> lists:append([params_in(P) || P <- Ps]);
params_in(_) -> [].

%%% Comprehensions

comprehension(Id, Comp, C0) ->
    #{iter_var := Iter, accu_var := Accu, iter_range := Range, accu_init := Init} = Comp,
    C1 = visit(Init, visit(Range, C0)),
    RangeType = cel_expr_types:substitute(C1#c.mapping, type_of(Range, C1), false),
    AccuType = type_of(Init, C1),
    Two = maps:is_key(iter_var2, Comp),
    {VarType, Var2Type, C2} =
        case RangeType of
            {list, E} when Two ->
                {int, E, C1};
            {list, E} ->
                {E, none, C1};
            {map, K, V} ->
                {K, V, C1};
            _ ->
                case cel_expr_types:kind(RangeType) of
                    K when K =:= dyn; K =:= error; K =:= param ->
                        {dyn, dyn, assignable(dyn, RangeType, C1)};
                    _ ->
                        Message = [
                            <<"expression of type '">>,
                            cel_expr_types:format(RangeType),
                            <<"' cannot be range of a comprehension (must be list, map, or dynamic)">>
                        ],
                        {error, error, error_at(cel_expr_ast:id(Range), Message, C1)}
                end
        end,
    Outer = C2#c.scopes,
    IterScope =
        case Two of
            true -> #{Iter => VarType, maps:get(iter_var2, Comp) => Var2Type};
            false -> #{Iter => VarType}
        end,
    C3 = C2#c{scopes = [IterScope, #{Accu => AccuType} | Outer]},
    Cond = maps:get(loop_condition, Comp),
    C4 = assert(Cond, bool, visit(Cond, C3)),
    Step = maps:get(loop_step, Comp),
    C5 = assert(Step, AccuType, visit(Step, C4)),
    Result = maps:get(result, Comp),
    C6 = visit(Result, C5#c{scopes = [#{Accu => AccuType} | Outer]}),
    set(Id, cel_expr_types:substitute(C6#c.mapping, type_of(Result, C6), false), C6#c{
        scopes = Outer
    }).

%%% Blocks

%% `cel.@block([s0, s1, ...], e)': the type of `e' with `@index0',
%% `@index1', ... of the slots' types, each slot seeing those before it.
block(Id, ListId, Slots, Body, C0) ->
    Outer = C0#c.scopes,
    C1 = lists:foldl(
        fun({I, Slot}, C) ->
            C2 = visit(Slot, C),
            Name = <<"@index", (integer_to_binary(I))/binary>>,
            C2#c{scopes = [#{Name => type_of(Slot, C2)} | C2#c.scopes]}
        end,
        C0,
        lists:enumerate(0, Slots)
    ),
    C2 = set(ListId, {list, dyn}, visit(Body, C1)),
    Type = cel_expr_types:substitute(C2#c.mapping, type_of(Body, C2), false),
    set(Id, Type, C2#c{scopes = Outer}).

%%% State

set(Id, Type, #c{types = Types} = C) ->
    C#c{types = Types#{Id => Type}}.

type_of(Expr, #c{types = Types}) ->
    maps:get(cel_expr_ast:id(Expr), Types).

new_var(#c{counter = N} = C) ->
    {{param, <<"_var", (integer_to_binary(N))/binary>>}, C#c{counter = N + 1}}.

assignable(T1, T2, C) ->
    case cel_expr_types:is_assignable(C#c.mapping, T1, T2) of
        {true, M} -> C#c{mapping = M};
        false -> C
    end.

assert(Expr, Type, C) ->
    Actual = type_of(Expr, C),
    case cel_expr_types:is_assignable(C#c.mapping, Type, Actual) of
        {true, M} -> C#c{mapping = M};
        false -> mismatch(cel_expr_ast:id(Expr), Type, Actual, C)
    end.

%% The element type of a list or map literal so far: the more general of
%% two assignable types, and `dyn' for others.
join(none, Current, C) ->
    {Current, C};
join({type, _} = Previous, {type, _} = Current, C) ->
    {cel_expr_types:most_general(Previous, Current), C};
join(Previous, Current, C) ->
    case cel_expr_types:is_assignable(C#c.mapping, Previous, Current) of
        {true, M} -> {cel_expr_types:most_general(Previous, Current), C#c{mapping = M}};
        false -> {dyn, C}
    end.

mismatch(Id, Expected, Actual, C) ->
    Message = [
        <<"expected type '">>,
        cel_expr_types:format(Expected),
        <<"' but found '">>,
        cel_expr_types:format(Actual),
        <<"'">>
    ],
    error_at(Id, Message, C).

undeclared(Id, Name, C) ->
    error_at(
        Id,
        [<<"undeclared reference to '">>, Name, <<"' (in container '">>, C#c.container, <<"')">>],
        C
    ).

error_at(Id, Message, #c{errors = Errors} = C) ->
    C#c{errors = [{Id, iolist_to_binary(Message)} | Errors]}.
