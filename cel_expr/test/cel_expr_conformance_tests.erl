%% cel-spec's simple conformance tests (tests/simple/testdata), read from the
%% directory `CEL_SPEC' names: the Nix build and development shell set it
%% to the pinned cel-spec.
%%
%% cel_expr_conformance_failures.eterm lists, with why, the tests that are
%% not run (`{skip, {File, Section, Test}, Reason}': whole files for
%% features cel_expr does not have yet) and the tests that must fail
%% (`{fail, ...}'), where the section or test may be `*'. Every other test
%% must pass, and so must stop being listed when it does, so that the list
%% stays accurate as features land.
-module(cel_expr_conformance_tests).

-include_lib("eunit/include/eunit.hrl").

-export([failures/0, cases/0]).

conformance_test_() ->
    case cases() of
        undefined ->
            ?debugMsg("CEL_SPEC is not set: skipping cel-spec's conformance tests"),
            [];
        Cases ->
            Entries = expected_failures(),
            [
                {title(Key), fun() -> check(Key, Test, Entries) end}
             || {Key, Test} <- Cases,
                listed(skip, Key, Entries) =:= false
            ]
    end.

%% For triage from a shell: every test that fails, with why.
-spec failures() -> [{{binary(), binary(), binary()}, term()}].
failures() ->
    [{Key, Why} || {Key, Test} <- cases(), {fail, Why} <- [run(Test)]].

title({File, Section, Test}) ->
    unicode:characters_to_list([File, $/, Section, $/, Test]).

check(Key, Test, Entries) ->
    case {run(Test), listed(fail, Key, Entries)} of
        {pass, false} -> ok;
        {{fail, Why}, false} -> ?assertEqual(pass, {fail, Why});
        {{fail, _}, {true, _Reason}} -> ok;
        {pass, {true, Reason}} -> ?assertEqual({expected_to_fail, Reason}, passed)
    end.

%%% Cases

cases() ->
    case os:getenv("CEL_SPEC") of
        false ->
            undefined;
        Dir ->
            Files = filelib:wildcard(
                filename:join([Dir, "tests", "simple", "testdata", "*.textproto"])
            ),
            lists:append([file_cases(File) || File <- lists:sort(Files)])
    end.

file_cases(Path) ->
    {ok, Text} = file:read_file(Path),
    File = filename:basename(Path, ".textproto"),
    Parsed = cel_expr_textproto:parse(Text),
    [
        {{list_to_binary(File), text(Section, <<"name">>), text(Test, <<"name">>)}, Test}
     || {message, Section} <- cel_expr_textproto:all(<<"section">>, Parsed),
        {message, Test} <- cel_expr_textproto:all(<<"test">>, Section),
        not flag(Test, <<"check_only">>)
    ].

text(Message, Field) ->
    case cel_expr_textproto:get(Field, Message) of
        {string, S} -> S;
        undefined -> <<>>
    end.

flag(Message, Field) ->
    cel_expr_textproto:get(Field, Message) =:= {word, <<"true">>}.

expected_failures() ->
    Dir = filename:dirname(code:which(?MODULE)),
    {ok, Entries} = file:consult(filename:join(Dir, "cel_expr_conformance_failures.eterm")),
    Entries.

%% Whether a test is listed as skipped or failing, and why.
listed(Kind, {File, Section, Test}, Entries) ->
    case
        [
            Reason
         || {K, {F, S, T}, Reason} <- Entries,
            K =:= Kind,
            F =:= File,
            S =:= '*' orelse S =:= Section,
            T =:= '*' orelse T =:= Test
        ]
    of
        [Reason | _] -> {true, Reason};
        [] -> false
    end.

%%% Running

run(Test) ->
    try
        run_test(Test)
    catch
        throw:{unsupported, What} -> {fail, {unsupported, What}};
        Class:Reason:Stack -> {fail, {crash, Class, Reason, hd(Stack)}}
    end.

run_test(Test) ->
    Parse = #{optional_syntax => true, macros => not flag(Test, <<"disable_macros">>)},
    Env = #{parse => Parse, container => text(Test, <<"container">>)},
    Bindings = maps:from_list([
        binding(Entry)
     || {message, Entry} <- cel_expr_textproto:all(<<"bindings">>, Test)
    ]),
    Result =
        case cel_expr:compile(text(Test, <<"expr">>), Env) of
            {ok, Program} -> cel_expr:eval(Program, Bindings);
            {error, Errors} -> {error, {compile, Errors}}
        end,
    compare(matcher(Test), Result).

binding(Entry) ->
    {string, Name} = cel_expr_textproto:get(<<"key">>, Entry),
    {message, ExprValue} = cel_expr_textproto:get(<<"value">>, Entry),
    case cel_expr_textproto:get(<<"value">>, ExprValue) of
        {message, Value} -> {Name, value(Value)};
        undefined -> {Name, {error, <<"binding error">>}}
    end.

%% What a test expects: a value, any error, or (with no matcher) true.
matcher(Test) ->
    case
        [
            {Kind, V}
         || {Kind, V} <- Test,
            lists:member(Kind, [
                <<"value">>,
                <<"typed_result">>,
                <<"eval_error">>,
                <<"any_eval_errors">>,
                <<"unknown">>,
                <<"any_unknowns">>
            ])
        ]
    of
        [] -> {value, true};
        [{<<"value">>, {message, V}}] -> {value, value(V)};
        [{<<"typed_result">>, {message, R}}] -> typed(R);
        [{Error, _}] when Error =:= <<"eval_error">>; Error =:= <<"any_eval_errors">> -> error;
        [{Unknown, _}] -> throw({unsupported, binary_to_atom(Unknown)})
    end.

typed(Result) ->
    case cel_expr_textproto:get(<<"result">>, Result) of
        {message, V} -> {value, value(V)};
        undefined -> throw({unsupported, typed_result_without_value})
    end.

compare(error, {error, _}) ->
    pass;
compare(error, {ok, Value}) ->
    {fail, {expected_error, Value}};
compare({value, Expected}, {ok, Actual}) ->
    case same(Expected, Actual) of
        true -> pass;
        false -> {fail, {expected, Expected, got, Actual}}
    end;
compare({value, Expected}, {error, Error}) ->
    {fail, {expected, Expected, got_error, Error}}.

%% Values are the same if they are equal and of the same types.
same(A, B) when is_list(A), is_list(B) ->
    length(A) =:= length(B) andalso lists:all(fun({X, Y}) -> same(X, Y) end, lists:zip(A, B));
same(A, B) when is_map(A), is_map(B) ->
    map_size(A) =:= map_size(B) andalso
        lists:all(
            fun({K, V}) -> is_map_key(K, B) andalso same(V, map_get(K, B)) end, maps:to_list(A)
        );
same(A, B) ->
    A =:= B.

%%% Values

%% A `cel.expr.Value' as a CEL value.
value([{<<"null_value">>, _}]) ->
    null;
value([{<<"bool_value">>, {word, B}}]) ->
    binary_to_existing_atom(B);
value([{<<"int64_value">>, {word, N}}]) ->
    binary_to_integer(N);
value([{<<"uint64_value">>, {word, N}}]) ->
    {uint, binary_to_integer(N)};
value([{<<"double_value">>, {word, D}}]) ->
    double(D);
value([{<<"string_value">>, {string, S}}]) ->
    S;
value([{<<"bytes_value">>, {string, B}}]) ->
    {bytes, B};
value([{<<"type_value">>, {string, T}}]) ->
    {type, T};
value([{<<"enum_value">>, {message, E}}]) ->
    binary_to_integer(word(cel_expr_textproto:get(<<"value">>, E, {word, <<"0">>})));
value([{<<"list_value">>, {message, L}}]) ->
    [value(V) || {message, V} <- cel_expr_textproto:all(<<"values">>, L)];
value([{<<"map_value">>, {message, M}}]) ->
    maps:from_list([entry(E) || {message, E} <- cel_expr_textproto:all(<<"entries">>, M)]);
value([{<<"object_value">>, {message, [{Url, {message, Fields}}]}}]) ->
    object(type_name(Url), Fields);
value([]) ->
    throw({unsupported, empty_value});
value(Other) ->
    throw({unsupported, {value, Other}}).

word({word, W}) -> W.

entry(E) ->
    {message, K} = cel_expr_textproto:get(<<"key">>, E),
    {message, V} = cel_expr_textproto:get(<<"value">>, E),
    {value(K), value(V)}.

double(D) ->
    case string:lowercase(D) of
        Inf when Inf =:= <<"inf">>; Inf =:= <<"infinity">> -> infinity;
        Inf when Inf =:= <<"-inf">>; Inf =:= <<"-infinity">> -> '-infinity';
        <<"nan">> -> nan;
        _ -> cel_expr_stdlib:call(<<"double">>, global, [D], #{provider => undefined})
    end.

type_name(Url) ->
    [_, Name] = binary:split(Url, <<"/">>),
    Name.

%% A message of a well-known type as the CEL value it stands for.
object(<<"google.protobuf.Struct">>, Fields) ->
    struct(Fields);
object(<<"google.protobuf.ListValue">>, Fields) ->
    [json(V) || {message, V} <- cel_expr_textproto:all(<<"values">>, Fields)];
object(<<"google.protobuf.Value">>, Fields) ->
    json(Fields);
object(<<"google.protobuf.", Name/binary>> = Type, Fields) ->
    Values = [{F, wkt_field(Name, F, V)} || {F, V} <- Fields],
    case cel_expr_wkt:is_wkt(Type) of
        true -> cel_expr_wkt:new(Type, Values);
        false -> throw({unsupported, {message, Type}})
    end;
object(Type, _Fields) ->
    throw({unsupported, {message, Type}}).

wkt_field(<<"Timestamp">>, _, {word, N}) ->
    binary_to_integer(N);
wkt_field(<<"Duration">>, _, {word, N}) ->
    binary_to_integer(N);
wkt_field(<<"BoolValue">>, _, {word, B}) ->
    binary_to_existing_atom(B);
wkt_field(<<"StringValue">>, _, {string, S}) ->
    S;
wkt_field(<<"BytesValue">>, _, {string, B}) ->
    {bytes, B};
wkt_field(Name, _, {word, D}) when Name =:= <<"DoubleValue">>; Name =:= <<"FloatValue">> ->
    double(D);
wkt_field(Name, _, {word, N}) when Name =:= <<"UInt32Value">>; Name =:= <<"UInt64Value">> ->
    {uint, binary_to_integer(N)};
wkt_field(Name, _, {word, N}) when Name =:= <<"Int32Value">>; Name =:= <<"Int64Value">> ->
    binary_to_integer(N);
wkt_field(Name, F, V) ->
    throw({unsupported, {wkt_field, Name, F, V}}).

json(Fields) ->
    cel_expr_wkt:new(<<"google.protobuf.Value">>, [{F, json_field(F, V)} || {F, V} <- Fields]).

json_field(<<"null_value">>, _) ->
    null;
json_field(<<"number_value">>, {word, D}) ->
    double(D);
json_field(<<"string_value">>, {string, S}) ->
    S;
json_field(<<"bool_value">>, {word, B}) ->
    binary_to_existing_atom(B);
json_field(<<"list_value">>, {message, L}) ->
    [json(V) || {message, V} <- cel_expr_textproto:all(<<"values">>, L)];
json_field(<<"struct_value">>, {message, S}) ->
    struct(S).

struct(S) ->
    lists:foldl(
        fun({message, E}, Acc) -> maps:merge(Acc, json_entry(E)) end,
        #{},
        cel_expr_textproto:all(<<"fields">>, S)
    ).

json_entry(E) ->
    {string, K} = cel_expr_textproto:get(<<"key">>, E),
    {message, V} = cel_expr_textproto:get(<<"value">>, E),
    #{K => json(V)}.
