%% @private The Gleam binding's calls into cel_expr: Gleam's values, which
%% are tuples tagged with their constructor's name in snake case (`Nil' is
%% `nil', an `Option' `none' or `{some, X}'), to and from cel_expr's terms.
-module(cel_expr_gleam_ffi).

-export([compile/2, eval/2, format_error/2, encode/1, type_name/1]).

-export_type([value/0, type/0]).

-type option(T) :: none | {some, T}.

%% `cel_expr/value.Value'.
-type value() ::
    null
    | {bool, boolean()}
    | {int, integer()}
    | {uint, non_neg_integer()}
    | {double, float()}
    | nan
    | infinity
    | negative_infinity
    | {string, binary()}
    | {bytes, binary()}
    | {list, [value()]}
    | {map, #{value() => value()}}
    | {timestamp, integer()}
    | {duration, integer()}
    | {type, binary()}
    | {message, binary(), term()}
    | {optional, option(value())}
    | {opaque, binary(), term()}.

%% `cel_expr/types.Type'.
-type type() ::
    int
    | uint
    | double
    | bool
    | string
    | bytes
    | null
    | dyn
    | any
    | timestamp
    | duration
    | {list, type()}
    | {map, type(), type()}
    | {message, binary()}
    | {wrapper, type()}
    | {type_of, type()}
    | {param, binary()}
    | {opaque, binary(), [type()]}.

-type style() :: global | receiver.

-type implementation() :: fun(([value()]) -> {ok, value()} | {error, binary()}).

%% `cel_expr/env.Env'.
-type env() ::
    {env, option(binary()), option(#{binary() => type()}), #{binary() => value()}, [atom()],
        option(cel_expr_provider:provider()),
        [
            {binary(), style(), [{overload, [type()], type()}], implementation()}
        ],
        cel_expr_stdlib:regex_backend()}.

%% `cel_expr/program.CompileError'.
-type compile_error() ::
    {compile_error, binary(), option({pos_integer(), non_neg_integer()})}.

%%% Programs

-spec compile(binary(), env()) -> {ok, cel_expr:program()} | {error, [compile_error()]}.
compile(Source, Env) ->
    case cel_expr:compile(Source, env(Env)) of
        {ok, Program} -> {ok, Program};
        {error, Errors} -> {error, [compile_error(E) || E <- Errors]}
    end.

env({env, Container, Variables, Constants, Extensions, Provider, Functions, Regex}) ->
    Optional = [
        {container, Container},
        {variables, map_option(Variables, fun(Vs) -> #{N => erlang_type(T) || N := T <- Vs} end)},
        {provider, Provider}
    ],
    Env = maps:from_list([{K, V} || {K, {some, V}} <- Optional]),
    Env#{
        constants => #{N => from_gleam(V) || N := V <- Constants},
        extensions => Extensions,
        regex => Regex,
        functions => maps:from_list([
            {{Name, Style}, implementation(Impl)}
         || {Name, Style, _, Impl} <- Functions
        ]),
        function_types => maps:from_list([
            {{Name, Style}, [
                {[erlang_type(A) || A <- Args], erlang_type(Result)}
             || {overload, Args, Result} <- Overloads
            ]}
         || {Name, Style, Overloads, _} <- Functions, Overloads =/= []
        ])
    }.

%% A Gleam function as a custom function, which fails the expression with
%% the message of an error it gives.
implementation(Impl) ->
    fun(Args) ->
        case Impl([to_gleam(A) || A <- Args]) of
            {ok, Value} -> from_gleam(Value);
            {error, Message} -> cel_expr:error(Message)
        end
    end.

compile_error(#{message := Message, location := Location}) ->
    {compile_error, Message,
        case Location of
            none -> none;
            {Line, Column} -> {some, {Line, Column}}
        end}.

-spec eval(cel_expr:program(), #{binary() => value()}) -> {ok, value()} | {error, binary()}.
eval(Program, Activation) ->
    case cel_expr:eval(Program, #{N => from_gleam(V) || N := V <- Activation}) of
        {ok, Value} -> {ok, to_gleam(Value)};
        {error, _} = Error -> Error
    end.

-spec format_error(binary(), compile_error()) -> binary().
format_error(Source, {compile_error, Message, Location}) ->
    cel_expr:format_error(Source, #{
        message => Message,
        location =>
            case Location of
                none -> none;
                {some, LineColumn} -> LineColumn
            end
    }).

-spec encode(value()) -> {ok, binary()} | {error, nil}.
encode({message, _, {pb, _, _}} = Message) -> {ok, cel_expr_pb:encode(Message)};
encode(_) -> {error, nil}.

-spec type_name(value()) -> binary().
type_name(Value) ->
    cel_expr_value:type_name(from_gleam(Value)).

%%% Values

%% A cel_expr value as a Gleam `Value'.
to_gleam(null) -> null;
to_gleam(B) when is_boolean(B) -> {bool, B};
to_gleam(I) when is_integer(I) -> {int, I};
to_gleam({uint, _} = U) -> U;
to_gleam(D) when is_float(D) -> {double, D};
to_gleam(nan) -> nan;
to_gleam(infinity) -> infinity;
to_gleam('-infinity') -> negative_infinity;
to_gleam(S) when is_binary(S) -> {string, S};
to_gleam({bytes, _} = B) -> B;
to_gleam(L) when is_list(L) -> {list, [to_gleam(E) || E <- L]};
to_gleam(M) when is_map(M) -> {map, #{to_gleam(K) => to_gleam(V) || K := V <- M}};
to_gleam({timestamp, _} = T) -> T;
to_gleam({duration, _} = D) -> D;
to_gleam({type, _} = T) -> T;
to_gleam({message, _, _} = M) -> M;
to_gleam({optional, V}) -> {optional, {some, to_gleam(V)}};
to_gleam(optional_none) -> {optional, none};
to_gleam(Other) -> {opaque, cel_expr_value:type_name(Other), Other}.

%% A Gleam `Value' as a cel_expr value.
from_gleam(null) -> null;
from_gleam({bool, B}) -> B;
from_gleam({int, I}) -> I;
from_gleam({uint, _} = U) -> U;
from_gleam({double, D}) -> D;
from_gleam(nan) -> nan;
from_gleam(infinity) -> infinity;
from_gleam(negative_infinity) -> '-infinity';
from_gleam({string, S}) -> S;
from_gleam({bytes, _} = B) -> B;
from_gleam({list, L}) -> [from_gleam(E) || E <- L];
from_gleam({map, M}) -> #{from_gleam(K) => from_gleam(V) || K := V <- M};
from_gleam({timestamp, _} = T) -> T;
from_gleam({duration, _} = D) -> D;
from_gleam({type, _} = T) -> T;
from_gleam({message, _, _} = M) -> M;
from_gleam({optional, {some, V}}) -> {optional, from_gleam(V)};
from_gleam({optional, none}) -> optional_none;
from_gleam({opaque, _, V}) -> V.

%%% Types

%% A Gleam `Type' as a cel_expr type.
erlang_type(null) -> null_type;
erlang_type(T) when is_atom(T) -> T;
erlang_type({list, T}) -> {list, erlang_type(T)};
erlang_type({map, K, V}) -> {map, erlang_type(K), erlang_type(V)};
erlang_type({message, _} = M) -> M;
erlang_type({wrapper, T}) -> {wrapper, erlang_type(T)};
erlang_type({type_of, T}) -> {type, erlang_type(T)};
erlang_type({param, _} = P) -> P;
erlang_type({opaque, N, Ps}) -> {opaque, N, [erlang_type(P) || P <- Ps]}.

map_option(none, _Fun) -> none;
map_option({some, X}, Fun) -> {some, Fun(X)}.
