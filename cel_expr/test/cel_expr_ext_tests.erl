-module(cel_expr_ext_tests).

-include_lib("eunit/include/eunit.hrl").

-define(ALL, [
    bindings,
    block,
    comprehensions,
    encoders,
    lists,
    math,
    network,
    optional,
    protos,
    sets,
    strings
]).

%% Each expression evaluates to its result, checked and unchecked.
eval_test_() ->
    [
        {Source, fun() ->
            ?assertEqual(Expected, eval(Source, #{extensions => ?ALL})),
            ?assertEqual(Expected, eval(Source, #{extensions => ?ALL, variables => #{}}))
        end}
     || {Source, Expected} <- [
            %% math
            {"math.ceil(-0.5)", {ok, -0.0}},
            {"math.round(-2.5)", {ok, -3.0}},
            {"math.trunc(1e300)", {ok, 1.0e300}},
            {"math.abs(-0.0)", {ok, 0.0}},
            {"math.abs(-9223372036854775808)", {error, <<"integer overflow">>}},
            {"math.bitShiftLeft(1, 63)", {ok, -9223372036854775808}},
            {"math.bitShiftLeft(1, 64)", {ok, 0}},
            {"math.bitShiftRight(-1, 60)", {ok, 15}},
            {"math.bitNot(0u)", {ok, {uint, 16#FFFFFFFFFFFFFFFF}}},
            {"math.greatest(1, 2u, 3.5)", {ok, 3.5}},
            {"math.least([3, 1u, 2.0])", {ok, {uint, 1}}},
            {"math.greatest(0.0/0.0, 1.0)", {error, <<"NaN values cannot be ordered: math.@max">>}},
            {"math.sqrt(-4)", {ok, nan}},
            %% lists, with the strings extension's `reverse' too
            {"'abc'.reverse()", {ok, <<"cba">>}},
            {"[1, 2, 3].reverse()", {ok, [3, 2, 1]}},
            {"[1, 'a'].sort()", {error, <<"list elements must have the same type">>}},
            {"[[1], [2, [3]]].flatten()", {ok, [1, 2, [3]]}},
            {"[1, 2, 3].slice(1, 5)", {error, <<"cannot slice(1, 5), list is length 3">>}},
            {"['b', 'a', 'c'].sortBy(x, x)", {ok, [<<"a">>, <<"b">>, <<"c">>]}},
            {"[1, 1u, 1.0, 2].distinct()", {ok, [1, 2]}},
            {"[1, 2].hasAll([2])", {ok, true}},
            %% sets
            {"sets.contains([1, 2.0], [1u])", {ok, true}},
            {"sets.intersects([1], [2])", {ok, false}},
            %% encoders
            {"base64.decode('aGVsbG8')", {ok, {bytes, <<"hello">>}}},
            {"base64.encode(b'hello')", {ok, <<"aGVsbG8=">>}},
            {"base64.decode('!!')", {error, <<"illegal base64 data">>}},
            %% network
            {"string(ip('2001:db8:0:0:1:0:0:1'))", {ok, <<"2001:db8::1:0:0:1">>}},
            {"string(ip('::1.2.3.4'))", {ok, <<"::102:304">>}},
            {"string(cidr('10.1.2.3/8').masked())", {ok, <<"10.0.0.0/8">>}},
            {"cidr('10.0.0.0/8').containsIP('10.255.0.1')", {ok, true}},
            {"cidr('1.2.3.4/033')",
                {error, <<"CIDR '1.2.3.4/033' parse error during conversion from string">>}},
            {"type(ip('1.2.3.4')) == net.IP", {ok, true}},
            %% bindings and blocks: a slot's error fails only its uses
            {"cel.bind(x, 1, x + x)", {ok, 2}},
            {"cel.block([1/0, 2], cel.index(1))", {ok, 2}},
            {"cel.block([1/0], cel.index(0))", {error, <<"divide by zero">>}},
            %% two-variable comprehensions
            {"{'a': 1}.transformMap(k, v, v * 2)", {ok, #{<<"a">> => 2}}},
            {"[1, 2].transformMapEntry(i, v, {'k': v})",
                {error, <<"insert failed: key k already exists">>}},
            {"[1, 2].all(i, v, i < v)", {ok, true}}
        ]
    ].

%% Macros check their arguments as they expand.
macro_error_test_() ->
    [
        {Source, fun() ->
            ?assertMatch(
                {error, [#{message := Message}]}, cel_expr:compile(Source, #{extensions => ?ALL})
            )
        end}
     || {Source, Message} <- [
            {"math.least('a', 1)", <<"math.least() simple literal arguments must be numeric">>},
            {"math.greatest()", <<"math.greatest() requires at least one argument">>},
            {"cel.bind(x.y, 1, 2)", <<"cel.bind() variable names must be simple identifiers">>},
            {"[1, 2].exists(i, i, true)", <<"duplicate variable name: i">>},
            {"proto.getExt(m, 1)", <<"invalid extension field">>},
            {"cel.index(-1)", <<"cel.index requires a single non-negative int constant arg">>}
        ]
    ].

%% Extensions' macros and functions are only there when they are enabled.
disabled_test() ->
    ?assertMatch({error, _}, eval("math.greatest(1, 2)", #{extensions => [lists]})),
    ?assertMatch({error, _}, eval("base64.encode(b'')", #{})),
    ?assertMatch({error, [_]}, cel_expr:compile(<<"[1].reverse()">>, #{variables => #{}})).

%% Blocks' slots have their types when checked.
block_type_test() ->
    {ok, Ast} = cel_expr:parse(<<"cel.block(['a'], cel.index(0) + 1)">>, #{extensions => [block]}),
    ?assertMatch(
        {error, [
            #{message := <<"found no matching overload for '_+_' applied to '(string, int)'">>}
        ]},
        cel_expr:check(Ast, #{variables => #{}, extensions => [bindings]})
    ).

eval(Source, Env) ->
    case cel_expr:compile(Source, Env) of
        {ok, Program} -> cel_expr:eval(Program, #{});
        {error, _} = Error -> Error
    end.
