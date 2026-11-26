%% @doc CEL types, and the unification of the type checker, as cel-go has
%% them.
%%
%% | Type | Term |
%% | --- | --- |
%% | primitives | `int', `uint', `double', `bool', `string', `bytes' |
%% | `null_type' | `null_type' |
%% | `dyn', and `google.protobuf.Any' | `dyn', `any' |
%% | timestamps, durations | `timestamp', `duration' |
%% | lists, maps | `{list, Elem}', `{map, Key, Value}' |
%% | messages | `{message, FullName}' |
%% | wrappers, such as `google.protobuf.Int64Value' | `{wrapper, Primitive}' |
%% | types | `type', `{type, Type}' |
%% | type parameters | `{param, Name}' |
%% | abstract types | `{opaque, Name, Params}' |
%% | errors | `error' |
%%
%% A wrapper is its primitive, which `null' can also be assigned to.
-module(cel_expr_types).

-export([
    is_assignable/3,
    is_assignable_list/3,
    is_exact/2,
    is_dyn/1,
    is_dyn_or_error/1,
    most_general/2,
    substitute/3,
    format/1,
    kind/1
]).

-export_type([type/0, mapping/0]).

-type type() ::
    int
    | uint
    | double
    | bool
    | string
    | bytes
    | null_type
    | dyn
    | any
    | timestamp
    | duration
    | error
    | type
    | {list, type()}
    | {map, type(), type()}
    | {message, binary()}
    | {wrapper, int | uint | double | bool | string | bytes}
    | {type, type()}
    | {param, binary()}
    | {opaque, binary(), [type()]}.

%% Type parameters' substitutions.
-type mapping() :: #{{param, binary()} => type()}.

%% @doc A type's kind.
-spec kind(type()) -> atom().
kind({wrapper, P}) -> P;
kind({list, _}) -> list;
kind({map, _, _}) -> map;
kind({message, _}) -> struct;
kind({param, _}) -> param;
kind({opaque, _, _}) -> opaque;
kind({type, _}) -> type;
kind(T) when is_atom(T) -> T.

name({wrapper, P}) -> name(P);
name({list, _}) -> <<"list">>;
name({map, _, _}) -> <<"map">>;
name({message, N}) -> N;
name({param, N}) -> N;
name({opaque, N, _}) -> N;
name({type, _}) -> <<"type">>;
name(any) -> <<"google.protobuf.Any">>;
name(timestamp) -> <<"google.protobuf.Timestamp">>;
name(duration) -> <<"google.protobuf.Duration">>;
name(error) -> <<"*error*">>;
name(T) -> atom_to_binary(T).

params({list, T}) -> [T];
params({map, K, V}) -> [K, V];
params({opaque, _, Ps}) -> Ps;
params({type, T}) -> [T];
params(_) -> [].

%% @doc Whether a type is `dyn' or `any', which anything is assignable to.
-spec is_dyn(type()) -> boolean().
is_dyn(T) -> T =:= dyn orelse T =:= any.

-spec is_dyn_or_error(type()) -> boolean().
is_dyn_or_error(T) -> T =:= error orelse is_dyn(T).

%% @doc Whether two types are the same, a wrapper as its primitive.
-spec is_exact(type(), type()) -> boolean().
is_exact(A, A) ->
    true;
is_exact(A, B) ->
    kind(A) =:= kind(B) andalso name(A) =:= name(B) andalso length(params(A)) =:= length(params(B)) andalso
        lists:all(fun({X, Y}) -> is_exact(X, Y) end, lists:zip(params(A), params(B))).

%% Whether `From' is assignable to `T' by `T''s own rule (cel-go's
%% `Type.IsAssignableType').
is_assignable_type({wrapper, P}, From) ->
    From =:= null_type orelse is_assignable_type(P, From);
is_assignable_type(T, From) ->
    T =:= From orelse is_dyn(T) orelse kind(T) =:= param orelse
        (kind(T) =:= kind(From) andalso name(T) =:= name(From) andalso
            length(params(T)) =:= length(params(From)) andalso
            lists:all(
                fun({X, Y}) -> is_assignable_type(X, Y) end, lists:zip(params(T), params(From))
            )).

%% @doc Whether a value of type `T2' can be used where `T1' is expected,
%% binding type parameters in `M' as needed: the bindings, or `false'.
-spec is_assignable(mapping(), type(), type()) -> {true, mapping()} | false.
is_assignable(M, T1, T2) ->
    assignable(M, T1, T2).

%% @doc `is_assignable/3' for lists of types, pairwise.
-spec is_assignable_list(mapping(), [type()], [type()]) -> {true, mapping()} | false.
is_assignable_list(M, L1, L2) when length(L1) =:= length(L2) ->
    lists:foldl(
        fun
            (_, false) -> false;
            ({A, B}, {true, M1}) -> assignable(M1, A, B)
        end,
        {true, M},
        lists:zip(L1, L2)
    );
is_assignable_list(_M, _L1, _L2) ->
    false.

assignable(M, T1, T2) ->
    K1 = kind(T1),
    K2 = kind(T2),
    Param2 =
        case K2 of
            param -> valid_substitution(M, T1, T2);
            _ -> skip
        end,
    case Param2 of
        {true, _, M1} ->
            {true, M1};
        {false, true, _} ->
            false;
        _ when K1 =:= param ->
            case valid_substitution(M, T2, T1) of
                {true, _, M1} -> {true, M1};
                _ -> false
            end;
        _ ->
            case is_dyn_or_error(T1) orelse is_dyn_or_error(T2) of
                true -> {true, M};
                false -> assignable_kinds(M, K1, K2, T1, T2)
            end
    end.

assignable_kinds(M, null_type, _K2, _T1, T2) ->
    bool(assignable_null(T2), M);
assignable_kinds(M, _K1, null_type, T1, _T2) ->
    bool(assignable_null(T1), M);
%% A type of type takes another, bare or of any type, binding type
%% parameters where they unify (cel-go 0.33).
assignable_kinds(_M, type, K2, _T1, _T2) when K2 =/= type ->
    false;
assignable_kinds(M, type, type, T1, T2) ->
    case {params(T1), params(T2)} of
        {_, []} ->
            {true, M};
        {[], _} ->
            false;
        {[From], [To]} ->
            case has_param(From) orelse has_param(To) of
                true ->
                    %% Types whose parameters do not unify still decay to
                    %% type(dyn) together.
                    case assignable(M, From, To) of
                        {true, M1} -> {true, M1};
                        false -> {true, M}
                    end;
                false ->
                    {true, M}
            end
    end;
assignable_kinds(M, K1, K2, T1, T2) when K1 =:= opaque; K1 =:= list; K1 =:= map ->
    case K1 =:= K2 andalso name(T1) =:= name(T2) of
        true -> is_assignable_list(M, params(T1), params(T2));
        false -> false
    end;
assignable_kinds(M, _K1, _K2, T1, T2) ->
    bool(is_assignable_type(T2, T1), M).

bool(true, M) -> {true, M};
bool(false, _M) -> false.

assignable_null(T) ->
    lists:member(kind(T), [opaque, struct, any, duration, timestamp]) orelse
        is_assignable_type(T, null_type).

%% Whether `T1' can be substituted for the type parameter `T2': whether it
%% is valid, whether `T2' already had a substitution, and the bindings.
valid_substitution(M, T1, T2) ->
    case kind(T1) =:= kind(T2) andalso is_exact(T1, T2) of
        true ->
            {true, true, M};
        false ->
            case maps:find(T2, M) of
                {ok, Sub} ->
                    case kind(T1) =:= kind(Sub) andalso is_exact(T1, Sub) of
                        true ->
                            {true, true, M};
                        false ->
                            case assignable(M, T1, Sub) of
                                {true, M1} ->
                                    New = most_general(T1, Sub),
                                    case not_referenced_in(M1, T2, New) of
                                        true -> {true, true, M1#{T2 => New}};
                                        false -> {true, true, M1}
                                    end;
                                false ->
                                    {false, true, M}
                            end
                    end;
                error ->
                    case not_referenced_in(M, T2, T1) of
                        true -> {true, false, M#{T2 => T1}};
                        false -> {false, false, M}
                    end
            end
    end.

has_param({param, _}) -> true;
has_param(T) -> lists:any(fun has_param/1, params(T)).

not_referenced_in(M, T, Within) ->
    case is_exact(T, Within) of
        true ->
            false;
        false ->
            case kind(Within) of
                param ->
                    case maps:find(Within, M) of
                        {ok, Sub} -> not_referenced_in(M, T, Sub);
                        error -> true
                    end;
                K when K =:= opaque; K =:= list; K =:= map; K =:= type ->
                    lists:all(fun(P) -> not_referenced_in(M, T, P) end, params(Within));
                _ ->
                    true
            end
    end.

%% @doc The more general of two types, the first when neither is. Types
%% of different types decay to `type(dyn)', in lists and maps too, as
%% cel-spec's type deduction tests have them.
-spec most_general(type(), type()) -> type().
most_general({type, P1} = T1, {type, P2}) ->
    case is_exact(P1, P2) of
        true -> T1;
        false -> {type, dyn}
    end;
most_general({list, E1}, {list, E2}) when element(1, E1) =:= type, element(1, E2) =:= type ->
    {list, most_general(E1, E2)};
most_general({list, {list, _} = E1}, {list, {list, _} = E2}) ->
    {list, most_general(E1, E2)};
most_general(T1, T2) ->
    case less_specific(T1, T2) of
        true -> T1;
        false -> T2
    end.

less_specific(T1, T2) ->
    case {is_dyn(T1) orelse kind(T1) =:= param, is_dyn(T2) orelse kind(T2) =:= param} of
        {true, _} ->
            true;
        {_, true} ->
            false;
        _ ->
            case {kind(T1), kind(T2)} of
                {K, K} when K =:= opaque ->
                    name(T1) =:= name(T2) andalso length(params(T1)) =:= length(params(T2)) andalso
                        lists:all(
                            fun({A, B}) -> less_specific(A, B) end,
                            lists:zip(params(T1), params(T2))
                        );
                {K, K} when K =:= list; K =:= map ->
                    lists:all(
                        fun({A, B}) -> less_specific(A, B) end, lists:zip(params(T1), params(T2))
                    );
                {type, type} ->
                    case {params(T1), params(T2)} of
                        {[P1], [P2]} -> less_specific(P1, P2);
                        {P1, _} -> P1 =:= []
                    end;
                {K, K} ->
                    is_exact(T1, T2);
                _ ->
                    false
            end
    end.

%% @doc A type with its type parameters substituted, and those without a
%% substitution as `dyn' if `ParamToDyn'.
-spec substitute(mapping(), type(), boolean()) -> type().
substitute(M, T, ParamToDyn) ->
    case maps:find(T, M) of
        {ok, Sub} ->
            substitute(M, Sub, ParamToDyn);
        error ->
            case T of
                {param, _} when ParamToDyn -> dyn;
                {list, E} -> {list, substitute(M, E, ParamToDyn)};
                {map, K, V} -> {map, substitute(M, K, ParamToDyn), substitute(M, V, ParamToDyn)};
                {opaque, N, Ps} -> {opaque, N, [substitute(M, P, ParamToDyn) || P <- Ps]};
                {type, P} -> {type, substitute(M, P, ParamToDyn)};
                _ -> T
            end
    end.

%% @doc A type as cel-go's errors name it: `list(int)', `wrapper(string)'.
-spec format(type()) -> binary().
format(any) ->
    <<"any">>;
format(duration) ->
    <<"duration">>;
format(error) ->
    <<"!error!">>;
format(null_type) ->
    <<"null">>;
format(timestamp) ->
    <<"timestamp">>;
format({param, N}) ->
    N;
format({wrapper, P}) ->
    <<"wrapper(", (name(P))/binary, ")">>;
format(T) ->
    case params(T) of
        [] -> name(T);
        Ps -> iolist_to_binary([name(T), $(, lists:join(<<", ">>, [format(P) || P <- Ps]), $)])
    end.
