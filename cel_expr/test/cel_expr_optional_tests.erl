-module(cel_expr_optional_tests).

-include_lib("eunit/include/eunit.hrl").

%% cel-spec's optionals conformance tests cover the semantics; these cover
%% the API.

syntax_needs_extension_test() ->
    ?assertMatch(
        {error, [#{message := <<"unsupported syntax '.?'">>}]}, cel_expr:compile(<<"m.?a">>)
    ),
    ?assertMatch({ok, _}, cel_expr:compile(<<"m.?a">>, #{extensions => [optional]})).

values_test_() ->
    Eval = fun(Source, Activation) ->
        {ok, Program} = cel_expr:compile(Source, #{extensions => [optional]}),
        cel_expr:eval(Program, Activation)
    end,
    M = #{<<"m">> => #{<<"a">> => #{<<"b">> => 1}}},
    [
        ?_assertEqual({ok, {optional, 1}}, Eval(<<"m.?a.b">>, M)),
        ?_assertEqual({ok, optional_none}, Eval(<<"m.?x.b">>, M)),
        ?_assertEqual({ok, 1}, Eval(<<"m.?a.?b.value()">>, M)),
        ?_assertEqual({ok, 2}, Eval(<<"m.?x.orValue(2)">>, M)),
        %% orValue's argument is evaluated only when it is needed.
        ?_assertEqual({ok, 1}, Eval(<<"m.?a.b.orValue(1 / 0)">>, M)),
        ?_assertEqual({ok, [1, 3]}, Eval(<<"[1, ?optional.none(), ?optional.of(3)]">>, #{})),
        ?_assertEqual({ok, #{<<"k">> => 1}}, Eval(<<"{'k': 1, ?'j': optional.none()}">>, #{})),
        ?_assertEqual({ok, {optional, 4}}, Eval(<<"optional.of(2).optMap(x, x * 2)">>, #{})),
        ?_assertEqual({ok, optional_none}, Eval(<<"[1][?5]">>, #{})),
        ?_assertEqual(
            {error, <<"optional.none() dereference">>}, Eval(<<"optional.none().value()">>, #{})
        ),
        ?_assertEqual({ok, true}, Eval(<<"optional.ofNonZeroValue('') == optional.none()">>, #{}))
    ].

macro_error_test() ->
    ?assertMatch(
        {error, [#{message := <<"optMap() variable name must be a simple identifier">>}]},
        cel_expr:compile(<<"optional.of(1).optMap(a.b, 1)">>, #{extensions => [optional]})
    ).

checked_test_() ->
    Env = #{extensions => [optional], variables => #{<<"m">> => {map, string, int}}},
    Output = fun(Source) ->
        {ok, Ast} = cel_expr:parse(Source, #{optional_syntax => true}),
        case cel_expr:check(Ast, Env) of
            {ok, #{output := T}} -> {ok, T};
            {error, Errors} -> {error, [Message || #{message := Message} <- Errors]}
        end
    end,
    [
        ?_assertEqual({ok, {opaque, <<"optional_type">>, [int]}}, Output(<<"m.?a">>)),
        ?_assertEqual({ok, int}, Output(<<"m.?a.orValue(0)">>)),
        ?_assertEqual({ok, {list, int}}, Output(<<"[?m.?a, 1]">>)),
        ?_assertEqual(
            {ok, {opaque, <<"optional_type">>, [int]}}, Output(<<"m[?'a'].optMap(x, x + 1)">>)
        ),
        ?_assertEqual(
            {error, [<<"expected type 'optional_type(int)' but found 'int'">>]},
            Output(<<"[?1]">>)
        )
    ].
