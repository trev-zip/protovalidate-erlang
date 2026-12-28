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
    regex,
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

%% The regex extension, beyond the conformance tests, on the backend
%% `CEL_EXPR_REGEX' names: each function with its pattern as a constant,
%% which compiles once, and as a variable.
regex_test_() ->
    [
        {iolist_to_binary(io_lib:format("~ts ~tp ~tp", [Function, S, [Pattern | Args]])), fun() ->
            Variables = #{<<"s">> => S, <<"p">> => Pattern},
            Rest = [[<<", ">>, literal(Arg)] || Arg <- Args],
            [
                ?assertEqual(
                    Expected,
                    eval([Function, <<"(s, ">>, P, Rest, <<")">>], regex_env(), Variables)
                )
             || P <- [<<"p">>, literal(Pattern)]
            ]
        end}
     || {Function, S, Pattern, Args, Expected} <- [
            {<<"regex.extract">>, <<"ab">>, <<"x*">>, [], {ok, {optional, <<>>}}},
            {<<"regex.extract">>, <<"ab">>, <<"a(x)?">>, [], {ok, optional_none}},
            {<<"regex.extract">>, <<"b">>, <<"(a)|b">>, [], {ok, optional_none}},
            %% More groups than one are an error even without a match.
            {<<"regex.extract">>, <<"x">>, <<"(a)(b)">>, [],
                {error, <<"regular expression has more than one capturing group: '(a)(b)'">>}},
            {<<"regex.extract">>, <<"(a)(b)">>, <<"[(](a)\\)\\(b\\Q)">>, [],
                {ok, {optional, <<"a">>}}},
            {<<"regex.extractAll">>, <<"abc">>, <<"b*">>, [], {ok, [<<>>, <<"b">>, <<>>]}},
            {<<"regex.extractAll">>, <<"a\nb">>, <<"(?m)^.">>, [], {ok, [<<"a">>, <<"b">>]}},
            {<<"regex.extractAll">>, <<>>, <<"a">>, [], {ok, []}},
            %% The first alternative that matches wins, though it is empty.
            {<<"regex.replace">>, <<"aa">>, <<"|a">>, [<<"-">>], {ok, <<"-a-a-">>}},
            {<<"regex.replace">>, <<"aab">>, <<"a*?">>, [<<"-">>], {ok, <<"-a-a-b-">>}},
            {<<"regex.replace">>, <<"a\nb">>, <<"$">>, [<<"-">>], {ok, <<"a\nb-">>}},
            {<<"regex.replace">>, <<"a\n">>, <<"(?m)$">>, [<<"-">>], {ok, <<"a-\n-">>}},
            {<<"regex.replace">>, <<"a\nb">>, <<"\\B|\n">>, [<<"-">>], {ok, <<"a-b">>}},
            %% RE2 itself has \B match between a character's bytes too.
            {<<"regex.replace">>, <<"\x{e9}\n"/utf8>>, <<"\\B">>, [<<"-">>],
                {ok, <<"-\x{e9}-\n-"/utf8>>}},
            %% Flags, and quotes without an end, stay in the pattern.
            {<<"regex.replace">>, <<"AbB">>, <<"(?iU)b+">>, [<<"[\\0]">>], {ok, <<"A[b][B]">>}},
            {<<"regex.replace">>, <<"a.b.">>, <<"\\Q.">>, [<<"!">>], {ok, <<"a!b!">>}},
            {<<"regex.replace">>, <<"a\\b">>, <<"\\Qa\\E\\\\\\Qb">>, [<<"\\0\\\\">>],
                {ok, <<"a\\b\\">>}},
            {<<"regex.replace">>, <<"ab">>, <<"(?P<x>a)(?:b)(c)?">>, [<<"\\1\\2\\10">>],
                {ok, <<"aa0">>}},
            {<<"regex.replace">>, <<"\x{e9}\x{1F600}"/utf8>>, <<".">>, [<<"\\0\x{2603}"/utf8>>, 1],
                {ok, <<"\x{e9}\x{2603}\x{1F600}"/utf8>>}},
            %% As in cel-go, the replacement is only read for a match, and
            %% nothing is for none.
            {<<"regex.replace">>, <<"a">>, <<"b">>, [<<"\\9">>], {ok, <<"a">>}},
            {<<"regex.replace">>, <<"a">>, <<"(">>, [<<"b">>, 0], {ok, <<"a">>}},
            {<<"regex.replace">>, <<"a">>, <<"a">>, [<<"\\1">>],
                {error,
                    <<"invalid replacement string: '\\1' references group 1 but regex has only 0 group(s)">>}},
            {<<"regex.replace">>, <<"a">>, <<"a">>, [<<"\\">>],
                {error, <<"invalid replacement string: '\\' \\ not allowed at end">>}},
            {<<"regex.replace">>, <<"a">>, <<"a">>, [<<"\\x">>],
                {error,
                    <<"invalid replacement string: '\\x' \\ must be followed by a digit or \\">>}}
        ]
    ].

%% Patterns that only compile once they are put in a group are refused, as
%% are those only re has.
regex_invalid_test_() ->
    [
        {Pattern,
            ?_assertMatch(
                {error, <<"invalid regular expression '", _/binary>>},
                eval(<<"regex.replace('a', p, '')">>, regex_env(), #{<<"p">> => Pattern})
            )}
     || Pattern <- [<<"a)(?:b">>, <<"a)|(b">>, <<"(?=a)">>, <<"(a)\\1">>, <<"a\\">>, <<"[a">>]
    ].

%% Finding every match takes time linear in the subject, where checking
%% that all of it is UTF-8 for each would take minutes.
regex_linear_test_() ->
    S = binary:copy(<<"ab">>, 200000),
    Source = <<"regex.replace(s, 'x*', '') == s && size(regex.extractAll(s, 'a')) == 200000">>,
    {timeout, 30, ?_assertEqual({ok, true}, eval(Source, regex_env(), #{<<"s">> => S}))}.

regex_env_test() ->
    Extension = #{extensions => [regex]},
    ?assertMatch(
        {error, [#{message := <<"the regex extension needs the optional extension">>}]},
        cel_expr:compile(<<"regex.replace('a', 'a', 'b')">>, Extension)
    ),
    %% Arguments of other types have no overload.
    ?assertEqual(
        {error, <<"no such overload: regex.replace(int, string, string)">>},
        eval(<<"regex.replace(1, 'a', 'b')">>, regex_env(), #{})
    ),
    ?assertMatch(
        {error, [#{message := <<"found no matching overload for 'extract'", _/binary>>}]},
        eval(<<"regex.extract('a', 1)">>, (regex_env())#{variables => #{}}, #{})
    ),
    %% A custom function in the place of one gets its pattern as it is.
    Custom = #{{<<"regex.extract">>, global} => fun([_, Pattern]) -> Pattern end},
    ?assertEqual(
        {ok, <<"p">>},
        eval(<<"regex.extract('a', 'p')">>, (regex_env())#{functions => Custom}, #{})
    ).

regex_env() ->
    Backend =
        case os:getenv("CEL_EXPR_REGEX") of
            "re2" -> re2;
            _ -> re
        end,
    #{extensions => [optional, regex], regex => Backend}.

%% A string or int as CEL writes it.
literal(N) when is_integer(N) -> integer_to_binary(N);
literal(S) -> [$', [escape(C) || <<C/utf8>> <= S], $'].

escape($\n) -> <<"\\n">>;
escape($\\) -> <<"\\\\">>;
escape(C) -> <<C/utf8>>.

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
    eval(Source, Env, #{}).

eval(Source, Env, Activation) ->
    case cel_expr:compile(Source, Env) of
        {ok, Program} -> cel_expr:eval(Program, Activation);
        {error, _} = Error -> Error
    end.
