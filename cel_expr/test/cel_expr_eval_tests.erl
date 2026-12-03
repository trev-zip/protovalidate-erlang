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

folding_test_() ->
    %% has() tests of constants, and the &&, || and ?: they decide, are
    %% folded, with the errors evaluation would give.
    Rules = #{constants => #{<<"rules">> => #{<<"min">> => 2}}},
    Eval = fun(Source, Activation) ->
        {ok, Program} = cel_expr:compile(Source, Rules),
        cel_expr:eval(Program, Activation)
    end,
    NotBool = {error, <<"no such overload: logical operator on int">>},
    Bad = {error, <<"unavailable">>},
    [
        ?_assertEqual({ok, true}, Eval(<<"!has(rules.max) && x >= rules.min">>, #{<<"x">> => 3})),
        ?_assertEqual({ok, 1}, Eval(<<"has(rules.min) ? x : y">>, #{<<"x">> => 1})),
        ?_assertEqual({ok, 2}, Eval(<<"has(rules.max) ? x : y">>, #{<<"y">> => 2})),
        ?_assertEqual(NotBool, Eval(<<"has(rules.min) && x">>, #{<<"x">> => 1})),
        ?_assertEqual(NotBool, Eval(<<"x || has(rules.max)">>, #{<<"x">> => 1})),
        ?_assertEqual(NotBool, Eval(<<"true && 1">>, #{})),
        ?_assertEqual(
            Bad, Eval(<<"has(rules.min) && x">>, #{<<"x">> => {error, <<"unavailable">>}})
        ),
        ?_assertEqual(
            {ok, false}, Eval(<<"x && has(rules.max)">>, #{<<"x">> => {error, <<"unavailable">>}})
        ),
        ?_assertEqual({ok, true}, Eval(<<"x || has(rules.min)">>, #{<<"x">> => 1})),
        ?_assertEqual({ok, true}, Eval(<<"[1].all(e, has(rules.min))">>, #{})),
        ?_assertEqual(
            {error, <<"type 'int' has no field 'f'">>}, Eval(<<"false || has(rules.min.f)">>, #{})
        )
    ].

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

%% The regular expression tests run on the backend `CEL_EXPR_REGEX' names,
%% `re' unless it says `re2', as the conformance tests do.
regex_test_() ->
    [
        ?_assertEqual({ok, true}, eval(<<"'abc'.matches('^a.c$')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"matches('abc', 'b')">>, #{})),
        %% `$' matches only at the end, as in RE2.
        ?_assertEqual({ok, false}, eval(<<"'abc\\n'.matches('abc$')">>, #{})),
        %% \d and \w are ASCII, as in RE2; \pL is Unicode.
        ?_assertEqual({ok, false}, eval(<<"'\\u0663'.matches('^\\\\d$')">>, #{})),
        ?_assertEqual({ok, false}, eval(<<"'\\u00e9'.matches('^\\\\w$')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"'\\u00e9'.matches('^\\\\pL$')">>, #{})),
        %% Case folding is Unicode's.
        ?_assertEqual({ok, true}, eval(<<"'\\u017f'.matches('(?i)^s$')">>, #{})),
        ?_assertMatch(
            {error, <<"invalid regular expression", _/binary>>},
            eval(<<"'a'.matches('(a)\\\\1')">>, #{})
        ),
        ?_assertMatch(
            {error, <<"invalid regular expression", _/binary>>},
            eval(<<"'a'.matches(p)">>, #{<<"p">> => <<"a++">>})
        ),
        ?_assertMatch(
            {error, <<"invalid regular expression", _/binary>>},
            eval(<<"'a'.matches('(?=a)')">>, #{})
        ),
        %% An escaped backslash before a digit is not a backreference.
        ?_assertEqual({ok, true}, eval(<<"'\\\\1'.matches('\\\\\\\\1')">>, #{})),
        %% Nothing is special in a character class.
        ?_assertEqual({ok, true}, eval(<<"'a*+?'.matches('^[*+?a]+$')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"']'.matches('[]]')">>, #{})),
        ?_assertEqual({ok, true}, eval(<<"'(?=x'.matches('[(?=x]+')">>, #{}))
        | backend_regex_tests(regex_backend())
    ].

%% RE2's meaning, which both backends must give: whether each pattern
%% matches its subject, or `error' for a pattern RE2 refuses. These are
%% where re would read RE2's syntax otherwise, so its backend rewrites or
%% refuses them, and they are checked against RE2 itself on the re2 backend.
regex_meaning_test_() ->
    Thousand = binary:copy(<<"a">>, 1000),
    Cases = [
        %% A { that does not begin a repetition as RE2 reads one is literal.
        {<<"^a{,2}$">>, <<"a">>, false},
        {<<"^a{,2}$">>, <<"a{,2}">>, true},
        {<<"^a{ 2}$">>, <<"aa">>, false},
        {<<"^a{ 2}$">>, <<"a{ 2}">>, true},
        {<<"^a{2 }$">>, <<"aa">>, false},
        {<<"^a{2, 3}$">>, <<"aa">>, false},
        {<<"^a{01}$">>, <<"a">>, false},
        {<<"^a{01}$">>, <<"a{01}">>, true},
        {<<"^a{1234567890}$">>, <<"a{1234567890}">>, true},
        {<<"^a{,}$">>, <<"a{,}">>, true},
        {<<"^a{2$">>, <<"a{2">>, true},
        {<<"^{}$">>, <<"{}">>, true},
        {<<"^a{2}$">>, <<"aa">>, true},
        {<<"^a{2,}$">>, <<"aaa">>, true},
        {<<"^a{1,2}$">>, <<"aaa">>, false},
        {<<"^a{0}b$">>, <<"b">>, true},
        {<<"^a{2}?$">>, <<"aa">>, true},
        %% Repetitions over 1000, nested ones multiplied.
        {<<"^a{1000}$">>, Thousand, true},
        {<<"^(a{10}){100}$">>, Thousand, true},
        {<<"^(?:(a{10}){10}){10}$">>, Thousand, true},
        {<<"a{1001}">>, <<"a">>, error},
        {<<"a{1001,}">>, <<"a">>, error},
        {<<"a{0,1001}">>, <<"a">>, error},
        {<<"a{2,1}">>, <<"a">>, error},
        {<<"(a{100}){100}">>, <<"a">>, error},
        {<<"((a{10}){10}){11}">>, <<"a">>, error},
        {<<"(?:a{2}b){501}">>, <<"a">>, error},
        %% RE2's whitespace has no vertical tab.
        {<<"^\\s$">>, <<"\v">>, false},
        {<<"^\\s$">>, <<" ">>, true},
        {<<"^\\s$">>, <<"\f">>, true},
        {<<"^[\\s]$">>, <<"\v">>, false},
        {<<"^[^\\s]$">>, <<"\v">>, true},
        {<<"^\\S$">>, <<"\v">>, true},
        {<<"^\\S$">>, <<"\t">>, false},
        {<<"^[\\S]$">>, <<"\v">>, true},
        {<<"^[\\S]$">>, <<"\x{10FFFF}"/utf8>>, true},
        {<<"^[\\S]$">>, <<" ">>, false},
        {<<"^[^\\S]$">>, <<"\r">>, true},
        {<<"^[a\\S]$">>, <<"\n">>, false},
        {<<"^[[:space:]]$">>, <<"\v">>, true},
        %% \v is a vertical tab, not PCRE's vertical whitespace.
        {<<"^\\v$">>, <<"\v">>, true},
        {<<"^\\v$">>, <<"\n">>, false},
        {<<"^[\\v]$">>, <<"\v">>, true},
        %% Octal escapes, which PCRE might read as backreferences.
        {<<"^\\101$">>, <<"A">>, true},
        {<<"^[\\101]$">>, <<"A">>, true},
        {<<"^\\12$">>, <<"\n">>, true},
        {<<"^(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)\\10$">>, <<"abcdefghij\b">>, true},
        {<<"^\\0$">>, <<0>>, true},
        {<<"^\\08$">>, <<0, "8">>, true},
        {<<"^\\1234$">>, <<"S4">>, true},
        {<<"^\\777$">>, <<"\x{1FF}"/utf8>>, true},
        {<<"\\1">>, <<"a">>, error},
        {<<"(a)\\1">>, <<"aa">>, error},
        {<<"\\8">>, <<"8">>, error},
        {<<"[\\1]">>, <<1>>, error},
        %% A - after a set in a class is literal.
        {<<"^[\\d-z]$">>, <<"-">>, true},
        {<<"^[\\d-z]$">>, <<"y">>, false},
        {<<"^[\\pL-1]$">>, <<"-">>, true},
        {<<"^[\\s-z]$">>, <<"-">>, true},
        {<<"^[\\d-\\w]$">>, <<"-">>, true},
        {<<"^[[:alpha:]-1]$">>, <<"-">>, true},
        {<<"^[\\d-]$">>, <<"-">>, true},
        %% A class that begins with what PCRE would read as a POSIX class,
        %% and ranges that end in a [.
        {<<"^[:alpha:]+$">>, <<"alph:">>, true},
        {<<"^[.a.]$">>, <<".">>, true},
        {<<"^[[.a.]]$">>, <<"a]">>, true},
        {<<"^[=-[:space:]]$">>, <<"A]">>, true},
        {<<"^[=-[:space:]]$">>, <<":]">>, true},
        {<<"^[]-a]$">>, <<"^">>, true},
        %% In multi-line mode, ^ matches after a newline that ends the
        %% subject too, for the rest of the group.
        {<<"a\n(?m)^">>, <<"a\n">>, true},
        {<<"\n(?m:^)$">>, <<"\n">>, true},
        {<<"(?m:a)\n^">>, <<"a\n">>, false},
        {<<"(?m)(?-m)\n^">>, <<"\n">>, false},
        {<<"(?m)(?i-m:\n^)">>, <<"\n">>, false},
        %% Assertions repeat.
        {<<"^\\b*a$">>, <<"a">>, true},
        {<<"^*a\\z{1,2}$">>, <<"a">>, true},
        %% Escapes, groups and classes that are PCRE's, not RE2's.
        {<<"\\e">>, <<"\e">>, error},
        {<<"\\cA">>, <<1>>, error},
        {<<"\\o{101}">>, <<"A">>, error},
        {<<"\\x4">>, <<4>>, error},
        {<<"\\x">>, <<"x">>, error},
        {<<"\\h">>, <<" ">>, error},
        {<<"\\R">>, <<"\n">>, error},
        {<<"\\Z">>, <<"">>, error},
        {<<"\\G">>, <<"">>, error},
        {<<"\\K">>, <<"">>, error},
        {<<"\\E">>, <<"">>, error},
        {<<"\\k<n>">>, <<"">>, error},
        {<<"\\", "\x{e9}"/utf8>>, <<"\x{e9}"/utf8>>, error},
        {<<"(?x) a">>, <<"a">>, error},
        {<<"a(?#c)b">>, <<"ab">>, error},
        {<<"(?J)a">>, <<"a">>, error},
        {<<"(?n)a">>, <<"a">>, error},
        {<<"(?i-)a">>, <<"a">>, error},
        {<<"(?-)a">>, <<"a">>, error},
        {<<"(?^)a">>, <<"a">>, error},
        {<<"(?'n'a)">>, <<"a">>, error},
        {<<"(?=a)">>, <<"a">>, error},
        {<<"(?<=a)b">>, <<"ab">>, error},
        {<<"(?>a)">>, <<"a">>, error},
        {<<"(?|a)">>, <<"a">>, error},
        {<<"(?P=n)">>, <<"a">>, error},
        {<<"(*UTF)a">>, <<"a">>, error},
        {<<"a++">>, <<"a">>, error},
        {<<"[\\b]">>, <<"\b">>, error},
        {<<"[\\e]">>, <<"\e">>, error},
        {<<"[\\Q]\\E]">>, <<"]">>, error},
        {<<"[[:<:]]">>, <<"a">>, error},
        {<<"[[:foo:]]">>, <<"a">>, error},
        {<<"\\p{Xwd}">>, <<"a">>, error},
        {<<"\\p{L&}">>, <<"a">>, error},
        {<<"\\p{sc:Greek}">>, <<"a">>, error},
        %% RE2's own, which re reads as RE2 does.
        {<<"^\\x41\\x{42}$">>, <<"AB">>, true},
        {<<"^\\a\\f\\t\\n\\r$">>, <<7, 12, 9, 10, 13>>, true},
        {<<"^\\Q(?=a{,2}\\E$">>, <<"(?=a{,2}">>, true},
        {<<"^\\Qa\\\\E$">>, <<"a\\">>, true},
        {<<"^\\Qa*">>, <<"a*">>, true},
        {<<"^\\pL\\p{Greek}\\PN\\p{^N}$">>, <<"a", "\x{3b1}"/utf8, "bc">>, true},
        {<<"^(?P<a>x)(?<b>y)(?:z)(?i)W(?-i:w)(?s:.)(?U)a+$">>, <<"xyzww\naa">>, true},
        {<<"^(?)a$">>, <<"a">>, true},
        {<<"^(?i-s:A.)$">>, <<"a\n">>, false},
        {<<"^[[:^alpha:][:digit:]]+$">>, <<"1-">>, true},
        {<<"^[]a]+$">>, <<"]a">>, true},
        {<<"^[^]a]$">>, <<"b">>, true},
        {<<"^[a-]$">>, <<"-">>, true},
        {<<"^[[a]$">>, <<"[">>, true},
        {<<"^[\\-\\]\\\\]+$">>, <<"-]\\">>, true},
        {<<"^\\_\\ \\-\\}$">>, <<"_ -}">>, true},
        {<<"^a}$">>, <<"a}">>, true}
    ],
    [
        {
            iolist_to_binary(io_lib:format("~ts on ~w", [Pattern, Subject])),
            ?_assertMatch(
                Expected,
                case eval(<<"s.matches(p)">>, #{<<"s">> => Subject, <<"p">> => Pattern}) of
                    {ok, Matches} -> Matches;
                    {error, <<"invalid regular expression", _/binary>>} -> error
                end
            )
        }
     || {Pattern, Subject, Expected} <- Cases
    ].

%% Where the backends differ: re refuses what it cannot run with RE2's
%% meaning, and gives up on patterns that backtrack too far, which RE2 runs
%% in linear time.
backend_regex_tests(re) ->
    [
        ?_assertEqual(
            {error, <<"invalid regular expression '(?=a)': unsupported construct (?=">>},
            eval(<<"'a'.matches('(?=a)')">>, #{})
        ),
        ?_assertEqual(
            {error, <<"invalid regular expression '\\e': unsupported construct \\e">>},
            eval(<<"'a'.matches('\\\\e')">>, #{})
        ),
        ?_assertEqual(
            {error,
                <<"invalid regular expression '(a{100}){100}': invalid repetition size: {100}">>},
            eval(<<"'a'.matches('(a{100}){100}')">>, #{})
        ),
        %% Any byte, which re cannot match in a UTF-8 subject.
        ?_assertEqual(
            {error, <<"invalid regular expression '\\C': unsupported construct \\C">>},
            eval(<<"'a'.matches('\\\\C')">>, #{})
        ),
        ?_assertEqual(
            {error, <<"regular expression match limit exceeded">>},
            eval(<<"s.matches('^(a|a)*$')">>, #{<<"s">> => backtracking_subject()})
        ),
        ?_assertEqual(re2_unavailable(), compile(<<"'a'.matches('a')">>, #{regex => re2})),
        ?_assertMatch(
            {error, [#{message := <<"unknown regex backend: pcre">>}]},
            cel_expr:compile(<<"true">>, #{regex => pcre})
        )
    ];
backend_regex_tests(re2) ->
    [
        ?_assertEqual(
            {error, <<"invalid regular expression '(?=a)': invalid perl operator: (?=">>},
            eval(<<"'a'.matches('(?=a)')">>, #{})
        ),
        ?_assertEqual({ok, true}, eval(<<"'a'.matches('^\\\\C$')">>, #{})),
        %% No limit on backtracking: RE2 does not backtrack.
        ?_assertEqual(
            {ok, false},
            eval(<<"s.matches('^(a|a)*$')">>, #{<<"s">> => backtracking_subject()})
        ),
        ?_assertEqual(
            {ok, true},
            eval(<<"s.matches(p)">>, #{
                <<"s">> => binary:copy(<<"a">>, 100000), <<"p">> => <<"^(a|a)*$">>
            })
        )
    ].

%% A subject that `^(a|a)*$' fails to match only after trying every way of
%% matching its a's.
backtracking_subject() ->
    <<(binary:copy(<<"a">>, 40))/binary, "b">>.

%% The error compiling with the re2 backend gives when the re2 package is
%% not there, or the program it compiles when it is.
re2_unavailable() ->
    case cel_expr_stdlib:regex_backend(re2) of
        ok ->
            {ok, true};
        {error, Message} ->
            ?assertMatch(<<"the re2 regex backend needs the re2 package", _/binary>>, Message),
            {error, [#{message => Message, location => none}]}
    end.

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
    {ok, Program} = cel_expr:compile(Source, #{regex => regex_backend()}),
    cel_expr:eval(Program, Activation).

%% A program's compilation, or its evaluation if it compiles.
compile(Source, Env) ->
    case cel_expr:compile(Source, Env) of
        {ok, Program} -> cel_expr:eval(Program, #{});
        {error, _} = Error -> Error
    end.

regex_backend() ->
    case os:getenv("CEL_EXPR_REGEX") of
        "re2" -> re2;
        _ -> re
    end.
