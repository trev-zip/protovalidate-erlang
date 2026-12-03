-module(protovalidate_native_tests).

-include_lib("eunit/include/eunit.hrl").

%% A predicate holds only for values that the rule's expressions pass:
%% these are the cases where a simpler one would hold for values they fail.
%% The conformance check runs the predicates against the expressions.

code_points_test_() ->
    MinLen = predicate(<<"string">>, <<"min_len">>, {uint, 3}),
    MaxLen = predicate(<<"string">>, <<"max_len">>, {uint, 2}),
    Len = predicate(<<"string">>, <<"len">>, {uint, 2}),
    [
        %% Six bytes, two code points.
        ?_assertNot(MinLen(<<"日本"/utf8>>)),
        ?_assert(MinLen(<<"日本語"/utf8>>)),
        ?_assertNot(MaxLen(<<"日本語"/utf8>>)),
        ?_assert(MaxLen(<<"日本"/utf8>>)),
        ?_assert(Len(<<"日本"/utf8>>)),
        ?_assertNot(MinLen({bytes, <<"abc">>}))
    ].

bounds_test_() ->
    Gt = predicate(<<"double">>, <<"gt">>, 0.0, #{<<"gt">> => 0.0}),
    Range = predicate(<<"int32">>, <<"gte">>, 1, #{<<"gte">> => 1, <<"lt">> => 10}),
    %% gt above lt: values outside (5, 10) pass, which the predicate leaves
    %% to the expressions.
    Exclusive = predicate(<<"int32">>, <<"gt">>, 10, #{<<"gt">> => 10, <<"lt">> => 5}),
    Uint = predicate(<<"uint64">>, <<"lte">>, {uint, 5}, #{<<"lte">> => {uint, 5}}),
    [
        ?_assert(Gt(1.5)),
        ?_assertNot(Gt(0.0)),
        ?_assertNot(Gt(nan)),
        ?_assertNot(Gt(infinity)),
        ?_assert(Range(1)),
        ?_assertNot(Range(10)),
        ?_assertNot(Exclusive(0)),
        ?_assertNot(Exclusive(20)),
        ?_assert(Uint({uint, 5})),
        ?_assertNot(Uint({uint, 6})),
        ?_assertEqual(
            undefined, predicate(<<"double">>, <<"gt">>, infinity, #{<<"gt">> => infinity})
        )
    ].

numeric_lists_test_() ->
    NotIn = predicate(<<"double">>, <<"not_in">>, [0.0]),
    In = predicate(<<"double">>, <<"in">>, [0.0]),
    Finite = predicate(<<"float">>, <<"finite">>, true),
    [
        %% CEL takes -0.0 and 0.0 as equal.
        ?_assertNot(NotIn(-0.0)),
        ?_assert(In(-0.0)),
        ?_assertNot(NotIn(nan)),
        ?_assert(Finite(1.0)),
        ?_assertNot(Finite('-infinity'))
    ].

strings_test_() ->
    Uuid = predicate(<<"string">>, <<"uuid">>, true),
    Email = predicate(<<"string">>, <<"email">>, true),
    Contains = predicate(<<"string">>, <<"contains">>, <<>>),
    Suffix = predicate(<<"string">>, <<"suffix">>, <<"bc">>),
    [
        ?_assert(Uuid(<<"d9428888-122b-11e1-b85c-61cd3cbb3210">>)),
        ?_assertNot(Uuid(<<"d9428888-122b-11e1-b85c-61cd3cbb321">>)),
        ?_assertNot(Uuid(<<"g9428888-122b-11e1-b85c-61cd3cbb3210">>)),
        ?_assertNot(Uuid(<<>>)),
        ?_assert(Email(<<"a@b.co">>)),
        %% An empty value fails `string.email_empty'.
        ?_assertNot(Email(<<>>)),
        ?_assert(Contains(<<>>)),
        ?_assert(Suffix(<<"abc">>)),
        ?_assertNot(Suffix(<<"c">>)),
        %% Every value contains the empty string.
        ?_assertEqual(undefined, predicate(<<"string">>, <<"not_contains">>, <<>>))
    ].

pattern_test_() ->
    Slug = predicate(<<"string">>, <<"pattern">>, <<"^[a-z0-9]+(-[a-z0-9]+)*$">>),
    [
        ?_assert(Slug(<<"hello-world-42">>)),
        ?_assertNot(Slug(<<"Hello World">>)),
        ?_assertNot(Slug({bytes, <<"hello">>})),
        %% A pattern that does not compile is left to the expressions.
        ?_assertEqual(undefined, predicate(<<"string">>, <<"pattern">>, <<"(">>)),
        %% So is a match that re gives up on.
        ?_assertNot(
            (predicate(<<"string">>, <<"pattern">>, <<"^(\\w+\\s?)*$">>))(
                <<(binary:copy(<<"a">>, 40))/binary, "!">>
            )
        )
    ].

formats_test_() ->
    Format = fun(Rule) -> predicate(<<"string">>, Rule, true) end,
    [
        ?_assert((Format(<<"hostname">>))(<<"example.com">>)),
        ?_assertNot((Format(<<"hostname">>))(<<>>)),
        ?_assert((Format(<<"ipv4">>))(<<"192.168.0.1">>)),
        ?_assertNot((Format(<<"ipv4">>))(<<"::1">>)),
        ?_assert((Format(<<"address">>))(<<"::1">>)),
        ?_assert((Format(<<"ipv4_prefix">>))(<<"10.0.0.0/8">>)),
        ?_assertNot((Format(<<"ipv4_prefix">>))(<<"10.0.0.1/8">>)),
        ?_assert((Format(<<"uri">>))(<<"https://example.com/a?b#c">>)),
        %% Its expressions take an empty value as a reference.
        ?_assert((Format(<<"uri_ref">>))(<<>>)),
        ?_assert((Format(<<"host_and_port">>))(<<"example.com:443">>)),
        ?_assertNot((Format(<<"host_and_port">>))(<<"example.com">>)),
        ?_assert((Format(<<"tuuid">>))(<<"d9428888122b11e1b85c61cd3cbb3210">>)),
        ?_assert((Format(<<"ulid">>))(<<"01ARZ3NDEKTSV4RRFFQ69G5FAV">>)),
        ?_assertNot((Format(<<"ulid">>))(<<"81ARZ3NDEKTSV4RRFFQ69G5FAV">>)),
        ?_assertNot((Format(<<"ulid">>))(<<"01ARZ3NDEKTSV4RRFFQ69G5FAI">>)),
        ?_assert((Format(<<"protobuf_fqn">>))(<<"buf.validate.FieldRules">>)),
        ?_assertNot((Format(<<"protobuf_fqn">>))(<<"buf..validate">>)),
        ?_assert((Format(<<"protobuf_dot_fqn">>))(<<".buf.validate">>)),
        ?_assertNot((Format(<<"protobuf_dot_fqn">>))(<<"buf.validate">>))
    ].

exact_test_() ->
    Native = fun(Rule, Id) ->
        protovalidate_native:native(<<"string">>, Rule, true, fun(_) -> undefined end, re, Id)
    end,
    Hostname = Native(<<"hostname">>, <<"string.hostname">>),
    HostnameEmpty = Native(<<"hostname">>, <<"string.hostname_empty">>),
    UriRef = Native(<<"uri_ref">>, <<"string.uri_ref">>),
    MinLen = protovalidate_native:native(
        <<"string">>, <<"min_len">>, {uint, 2}, fun(_) -> undefined end, re, <<"string.min_len">>
    ),
    [
        ?_assertEqual(pass, Hostname(<<"example.com">>)),
        %% An empty value is HostnameEmpty's to fail.
        ?_assertEqual(pass, Hostname(<<>>)),
        ?_assertEqual(fail, Hostname(<<"-bad-">>)),
        ?_assertEqual(unknown, Hostname(null)),
        ?_assertEqual(fail, HostnameEmpty(<<>>)),
        ?_assertEqual(pass, HostnameEmpty(<<"x">>)),
        ?_assertEqual(pass, UriRef(<<>>)),
        ?_assertEqual(fail, UriRef(<<"%">>)),
        %% The other rules' checks tell passes only.
        ?_assertEqual(pass, MinLen(<<"ab">>)),
        ?_assertEqual(unknown, MinLen(<<"a">>))
    ].

unique_test_() ->
    Unique = predicate(<<"repeated">>, <<"unique">>, true),
    [
        ?_assert(Unique([1, 2, 3])),
        ?_assertNot(Unique([0.0, -0.0])),
        ?_assertNot(Unique([<<"a">>, <<"a">>])),
        %% Equal messages may be encoded differently.
        ?_assertNot(Unique([{message, <<"T">>, a}, {message, <<"T">>, b}]))
    ].

predicate(Set, Rule, Value) ->
    predicate(Set, Rule, Value, #{}).

predicate(Set, Rule, Value, Others) ->
    protovalidate_native:predicate(
        Set, Rule, Value, fun(Name) -> maps:get(Name, Others, undefined) end, re
    ).
