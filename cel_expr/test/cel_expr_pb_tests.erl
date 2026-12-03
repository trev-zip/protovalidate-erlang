-module(cel_expr_pb_tests).

-include_lib("eunit/include/eunit.hrl").

%% The fixtures are test/proto's protos, compiled by its generate.sh.

%%% Editions

editions_presence_test() ->
    %% implicit = 0, explicit = 0: only the explicit field is set.
    Message = message(<<"fixture.editions.Defaults">>, <<8, 0, 16, 0>>),
    ?assertEqual({ok, false}, eval(<<"has(m.implicit)">>, Message)),
    ?assertEqual({ok, true}, eval(<<"has(m.explicit)">>, Message)),
    ?assertEqual({ok, false}, eval(<<"has(m.inner)">>, Message)).

editions_encoding_test_() ->
    Make = fun(Source) ->
        {ok, {message, _, _} = M} = eval(Source, #{}),
        cel_expr_pb:encode(M)
    end,
    [
        %% Packed by default, expanded by feature.
        ?_assertEqual(<<26, 2, 1, 2>>, Make(<<"fixture.editions.Defaults{packed: [1, 2]}">>)),
        ?_assertEqual(<<32, 1, 32, 2>>, Make(<<"fixture.editions.Defaults{expanded: [1, 2]}">>)),
        %% A delimited message is a group: start tag 5, contents, end tag 5.
        ?_assertEqual(
            <<43, 10, 1, $a, 44>>,
            Make(<<"fixture.editions.Defaults{delimited: fixture.editions.Inner{name: 'a'}}">>)
        ),
        %% Implicit fields with their defaults are left out.
        ?_assertEqual(<<>>, Make(<<"fixture.editions.Defaults{implicit: 0}">>)),
        ?_assertEqual(<<16, 0>>, Make(<<"fixture.editions.Defaults{explicit: 0}">>))
    ].

editions_group_read_test() ->
    Message = message(<<"fixture.editions.Defaults">>, <<43, 10, 1, $a, 44>>),
    ?assertEqual({ok, <<"a">>}, eval(<<"m.delimited.name">>, Message)),
    ?assertEqual({ok, true}, eval(<<"has(m.delimited)">>, Message)).

closed_enum_default_test() ->
    %% A closed enum's default is its first value.
    ?assertEqual({ok, 1}, eval(<<"m.closed">>, message(<<"fixture.editions.Defaults">>, <<>>))).

%%% proto2

proto2_defaults_test_() ->
    Message = message(<<"fixture.proto2.Defaults">>, <<>>),
    [
        ?_assertEqual({ok, 42}, eval(<<"m.number">>, Message)),
        ?_assertEqual({ok, <<"hi">>}, eval(<<"m.text">>, Message)),
        ?_assertEqual({ok, {bytes, <<1, 255>>}}, eval(<<"m.data">>, Message)),
        ?_assertEqual({ok, infinity}, eval(<<"m.ratio">>, Message)),
        ?_assertEqual({ok, 3}, eval(<<"m.level">>, Message)),
        ?_assertEqual({ok, 4}, eval(<<"m.high">>, Message)),
        ?_assertEqual({ok, false}, eval(<<"has(m.number)">>, Message))
    ].

proto2_packing_test() ->
    {ok, M} = eval(<<"fixture.proto2.Defaults{expanded: [1], packed: [1, 2]}">>, #{}),
    ?assertEqual(<<56, 1, 66, 2, 1, 2>>, cel_expr_pb:encode(M)),
    %% Either encoding reads back.
    Message = message(<<"fixture.proto2.Defaults">>, <<58, 2, 1, 2, 64, 3>>),
    ?assertEqual({ok, [1, 2]}, eval(<<"m.expanded">>, Message)),
    ?assertEqual({ok, [3]}, eval(<<"m.packed">>, Message)).

%%% proto3

scalars_test_() ->
    {ok, M} = eval(
        <<
            "fixture.proto3.Scalars{int32: -1, uint64: 18446744073709551615u, sint32: -2, "
            "sfixed64: -3, float: 1.5, double: -0.25, bytes: b'\\x00', strings: ['a', 'b'], "
            "counts: {'x': 1}, color: 1}"
        >>,
        #{}
    ),
    Message = #{<<"m">> => M},
    [
        ?_assertEqual({ok, -1}, eval(<<"m.int32">>, Message)),
        ?_assertEqual({ok, {uint, 18446744073709551615}}, eval(<<"m.uint64">>, Message)),
        ?_assertEqual({ok, -2}, eval(<<"m.sint32">>, Message)),
        ?_assertEqual({ok, -3}, eval(<<"m.sfixed64">>, Message)),
        ?_assertEqual({ok, 1.5}, eval(<<"m.float">>, Message)),
        ?_assertEqual({ok, -0.25}, eval(<<"m.double">>, Message)),
        ?_assertEqual({ok, {bytes, <<0>>}}, eval(<<"m.bytes">>, Message)),
        ?_assertEqual({ok, [<<"a">>, <<"b">>]}, eval(<<"m.strings">>, Message)),
        ?_assertEqual({ok, #{<<"x">> => 1}}, eval(<<"m.counts">>, Message)),
        ?_assertEqual({ok, 1}, eval(<<"m.color">>, Message)),
        ?_assertEqual(
            {ok, true},
            eval(
                <<"m == fixture.proto3.Scalars{color: 1, counts: {'x': 1}, int32: -1, uint64: 18446744073709551615u, sint32: -2, sfixed64: -3, float: 1.5, double: -0.25, bytes: b'\\x00', strings: ['a', 'b']}">>,
                Message
            )
        )
    ].

presence_test_() ->
    Empty = message(<<"fixture.proto3.Scalars">>, <<>>),
    {ok, Set} = eval(<<"fixture.proto3.Scalars{optional_int32: 0, number: 0, wrapped: 0}">>, #{}),
    [
        ?_assertEqual({ok, false}, eval(<<"has(m.optional_int32)">>, Empty)),
        ?_assertEqual({ok, true}, eval(<<"has(m.optional_int32)">>, #{<<"m">> => Set})),
        ?_assertEqual({ok, true}, eval(<<"has(m.number)">>, #{<<"m">> => Set})),
        ?_assertEqual({ok, false}, eval(<<"has(m.text)">>, #{<<"m">> => Set})),
        %% An unset wrapper is null; a set one is its value.
        ?_assertEqual({ok, null}, eval(<<"m.wrapped">>, Empty)),
        ?_assertEqual({ok, 0}, eval(<<"m.wrapped">>, #{<<"m">> => Set})),
        ?_assertEqual(
            {ok, false},
            eval(<<"Set == m">>, #{<<"m">> => Set, <<"Set">> => maps:get(<<"m">>, Empty)})
        )
    ].

any_test() ->
    {ok, M} = eval(<<"fixture.proto3.Scalars{any: fixture.proto3.Scalars{int32: 7}}">>, #{}),
    ?assertEqual({ok, 7}, eval(<<"m.any.int32">>, #{<<"m">> => M})),
    {ok, Wrapped} = eval(<<"fixture.proto3.Scalars{any: 'text'}">>, #{}),
    ?assertEqual({ok, <<"text">>}, eval(<<"m.any">>, #{<<"m">> => Wrapped})).

non_finite_test() ->
    %% A float NaN (0x7FC00000) and a double -infinity.
    Message = message(
        <<"fixture.proto3.Scalars">>, <<53, 0, 0, 192, 127, 57, 0, 0, 0, 0, 0, 0, 240, 255>>
    ),
    ?assertEqual({ok, nan}, eval(<<"m.float">>, Message)),
    ?assertEqual({ok, '-infinity'}, eval(<<"m.double">>, Message)),
    %% A message holding NaN equals nothing, itself included.
    ?assertEqual({ok, false}, eval(<<"m == m">>, Message)).

errors_test_() ->
    Provider = provider(),
    [
        ?_assertEqual(
            {error, <<"unknown message type: fixture.Missing">>},
            cel_expr_pb:message(Provider, <<"fixture.Missing">>, <<>>)
        ),
        ?_assertEqual(
            {error, <<"malformed message: fixture.proto3.Scalars">>},
            cel_expr_pb:message(Provider, <<"fixture.proto3.Scalars">>, <<255>>)
        ),
        ?_assertEqual(
            {error, <<"value out of range for field int32">>},
            eval(<<"fixture.proto3.Scalars{int32: 2147483648}">>, #{})
        ),
        ?_assertEqual(
            {error, <<"field int32 cannot be set to a string">>},
            eval(<<"fixture.proto3.Scalars{int32: 'x'}">>, #{})
        ),
        ?_assertEqual(
            {error, <<"no such field: nope">>},
            eval(<<"fixture.proto3.Scalars{nope: 1}">>, #{})
        )
    ].

options_test() ->
    %% Options are kept encoded: [packed = true] is FieldOptions field 2.
    {ok, #{fields := Fields}} = cel_expr_pb_descriptor:message(
        cel_expr_pb:pool(provider()), <<"fixture.proto2.Defaults">>
    ),
    [Packed] = [F || #{name := <<"packed">>} = F <- Fields],
    ?assertEqual(<<16, 1>>, maps:get(options, Packed)).

%%% Copies

provider_copy_test() ->
    %% The descriptors are kept once per descriptor set, which the provider
    %% names, so a program that reads messages is small to copy.
    ?assertEqual(provider(), provider()),
    ?assert(byte_size(term_to_binary(provider())) < 100),
    {ok, Program} = cel_expr:compile(
        <<"has(m.optional_int32) && m.int32 > 0 && m.text != ''">>, #{
            provider => provider()
        }
    ),
    ?assert(byte_size(term_to_binary(Program)) < 10_000),
    %% Copied elsewhere, as to another process, it reads the same messages.
    Copy = binary_to_term(term_to_binary(Program)),
    #{<<"m">> := M} = message(<<"fixture.proto3.Scalars">>, <<8, 1, 16, 0, 106, 1, $a>>),
    ?assertEqual({ok, true}, cel_expr:eval(Copy, #{<<"m">> => M})).

%%% Helpers

provider() ->
    Dir = filename:dirname(code:which(?MODULE)),
    {ok, Encoded} = file:read_file(filename:join([Dir, "proto", "fixtures.binpb"])),
    {ok, Provider} = cel_expr_pb:provider(Encoded),
    Provider.

message(Type, Encoded) ->
    {ok, Message} = cel_expr_pb:message(provider(), Type, Encoded),
    #{<<"m">> => Message}.

eval(Source, Activation) ->
    {ok, Program} = cel_expr:compile(Source, #{provider => provider()}),
    cel_expr:eval(Program, Activation).
