-module(cel_expr_parser_tests).

-include_lib("eunit/include/eunit.hrl").

%% cel-go's parser tests run with a recursion limit of 32.
-define(CEL_GO_OPTIONS, #{max_recursion_depth => 32}).

%% Cases that hit limits of cel-go's ANTLR parser before the error this
%% parser reports first: its count of nested grammar rules (144) and its
%% error recovery (145). Both inputs are rejected either way.
-define(ANTLR_LIMITS, [144, 145]).

%%% Literals

int_test_() ->
    [
        ?_assertEqual({const, 1, {int, 9223372036854775807}}, expr(<<"9223372036854775807">>)),
        ?_assertEqual({const, 1, {int, -9223372036854775808}}, expr(<<"-9223372036854775808">>)),
        ?_assertEqual({const, 1, {int, -9223372036854775808}}, expr(<<"-0x8000000000000000">>)),
        ?_assertEqual([<<"invalid int literal">>], messages(<<"9223372036854775808">>)),
        ?_assertEqual([<<"invalid int literal">>], messages(<<"-9223372036854775809">>)),
        ?_assertEqual({const, 1, {int, 7}}, expr(<<"007">>))
    ].

uint_test_() ->
    [
        ?_assertEqual({const, 1, {uint, 18446744073709551615}}, expr(<<"18446744073709551615u">>)),
        ?_assertEqual({const, 1, {uint, 255}}, expr(<<"0xFFU">>)),
        ?_assertEqual([<<"invalid uint literal">>], messages(<<"18446744073709551616u">>)),
        %% Only ints and doubles take a sign.
        ?_assertEqual(<<"-_(1u)">>, debug(<<"-1u">>))
    ].

double_test_() ->
    [
        ?_assertEqual({const, 1, {double, 1.0e5}}, expr(<<"1e5">>)),
        ?_assertEqual({const, 1, {double, 0.5}}, expr(<<".5">>)),
        ?_assertEqual({const, 1, {double, -1.5e-3}}, expr(<<"-1.5E-3">>)),
        ?_assertEqual({const, 1, {double, 25.0}}, expr(<<"2.5e+1">>)),
        ?_assertMatch({const, 1, {double, Zero}} when Zero == 0, expr(<<"1e-400">>)),
        ?_assertEqual([<<"invalid double literal">>], messages(<<"1e400">>)),
        %% `1.' is the int 1 followed by a select without a field.
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"1.">>)),
        %% An exponent needs digits, or the `e' starts an identifier.
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"1e">>))
    ].

string_test_() ->
    [
        ?_assertEqual(<<"abc">>, string(<<"'abc'">>)),
        ?_assertEqual(<<"a\"b">>, string(<<"\"a\\\"b\"">>)),
        ?_assertEqual(
            <<7, 8, 12, 10, 13, 9, 11, $\\, $?, $", $', $`>>,
            string(<<"'\\a\\b\\f\\n\\r\\t\\v\\\\\\?\\\"\\'\\`'">>)
        ),
        %% Hex and octal escapes are code points in strings.
        ?_assertEqual(<<"ÿÿ"/utf8>>, string(<<"'\\xff\\377'">>)),
        ?_assertEqual(<<"\x{2764}\x{1F600}"/utf8>>, string(<<"'\\u2764\\U0001F600'">>)),
        ?_assertEqual(<<"é"/utf8>>, string(<<"'é'"/utf8>>)),
        ?_assertEqual([<<"invalid unicode code point">>], messages(<<"'\\ud800'">>)),
        ?_assertEqual([<<"invalid unicode code point">>], messages(<<"'\\U00110000'">>)),
        ?_assertMatch(
            [<<"Syntax error: token recognition error at: '\\q'">>], messages(<<"'\\q'">>)
        ),
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"'abc">>)),
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"'a\nb'">>))
    ].

raw_and_triple_quoted_test_() ->
    [
        ?_assertEqual(<<"a\\nb">>, string(<<"r'a\\nb'">>)),
        ?_assertEqual(<<"a\\nb">>, string(<<"R\"a\\nb\"">>)),
        ?_assertEqual(<<"a\nb'c">>, string(<<"'''a\nb'c'''">>)),
        ?_assertEqual(<<"a\\n\nb">>, string(<<"r\"\"\"a\\n\nb\"\"\"">>)),
        %% Line ends in the source become line feeds; escaped ones stay.
        ?_assertEqual(<<"a\nb\nc\r">>, string(<<"'''a\r\nb\rc\\r'''">>)),
        %% `rb' is an identifier, not a prefix.
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"rb'x'">>))
    ].

bytes_test_() ->
    [
        ?_assertEqual({const, 1, {bytes, <<255, 0, 1>>}}, expr(<<"b'\\xff\\000\\x01'">>)),
        ?_assertEqual({const, 1, {bytes, <<"é"/utf8>>}}, expr(<<"b'é'"/utf8>>)),
        ?_assertEqual({const, 1, {bytes, <<"\\x00">>}}, expr(<<"BR'\\x00'">>)),
        ?_assertEqual([<<"unable to unescape string">>], messages(<<"b'\\u0041'">>))
    ].

%%% Structure

prefix_operator_test_() ->
    [
        ?_assertEqual(<<"a">>, debug(<<"!!a">>)),
        ?_assertEqual(<<"!_(a)">>, debug(<<"!!!a">>)),
        ?_assertEqual(<<"-_(a)">>, debug(<<"---a">>)),
        ?_assertEqual(<<"1">>, debug(<<"--1">>)),
        ?_assertEqual(<<"!_(-1)">>, debug(<<"!-1">>)),
        ?_assertEqual(<<"-1.abs()">>, debug(<<"-1.abs()">>)),
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"-!a">>))
    ].

trailing_comma_test_() ->
    [
        ?_assertEqual(<<"[1,2]">>, debug(<<"[1, 2,]">>)),
        ?_assertEqual(<<"[]">>, debug(<<"[,]">>)),
        ?_assertEqual(<<"{1:2}">>, debug(<<"{1: 2,}">>)),
        ?_assertEqual(<<"M{f:1}">>, debug(<<"M{f: 1,}">>)),
        ?_assertMatch([<<"Syntax error: ", _/binary>>], messages(<<"f(1,)">>))
    ].

positions_test() ->
    %% a.b(c) + 1
    %% 0123456789
    {ok, #{expr := Expr, source_info := #{positions := Positions}}} = cel_expr:parse(
        <<"a.b(c) + 1">>
    ),
    {call, Add, undefined, <<"_+_">>, [{call, Call, A, <<"b">>, [C]}, One]} = Expr,
    ?assertEqual(
        #{
            cel_expr_ast:id(A) => 0,
            Call => 3,
            cel_expr_ast:id(C) => 4,
            Add => 7,
            cel_expr_ast:id(One) => 9
        },
        Positions
    ).

macro_positions_test() ->
    %% Every node of an expansion is at the macro call, and the iteration
    %% variable's identifier, which the expansion drops, has no position.
    {ok, #{expr := Expr, source_info := #{positions := Positions}}} =
        cel_expr:parse(<<"[1].all(x, x > 0)">>),
    {comprehension, Id, #{iter_range := Range, loop_step := Step}} = Expr,
    ?assertEqual(7, maps:get(Id, Positions)),
    {call, StepId, undefined, <<"_&&_">>, [{ident, AccuId, <<"@result">>}, _]} = Step,
    ?assertEqual(7, maps:get(StepId, Positions)),
    ?assertEqual(7, maps:get(AccuId, Positions)),
    ?assertEqual(0, maps:get(cel_expr_ast:id(Range), Positions)),
    ?assertEqual(lists:sort(ids(Expr)), lists:sort(maps:keys(Positions))).

line_offsets_test() ->
    {ok, #{source_info := #{line_offsets := Offsets}}} = cel_expr:parse(<<"a\n&& 'é'\n&& c"/utf8>>),
    ?assertEqual([0, 2, 9], Offsets).

%%% Options

no_macros_test() ->
    ?assertEqual(<<"has(a.b)">>, debug(<<"has(a.b)">>, #{macros => false})),
    ?assertEqual(<<"a.all(x,p)">>, debug(<<"a.all(x, p)">>, #{macros => false})).

accumulator_test() ->
    ?assertMatch(
        {ok, #{expr := {comprehension, _, #{accu_var := <<"__result__">>}}}},
        cel_expr:parse(<<"a.map(x, x)">>, #{hidden_accumulator_name => false})
    ),
    ?assertEqual(
        [<<"iteration variable overwrites accumulator variable">>],
        messages(<<"a.all(__result__, true)">>)
    ).

optional_syntax_test() ->
    ?assertEqual(
        [
            <<"unsupported syntax '.?'">>,
            <<"unsupported syntax '[?'">>,
            <<"unsupported syntax '?'">>
        ],
        messages(<<"a.?b[?c] + [?d]">>)
    ),
    ?assertEqual(
        <<"_+_(_[?_](_?._(a,\"b\"),c),[d])">>,
        debug(<<"a.?b[?c] + [?d]">>, #{optional_syntax => true})
    ).

ident_escape_syntax_test() ->
    ?assertEqual(<<"a.b-c">>, debug(<<"a.`b-c`">>)),
    ?assertEqual(
        [<<"unsupported syntax: '`'">>], messages(<<"a.`b-c`">>, #{ident_escape_syntax => false})
    ).

recursion_limit_test_() ->
    Nested = fun(N) -> iolist_to_binary([lists:duplicate(N, $[), $1, lists:duplicate(N, $])]) end,
    Chain = fun(N) -> iolist_to_binary(lists:join(" + ", lists:duplicate(N + 1, "1"))) end,
    [
        ?_assertMatch({ok, _}, cel_expr:parse(Nested(9), #{max_recursion_depth => 10})),
        ?_assertEqual(
            [<<"expression recursion limit exceeded: 10">>],
            messages(Nested(10), #{max_recursion_depth => 10})
        ),
        ?_assertMatch({ok, _}, cel_expr:parse(Chain(10), #{max_recursion_depth => 10})),
        ?_assertEqual(
            [<<"max recursion depth exceeded">>], messages(Chain(11), #{max_recursion_depth => 10})
        ),
        %% The default allows 250.
        ?_assertMatch({ok, _}, cel_expr:parse(Chain(250))),
        ?_assertEqual([<<"max recursion depth exceeded">>], messages(Chain(251)))
    ].

code_point_limit_test() ->
    ?assertMatch({ok, _}, cel_expr:parse(<<"'éé'"/utf8>>, #{max_code_points => 4})),
    ?assertEqual(
        [<<"expression code point size exceeds limit: size: 5, limit 4">>],
        messages(<<"'ééé'"/utf8>>, #{max_code_points => 4})
    ).

invalid_utf8_test() ->
    ?assertEqual([<<"invalid UTF-8">>], messages(<<"'", 255, "'">>)).

chardata_test() ->
    ?assertEqual(
        {ok, element(2, cel_expr:parse(<<"a + 1">>))}, cel_expr:parse(["a", <<" + ">>, $1])
    ).

%%% Errors

errors_in_source_order_test() ->
    ?assertEqual(
        [<<"reserved identifier: if">>, <<"invalid int literal">>, <<"reserved identifier: var">>],
        messages(<<"if + 99999999999999999999 + var">>)
    ).

format_error_test_() ->
    Format = fun(Source) ->
        {error, [Error | _]} = cel_expr:parse(Source),
        cel_expr:format_error(Source, Error)
    end,
    [
        ?_assertEqual(
            <<"ERROR: <input>:2:5: reserved identifier: if\n | b + if\n | ....^">>,
            Format(<<"a +\nb + if">>)
        ),
        ?_assertEqual(
            <<"ERROR: <input>:1:7: reserved identifier: if\n | 'é' + if\n | .\x{FF0E}....^"/utf8>>,
            Format(<<"'é' + if"/utf8>>)
        ),
        ?_assertEqual(
            <<"ERROR: <input>:1:2: Syntax error: token recognition error at: 'é'\n | aé\n | .\x{FF3E}"/utf8>>,
            Format(<<"aé"/utf8>>)
        ),
        ?_assertEqual(
            <<"ERROR: <input>:-1:0: max recursion depth exceeded">>,
            cel_expr:format_error(<<>>, #{
                message => <<"max recursion depth exceeded">>, location => none
            })
        )
    ].

%%% Helpers

expr(Source) ->
    {ok, #{expr := Expr}} = cel_expr:parse(Source),
    Expr.

string(Source) ->
    {const, _, {string, Value}} = expr(Source),
    Value.

debug(Source) ->
    debug(Source, #{}).

debug(Source, Options) ->
    {ok, #{expr := Expr}} = cel_expr:parse(Source, Options),
    strip(cel_expr_ast:debug(Expr)).

messages(Source) ->
    messages(Source, #{}).

messages(Source, Options) ->
    {error, Errors} = cel_expr:parse(Source, Options),
    [Message || #{message := Message} <- Errors].

ids({const, Id, _}) ->
    [Id];
ids({ident, Id, _}) ->
    [Id];
ids({select, Id, Operand, _, _}) ->
    [Id | ids(Operand)];
ids({call, Id, Target, _, Args}) ->
    [Id | lists:append([ids(E) || E <- [Target || Target =/= undefined] ++ Args])];
ids({list, Id, Elements, _}) ->
    [Id | lists:append([ids(E) || E <- Elements])];
ids({map, Id, Entries}) ->
    [Id | lists:append([[EntryId | ids(K) ++ ids(V)] || {EntryId, K, V, _} <- Entries])];
ids({struct, Id, _, Fields}) ->
    [Id | lists:append([[FieldId | ids(V)] || {FieldId, _, V, _} <- Fields])];
ids({comprehension, Id, C}) ->
    Parts = [iter_range, accu_init, loop_condition, loop_step, result],
    [Id | lists:append([ids(maps:get(P, C)) || P <- Parts])].

%%% cel-go's parser tests

%% Each case of cel-go's parser tests: the tree, compared without the IDs
%% and node kinds it is adorned with, or the errors. Syntax error messages
%% are ANTLR's, so only their presence is compared; the first error of
%% another kind must match exactly.
cel_go_test_() ->
    %% rebar3 copies the test directory, data and all, next to the module.
    Dir = filename:dirname(code:which(?MODULE)),
    {ok, Cases} = file:consult(filename:join(Dir, "cel_go_parser_cases.eterm")),
    [
        {lists:flatten(io_lib:format("~b: ~ts", [N, printable(Input)])), fun() ->
            cel_go_case(Case)
        end}
     || #{index := N, input := Input} = Case <- Cases,
        not lists:member(N, ?ANTLR_LIMITS)
    ].

cel_go_case(#{input := Input, options := Options} = Case) ->
    Result = cel_expr:parse(Input, maps:merge(?CEL_GO_OPTIONS, Options)),
    case {Case, Result} of
        {#{tree := Tree}, {ok, #{expr := Expr}}} ->
            ?assertEqual(strip(unadorn(Tree)), strip(cel_expr_ast:debug(Expr)));
        {#{tree := _}, {error, Errors}} ->
            ?assertEqual(ok, [cel_expr:format_error(Input, E) || E <- Errors]);
        {#{errors := Expected}, {ok, #{expr := Expr}}} ->
            ?assertEqual(Expected, cel_expr_ast:debug(Expr));
        {#{errors := Expected}, {error, [First | _]}} ->
            [FirstExpected | _] = [
                Part
             || Part <- binary:split(Expected, <<"ERROR:">>, [global]), strip(Part) =/= <<>>
            ],
            case binary:match(FirstExpected, <<"Syntax error:">>) of
                nomatch ->
                    ?assertEqual(
                        strip(<<"ERROR:", FirstExpected/binary>>),
                        strip(cel_expr:format_error(Input, First))
                    );
                _ ->
                    ok
            end
    end.

unadorn(Tree) ->
    re:replace(Tree, <<"\\^#[^#]*#">>, <<>>, [global, unicode, {return, binary}]).

strip(Text) ->
    re:replace(Text, <<"[ \\t\\n\\r]">>, <<>>, [global, {return, binary}]).

printable(Input) ->
    case unicode:characters_to_list(Input) of
        Chars when is_list(Chars) -> lists:sublist(string:replace(Chars, "\n", " ", all), 60);
        _ -> io_lib:format("~w", [Input])
    end.
