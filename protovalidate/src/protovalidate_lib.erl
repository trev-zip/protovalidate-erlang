%% @doc The CEL functions protovalidate adds to rules' expressions: `unique',
%% `getField', `isNan', `isInf', `isHostname', `isEmail', `isIp',
%% `isIpPrefix', `isUri', `isUriRef', `isHostAndPort', and `contains',
%% `startsWith' and `endsWith' on bytes too.
-module(protovalidate_lib).

-export([functions/1, function_types/0]).

-define(IS_DOUBLE(D),
    (is_float(D) orelse D =:= nan orelse D =:= infinity orelse D =:= '-infinity')
).

%% @doc The functions, which read messages with `Provider'.
-spec functions(cel_expr_provider:provider()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions(Provider) ->
    #{
        {<<"unique">>, receiver} => fun unique/1,
        {<<"getField">>, global} => fun(Args) -> get_field(Provider, Args) end,
        {<<"isNan">>, receiver} => fun is_nan/1,
        {<<"isInf">>, receiver} => fun is_inf/1,
        {<<"isHostname">>, receiver} => fun is_hostname/1,
        {<<"isEmail">>, receiver} => fun is_email/1,
        {<<"isIp">>, receiver} => fun is_ip/1,
        {<<"isIpPrefix">>, receiver} => fun is_ip_prefix/1,
        {<<"isUri">>, receiver} => fun is_uri/1,
        {<<"isUriRef">>, receiver} => fun is_uri_ref/1,
        {<<"isHostAndPort">>, receiver} => fun is_host_and_port/1,
        {<<"contains">>, receiver} => fun contains/1,
        {<<"startsWith">>, receiver} => fun starts_with/1,
        {<<"endsWith">>, receiver} => fun ends_with/1
    }.

%% @doc The functions' overloads, for the type checker.
-spec function_types() ->
    #{{binary(), cel_expr_stdlib:style()} => [{[cel_expr_types:type()], cel_expr_types:type()}]}.
function_types() ->
    #{
        {<<"unique">>, receiver} => [
            {[{list, T}], bool}
         || T <- [bool, int, uint, double, string, bytes]
        ],
        {<<"getField">>, global} => [{[dyn, string], dyn}],
        {<<"isNan">>, receiver} => [{[double], bool}],
        {<<"isInf">>, receiver} => [{[double], bool}, {[double, int], bool}],
        {<<"isHostname">>, receiver} => [{[string], bool}],
        {<<"isEmail">>, receiver} => [{[string], bool}],
        {<<"isIp">>, receiver} => [{[string], bool}, {[string, int], bool}],
        {<<"isIpPrefix">>, receiver} => [
            {[string], bool},
            {[string, int], bool},
            {[string, bool], bool},
            {[string, int, bool], bool}
        ],
        {<<"isUri">>, receiver} => [{[string], bool}],
        {<<"isUriRef">>, receiver} => [{[string], bool}],
        {<<"isHostAndPort">>, receiver} => [{[string, bool], bool}],
        {<<"contains">>, receiver} => [{[bytes, bytes], bool}],
        {<<"startsWith">>, receiver} => [{[bytes, bytes], bool}],
        {<<"endsWith">>, receiver} => [{[bytes, bytes], bool}]
    }.

%% Whether a list's elements are all different. NaN differs even from
%% itself, as in protovalidate-go.
unique([List]) when is_list(List) ->
    Comparable = [E || E <- List, E =/= nan],
    length(lists:usort(Comparable)) =:= length(Comparable).

%% A message's field, or a map's value, by name.
get_field(Provider, [{message, Type, Raw}, Name]) when is_binary(Name) ->
    cel_expr_provider:field(Provider, Type, Raw, Name);
get_field(_Provider, [Map, Name]) when is_map(Map), is_binary(Name) ->
    case maps:find(Name, Map) of
        {ok, Value} -> Value;
        error -> cel_expr:error(<<"no such key: ", Name/binary>>)
    end.

is_nan([D]) when ?IS_DOUBLE(D) -> D =:= nan.

%% Whether a double is infinite, of either sign or (with a sign) of the
%% sign's.
is_inf([D]) when ?IS_DOUBLE(D) ->
    D =:= infinity orelse D =:= '-infinity';
is_inf([D, Sign]) when ?IS_DOUBLE(D), is_integer(Sign) ->
    if
        Sign > 0 -> D =:= infinity;
        Sign < 0 -> D =:= '-infinity';
        true -> D =:= infinity orelse D =:= '-infinity'
    end.

is_hostname([S]) when is_binary(S) -> protovalidate_net:is_hostname(S).

is_email([S]) when is_binary(S) -> protovalidate_net:is_email(S).

is_ip([S]) when is_binary(S) -> protovalidate_net:is_ip(S, 0);
is_ip([S, Version]) when is_binary(S), is_integer(Version) -> protovalidate_net:is_ip(S, Version).

is_ip_prefix([S]) when is_binary(S) ->
    protovalidate_net:is_ip_prefix(S, 0, false);
is_ip_prefix([S, Version]) when is_binary(S), is_integer(Version) ->
    protovalidate_net:is_ip_prefix(S, Version, false);
is_ip_prefix([S, Strict]) when is_binary(S), is_boolean(Strict) ->
    protovalidate_net:is_ip_prefix(S, 0, Strict);
is_ip_prefix([S, Version, Strict]) when is_binary(S), is_integer(Version), is_boolean(Strict) ->
    protovalidate_net:is_ip_prefix(S, Version, Strict).

is_uri([S]) when is_binary(S) -> protovalidate_uri:is_uri(S).

is_uri_ref([S]) when is_binary(S) -> protovalidate_uri:is_uri_ref(S).

is_host_and_port([S, PortRequired]) when is_binary(S), is_boolean(PortRequired) ->
    protovalidate_net:is_host_and_port(S, PortRequired).

contains([S, Sub]) when is_binary(S), is_binary(Sub) -> includes(S, Sub);
contains([{bytes, S}, {bytes, Sub}]) -> includes(S, Sub).

includes(_S, <<>>) -> true;
includes(S, Sub) -> binary:match(S, Sub) =/= nomatch.

starts_with([S, P]) when is_binary(S), is_binary(P) -> prefix(S, P);
starts_with([{bytes, S}, {bytes, P}]) -> prefix(S, P).

prefix(S, P) -> binary:longest_common_prefix([S, P]) =:= byte_size(P).

ends_with([S, P]) when is_binary(S), is_binary(P) -> suffix(S, P);
ends_with([{bytes, S}, {bytes, P}]) -> suffix(S, P).

suffix(S, P) -> binary:longest_common_suffix([S, P]) =:= byte_size(P).
