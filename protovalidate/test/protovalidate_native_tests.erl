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
    protovalidate_native:predicate(Set, Rule, Value, fun(Name) ->
        maps:get(Name, Others, undefined)
    end).
