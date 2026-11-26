-module(cel_expr_checker_tests).

-include_lib("eunit/include/eunit.hrl").

%% cel-spec's conformance tests check most of the checker, with their
%% declarations and deduced types; these cover the API.

output_test_() ->
    Vars = #{
        <<"x">> => int, <<"s">> => string, <<"l">> => {list, int}, <<"m">> => {map, string, dyn}
    },
    [
        ?_assertEqual({ok, int}, output(<<"x + 1">>, Vars)),
        ?_assertEqual({ok, {list, int}}, output(<<"l.map(i, i * 2)">>, Vars)),
        ?_assertEqual({ok, bool}, output(<<"l.exists(i, i == x)">>, Vars)),
        ?_assertEqual({ok, {list, dyn}}, output(<<"[1, 'a']">>, Vars)),
        ?_assertEqual({ok, dyn}, output(<<"m.a.b">>, Vars)),
        ?_assertEqual({ok, {type, int}}, output(<<"type(x)">>, Vars)),
        ?_assertEqual(
            {ok, {wrapper, int}}, output(<<"google.protobuf.Int32Value{value: 1}">>, Vars)
        )
    ].

errors_test_() ->
    Vars = #{<<"x">> => int, <<"s">> => string},
    [
        ?_assertEqual(
            {error, [<<"undeclared reference to 'y' (in container '')">>]}, output(<<"y">>, Vars)
        ),
        ?_assertEqual(
            {error, [<<"found no matching overload for '_+_' applied to '(int, string)'">>]},
            output(<<"x + s">>, Vars)
        ),
        ?_assertEqual(
            {error, [<<"found no matching overload for 'startsWith' applied to 'int.(string)'">>]},
            output(<<"x.startsWith('a')">>, Vars)
        ),
        ?_assertEqual(
            {error, [<<"type 'int' does not support field selection">>]},
            output(<<"x.field">>, Vars)
        ),
        ?_assertEqual(
            {error, [<<"expected type 'bool' but found 'int'">>]},
            output(<<"x && true">>, Vars)
        )
    ].

compile_test() ->
    %% Declaring variables makes compile check.
    Env = #{variables => #{<<"name">> => string}},
    {ok, Program} = cel_expr:compile(<<"size(name) > 0">>, Env),
    ?assertEqual({ok, true}, cel_expr:eval(Program, #{<<"name">> => <<"a">>})),
    {error, [#{message := Message, location := {1, 11}}]} = cel_expr:compile(
        <<"size(name) > 'a'">>, Env
    ),
    ?assertEqual(<<"found no matching overload for '_>_' applied to '(int, string)'">>, Message),
    %% Without declarations, it does not.
    ?assertMatch({ok, _}, cel_expr:compile(<<"size(name) > 'a'">>)).

custom_function_test() ->
    Env = #{
        variables => #{<<"x">> => int},
        functions => #{{<<"twice">>, receiver} => fun([N]) -> N * 2 end},
        function_types => #{{<<"twice">>, receiver} => [{[int], int}]}
    },
    {ok, Program} = cel_expr:compile(<<"x.twice() + 1">>, Env),
    ?assertEqual({ok, 7}, cel_expr:eval(Program, #{<<"x">> => 3})),
    ?assertMatch(
        {error, [#{message := <<"found no matching overload for 'twice' applied to 'string.()'">>}]},
        cel_expr:compile(<<"'a'.twice()">>, Env)
    ),
    ?assertMatch(
        {error, [#{message := <<"undeclared reference to 'thrice' (in container '')">>}]},
        cel_expr:compile(<<"x.thrice()">>, Env)
    ).

extensions_test() ->
    Env = #{variables => #{<<"s">> => string}},
    ?assertMatch({error, _}, cel_expr:compile(<<"s.trim()">>, Env)),
    ?assertMatch({ok, _}, cel_expr:compile(<<"s.trim()">>, Env#{extensions => [strings]})).

message_test_() ->
    %% Field types come from the provider's descriptors.
    Dir = filename:dirname(code:which(?MODULE)),
    {ok, Encoded} = file:read_file(filename:join([Dir, "proto", "fixtures.binpb"])),
    {ok, Provider} = cel_expr_pb:provider(Encoded),
    Vars = #{<<"m">> => {message, <<"fixture.proto3.Scalars">>}},
    Check = fun(Source) ->
        {ok, Ast} = cel_expr:parse(Source),
        case cel_expr:check(Ast, #{variables => Vars, provider => Provider}) of
            {ok, #{output := Type}} -> {ok, Type};
            {error, Errors} -> {error, [M || #{message := M} <- Errors]}
        end
    end,
    [
        ?_assertEqual({ok, int}, Check(<<"m.int32">>)),
        ?_assertEqual({ok, uint}, Check(<<"m.uint64">>)),
        ?_assertEqual({ok, {list, string}}, Check(<<"m.strings">>)),
        ?_assertEqual({ok, {map, string, int}}, Check(<<"m.counts">>)),
        ?_assertEqual({ok, {wrapper, int}}, Check(<<"m.wrapped">>)),
        ?_assertEqual({ok, int}, Check(<<"m.color">>)),
        ?_assertEqual({ok, bool}, Check(<<"has(m.text)">>)),
        ?_assertEqual({error, [<<"undefined field 'nope'">>]}, Check(<<"m.nope">>)),
        ?_assertEqual(
            {ok, {message, <<"fixture.proto3.Scalars">>}},
            Check(<<"fixture.proto3.Scalars{int32: 1}">>)
        ),
        ?_assertEqual(
            {error, [<<"expected type of field 'int32' is 'int' but provided type is 'string'">>]},
            Check(<<"fixture.proto3.Scalars{int32: 'a'}">>)
        )
    ].

%%% Helpers

output(Source, Vars) ->
    {ok, Ast} = cel_expr:parse(Source),
    case cel_expr:check(Ast, #{variables => Vars}) of
        {ok, #{output := Type}} -> {ok, Type};
        {error, Errors} -> {error, [M || #{message := M} <- Errors]}
    end.
