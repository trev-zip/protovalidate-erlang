-module(protovalidate_tests).

-include_lib("eunit/include/eunit.hrl").

%% The fixtures are test/proto's protos, compiled by its generate.sh. The
%% conformance check (protovalidate_conformance) covers the rules
%% themselves; these cover the API. Patterns run on the regular expression
%% backend `CEL_EXPR_REGEX' names, `re' unless it says `re2', as cel_expr's
%% tests do.

valid_test() ->
    ?assertEqual(ok, validate(<<"example.v1.User{name: 'ada', tags: ['a'], scores: {'x': 1}}">>)).

field_rule_test() ->
    ?assertMatch(
        {error,
            {validation, [
                #{
                    field := #{
                        elements := [
                            #{
                                field_number := 1,
                                field_name := <<"name">>,
                                field_type := 'TYPE_STRING'
                            }
                        ]
                    },
                    rule := #{
                        elements := [
                            #{
                                field_number := 14,
                                field_name := <<"string">>,
                                field_type := 'TYPE_MESSAGE'
                            },
                            #{
                                field_number := 2,
                                field_name := <<"min_len">>,
                                field_type := 'TYPE_UINT64'
                            }
                        ]
                    },
                    rule_id := <<"string.min_len">>,
                    message := <<"must be at least 1 characters">>
                }
            ]}},
        validate(<<"example.v1.User{name: '', email: 'a@b.c'}">>)
    ).

ignored_when_zero_test() ->
    %% email is only checked when set.
    ?assertEqual(ok, validate(<<"example.v1.User{name: 'ada'}">>)),
    ?assertMatch(
        {error, {validation, [#{rule_id := <<"string.email">>}]}},
        validate(<<"example.v1.User{name: 'ada', email: 'nope'}">>)
    ).

item_test() ->
    {error, {validation, [Violation]}} = validate(
        <<"example.v1.User{name: 'ada', tags: ['ok', 'long']}">>
    ),
    #{field := #{elements := [Tags]}, rule := #{elements := Rule}} = Violation,
    ?assertEqual(
        #{
            field_number => 3,
            field_name => <<"tags">>,
            field_type => 'TYPE_STRING',
            subscript => {index, 1}
        },
        Tags
    ),
    ?assertEqual(
        [<<"repeated">>, <<"items">>, <<"string">>, <<"max_len">>],
        [N || #{field_name := N} <- Rule]
    ).

map_value_test() ->
    {error, {validation, [Violation]}} = validate(
        <<"example.v1.User{name: 'ada', scores: {'x': -1}}">>
    ),
    #{field := #{elements := [Scores]}, rule_id := <<"int32.gte">>} = Violation,
    ?assertEqual(
        #{
            field_number => 4,
            field_name => <<"scores">>,
            field_type => 'TYPE_MESSAGE',
            key_type => 'TYPE_STRING',
            value_type => 'TYPE_INT32',
            subscript => {string_key, <<"x">>}
        },
        Scores
    ),
    ?assertNot(maps:is_key(for_key, Violation)).

nested_required_test() ->
    ?assertMatch(
        {error,
            {validation, [
                #{
                    field := #{
                        elements := [#{field_name := <<"address">>}, #{field_name := <<"city">>}]
                    },
                    rule_id := <<"required">>,
                    message := <<"value is required">>
                }
            ]}},
        validate(<<"example.v1.User{name: 'ada', address: example.v1.Address{}}">>)
    ).

message_rule_test() ->
    {error, {validation, [Violation]}} = validate(
        <<"example.v1.User{name: 'a@b.c', email: 'a@b.c'}">>
    ),
    ?assertEqual(
        #{rule_id => <<"user.name_not_email">>, message => <<"name must not be the email">>},
        Violation
    ).

no_rules_test_() ->
    %% A type without rules passes without being decoded.
    [
        ?_assertEqual(ok, protovalidate:validate(compile(Type), <<255, 255>>))
     || Type <- [<<"example.v1.NoRules">>, <<"example.v1.Bundle">>]
    ].

has_rules_test_() ->
    [
        {Type, ?_assertEqual(Expected, protovalidate:has_rules(compile(Type)))}
     || {Type, Expected} <- [
            {<<"example.v1.User">>, true},
            %% Rules only in a contained type.
            {<<"example.v1.Account">>, true},
            %% A rule that does not compile, which is still reported.
            {<<"example.v1.BadRule">>, true},
            {<<"example.v1.NoRules">>, false},
            %% Fields, items and values of types without rules, and itself.
            {<<"example.v1.Bundle">>, false}
        ]
    ].

compilation_error_test() ->
    %% A rule that does not compile fails the messages that reach it.
    {ok, Compiled} = protovalidate:compile(validator(), <<"example.v1.BadRule">>),
    ?assertMatch(
        {error, {compilation, <<"failed to compile expression bad: ", _/binary>>}},
        protovalidate:validate(Compiled, <<>>)
    ).

unknown_type_test() ->
    ?assertEqual(
        {error, <<"unknown message type: example.v1.Missing">>},
        protovalidate:compile(validator(), <<"example.v1.Missing">>)
    ).

copy_test() ->
    %% Compiled rules hold their provider, which names descriptors kept
    %% elsewhere, so they are small to send to another process or store.
    {ok, Compiled} = protovalidate:compile(validator(), <<"example.v1.User">>),
    Encoded = term_to_binary(Compiled),
    ?assert(byte_size(Encoded) < 100_000),
    Bad = encoded(<<"example.v1.User{name: '', email: 'a@b.c'}">>),
    ?assertMatch(
        {error, {validation, [#{rule_id := <<"string.min_len">>}]}},
        protovalidate:validate(binary_to_term(Encoded), Bad)
    ).

malformed_test() ->
    {ok, Compiled} = protovalidate:compile(validator(), <<"example.v1.User">>),
    ?assertMatch({error, {runtime, _}}, protovalidate:validate(Compiled, <<255>>)).

pattern_test_() ->
    [
        ?_assertEqual(ok, validate(words(<<"some words">>))),
        ?_assertMatch(
            {error, {validation, [#{rule_id := <<"string.pattern">>}]}},
            validate(words(<<"a!">>))
        )
        | backend_pattern_tests(regex_backend())
    ].

%% Text that `Words''s pattern fails to match only after trying every way
%% of splitting it into words, which re gives up on.
backend_pattern_tests(re) ->
    [
        ?_assertEqual(
            {error,
                {runtime,
                    <<"error evaluating string.pattern: regular expression match limit exceeded">>}},
            validate(words(almost_words()))
        ),
        ?_test(
            case cel_expr_stdlib:regex_backend(re2) of
                ok ->
                    ?assertMatch({ok, _}, protovalidate:new(provider(), #{regex => re2}));
                {error, Message} ->
                    ?assertEqual({error, Message}, protovalidate:new(provider(), #{regex => re2}))
            end
        ),
        ?_assertEqual(
            {error, <<"unknown regex backend: pcre">>},
            protovalidate:new(provider(), #{regex => pcre})
        )
    ];
backend_pattern_tests(re2) ->
    [
        ?_assertMatch(
            {error, {validation, [#{rule_id := <<"string.pattern">>}]}},
            validate(words(almost_words()))
        )
    ].

words(Text) ->
    <<"example.v1.Words{text: '", Text/binary, "'}">>.

almost_words() ->
    <<(binary:copy(<<"a">>, 40))/binary, "!">>.

encode_test() ->
    %% Encoded violations read back as buf.validate.Violations.
    {error, {validation, Violations}} = validate(
        <<"example.v1.User{name: '', email: 'a@b.c', tags: ['long']}">>
    ),
    Encoded = protovalidate_violations:encode(Violations),
    {ok, Read} = cel_expr_pb:message(provider(), <<"buf.validate.Violations">>, Encoded),
    {ok, Program} = cel_expr:compile(
        <<"v.violations.map(x, [x.rule_id, x.field.elements.map(e, e.field_name)])">>, #{
            provider => provider()
        }
    ),
    ?assertEqual(
        {ok, [[<<"string.min_len">>, [<<"name">>]], [<<"string.max_len">>, [<<"tags">>]]]},
        cel_expr:eval(Program, #{<<"v">> => Read})
    ).

%%% Helpers

provider() ->
    Dir = filename:dirname(code:which(?MODULE)),
    {ok, Encoded} = file:read_file(filename:join([Dir, "proto", "fixtures.binpb"])),
    {ok, Provider} = cel_expr_pb:provider(Encoded),
    Provider.

compile(Type) ->
    {ok, Compiled} = protovalidate:compile(validator(), Type),
    Compiled.

validator() ->
    {ok, Validator} = protovalidate:new(provider(), #{regex => regex_backend()}),
    Validator.

regex_backend() ->
    case os:getenv("CEL_EXPR_REGEX") of
        "re2" -> re2;
        _ -> re
    end.

%% Validates the message a CEL message literal makes.
validate(Literal) ->
    {ok, Program} = cel_expr:compile(Literal, #{provider => provider()}),
    {ok, {message, Type, _} = Message} = cel_expr:eval(Program, #{}),
    protovalidate:validate(validator(), Type, cel_expr_pb:encode(Message)).

%% The encoding of the message a CEL message literal makes.
encoded(Literal) ->
    {ok, Program} = cel_expr:compile(Literal, #{provider => provider()}),
    {ok, Message} = cel_expr:eval(Program, #{}),
    cel_expr_pb:encode(Message).
