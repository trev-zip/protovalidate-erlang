-module(cel_expr_eval_tests).

-include_lib("eunit/include/eunit.hrl").

-behaviour(cel_expr_provider).

-export([field/4, has_field/4, new_message/3, find_type/2, find_enum_value/2, equal/4]).

%%% Activations

activation_fun_test() ->
    Lookup = fun
        (<<"x">>) -> {ok, 2};
        (_) -> error
    end,
    ?assertEqual({ok, 4}, eval(<<"x * x">>, Lookup)),
    ?assertEqual({error, <<"no such attribute: y">>}, eval(<<"y">>, Lookup)).

error_binding_test() ->
    Activation = #{<<"bad">> => {error, <<"unavailable">>}},
    ?assertEqual({error, <<"unavailable">>}, eval(<<"bad + 1">>, Activation)),
    ?assertEqual({ok, false}, eval(<<"bad == 1 && false">>, Activation)),
    ?assertEqual({ok, true}, eval(<<"true || bad">>, Activation)).

qualified_variable_test() ->
    %% The longest prefix that names a variable wins.
    Activation = #{<<"a.b">> => #{<<"c">> => 1}, <<"a">> => #{<<"b">> => #{<<"c">> => 2}}},
    ?assertEqual({ok, 1}, eval(<<"a.b.c">>, Activation)),
    ?assertEqual({ok, 2}, eval(<<"a['b'].c">>, Activation)).

container_test() ->
    {ok, Program} = cel_expr:compile(<<"x + y">>, #{container => <<"pkg.inner">>}),
    Activation = #{<<"pkg.inner.x">> => 1, <<"pkg.y">> => 2, <<"x">> => 100, <<"y">> => 200},
    ?assertEqual({ok, 3}, cel_expr:eval(Program, Activation)),
    {ok, Absolute} = cel_expr:compile(<<".x">>, #{container => <<"pkg.inner">>}),
    ?assertEqual({ok, 100}, cel_expr:eval(Absolute, Activation)).

comprehension_shadowing_test() ->
    ?assertEqual({ok, [2, 3]}, eval(<<"[1, 2].map(x, x + 1)">>, #{<<"x">> => 100})),
    ?assertEqual({ok, [100, 100]}, eval(<<"[1, 2].map(x, .x)">>, #{<<"x">> => 100})).

constants_test() ->
    {ok, Program} = cel_expr:compile(
        <<"size(this) >= rules.min && this.matches(rules.pattern)">>,
        #{constants => #{<<"rules">> => #{<<"min">> => 2, <<"pattern">> => <<"^a">>}}}
    ),
    ?assertEqual({ok, true}, cel_expr:eval(Program, #{<<"this">> => <<"abc">>})),
    ?assertEqual({ok, false}, cel_expr:eval(Program, #{<<"this">> => <<"a">>})),
    %% Comprehension variables shadow constants.
    {ok, Shadow} = cel_expr:compile(<<"[1].map(rules, rules)">>, #{constants => #{<<"rules">> => 2}}),
    ?assertEqual({ok, [1]}, cel_expr:eval(Shadow, #{})).

%%% Errors

lazy_constant_errors_test() ->
    %% A constant that fails is folded into a plan that fails when reached.
    ?assertEqual({ok, false}, eval(<<"false && 1 / 0 == 1">>, #{})),
    ?assertEqual({ok, 1}, eval(<<"true ? 1 : 1 / 0">>, #{})),
    ?assertEqual({error, <<"divide by zero">>}, eval(<<"1 / 0">>, #{})).

absorbed_errors_test() ->
    ?assertEqual({ok, false}, eval(<<"[1, 0, 2].all(x, 2 / x > 1)">>, #{})),
    ?assertEqual({ok, true}, eval(<<"[0, 1].exists(x, 2 / x == 2)">>, #{})),
    ?assertEqual({error, <<"divide by zero">>}, eval(<<"[1, 0].all(x, 2 / x > 0)">>, #{})).

regex_test_() ->
    [
        ?_assertEqual({ok, true}, eval(<<"'abc'.matches('^a.c$')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"matches('abc', 'b')">>, #{})),
        %% `$' matches only at the end, as in RE2.
        ?_assertEqual({ok, false}, eval(<<"'abc\\n'.matches('abc$')">>, #{})),
        ?_assertMatch(
            {error, <<"invalid regular expression '(?=a)': unsupported construct (?=">>},
            eval(<<"'a'.matches('(?=a)')">>, #{})
        ),
        ?_assertMatch(
            {error, <<"invalid regular expression", _/binary>>},
            eval(<<"'a'.matches('(a)\\\\1')">>, #{})
        ),
        ?_assertMatch(
            {error, <<"invalid regular expression", _/binary>>},
            eval(<<"'a'.matches(p)">>, #{<<"p">> => <<"a++">>})
        ),
        %% An escaped backslash before a digit is not a backreference.
        ?_assertEqual({ok, true}, eval(<<"'\\\\1'.matches('\\\\\\\\1')">>, #{})),
        %% Nothing is special in a character class.
        ?_assertEqual({ok, true}, eval(<<"'a*+?'.matches('^[*+?a]+$')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"']'.matches('[]]')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"'(?=x'.matches('[(?=x]+')">>, #{}))
    ].

%%% Functions

custom_function_test() ->
    Functions = #{
        {<<"double">>, receiver} => fun([N]) when is_integer(N) -> N * 2 end,
        {<<"greet">>, global} => fun
            ([Name]) when is_binary(Name) -> <<"hello ", Name/binary>>;
            ([_]) -> cel_expr:error(<<"not a name">>)
        end,
        {<<"pkg.answer">>, global} => fun([]) -> 42 end
    },
    Eval = fun(Source) ->
        {ok, Program} = cel_expr:compile(Source, #{functions => Functions}),
        cel_expr:eval(Program, #{})
    end,
    ?assertEqual({ok, 6}, Eval(<<"3.double()">>)),
    ?assertEqual({error, <<"no such overload: double(string)">>}, Eval(<<"'a'.double()">>)),
    ?assertEqual({ok, <<"hello you">>}, Eval(<<"greet('you')">>)),
    ?assertEqual({error, <<"not a name">>}, Eval(<<"greet(1)">>)),
    ?assertEqual({ok, 42}, Eval(<<"pkg.answer()">>)),
    ?assertEqual({error, <<"unknown function: nope">>}, Eval(<<"nope(1)">>)).

custom_function_bug_test() ->
    %% A function_clause from inside a function is a bug, not a missing
    %% overload.
    Functions = #{{<<"f">>, global} => fun([X]) -> lists:nth(X, []) end},
    {ok, Program} = cel_expr:compile(<<"f(1)">>, #{functions => Functions}),
    ?assertError(function_clause, cel_expr:eval(Program, #{})).

%%% Providers

%% A provider whose messages are maps of their set fields, with the types
%% and fields below.
provider_test_() ->
    Env = #{provider => {?MODULE, #{}}, container => <<"test">>},
    Eval = fun(Source, Activation) ->
        {ok, Program} = cel_expr:compile(Source, Env),
        cel_expr:eval(Program, Activation)
    end,
    Point = {message, <<"test.Point">>, #{<<"x">> => 1}},
    [
        ?_assertEqual({ok, 1}, Eval(<<"p.x">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, 0}, Eval(<<"p.y">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, true}, Eval(<<"has(p.x)">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, false}, Eval(<<"has(p.y)">>, #{<<"p">> => Point})),
        ?_assertEqual({error, <<"no such field: z">>}, Eval(<<"p.z">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, Point}, Eval(<<"Point{x: 1}">>, #{})),
        ?_assertEqual({ok, true}, Eval(<<"Point{x: 1} == p">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, false}, Eval(<<"Point{x: 2} == p">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, {type, <<"test.Point">>}}, Eval(<<"type(Point{})">>, #{})),
        ?_assertEqual({ok, true}, Eval(<<"type(p) == test.Point">>, #{<<"p">> => Point})),
        ?_assertEqual({ok, 2}, Eval(<<"Color.BLUE">>, #{})),
        ?_assertEqual({error, <<"unknown type: Missing">>}, Eval(<<"Missing{}">>, #{}))
    ].

field(_State, <<"test.Point">>, Fields, Field) when Field =:= <<"x">>; Field =:= <<"y">> ->
    {ok, maps:get(Field, Fields, 0)};
field(_State, _Type, _Fields, _Field) ->
    error.

has_field(_State, <<"test.Point">>, Fields, Field) when Field =:= <<"x">>; Field =:= <<"y">> ->
    is_map_key(Field, Fields);
has_field(_State, _Type, _Fields, _Field) ->
    error.

new_message(_State, <<"test.Point">> = Type, Fields) ->
    {ok, {message, Type, maps:from_list(Fields)}}.

find_type(_State, Name) ->
    Name =:= <<"test.Point">>.

find_enum_value(_State, <<"test.Color.BLUE">>) -> {ok, 2};
find_enum_value(_State, _Name) -> error.

equal(_State, _Type, A, B) ->
    A =:= B.

%%% Helpers

eval(Source, Activation) ->
    {ok, Program} = cel_expr:compile(Source),
    cel_expr:eval(Program, Activation).
