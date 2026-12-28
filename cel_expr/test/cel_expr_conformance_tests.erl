%% CEL's simple conformance tests (cel-conformance's tests/simple/testdata),
%% read from the directory `CEL_CONFORMANCE' names, with the messages of its
%% conformance protos from the FileDescriptorSet `CEL_CONFORMANCE_DESCRIPTORS'
%% names: the Nix build and development shell set both.
%%
%% cel_expr_conformance_failures.eterm lists, with why, the tests that are
%% not run (`{skip, {File, Section, Test}, Reason}': whole files for
%% features cel_expr does not have yet) and the tests that must fail
%% (`{fail, ...}'), where the section or test may be `*'. Every other test
%% must pass, and so must stop being listed when it does, so that the list
%% stays accurate as features land.
%%
%% `matches' runs on the regular expression backend `CEL_EXPR_REGEX' names:
%% `re', or `re2' with the re2 package on the code path (`ERL_LIBS'), which
%% the list holds for too.
-module(cel_expr_conformance_tests).

-include_lib("eunit/include/eunit.hrl").

-export([failures/0, cases/0]).

conformance_test_() ->
    case cases() of
        undefined ->
            ?debugMsg(
                "CEL_CONFORMANCE or CEL_CONFORMANCE_DESCRIPTORS is not set: skipping CEL's conformance tests"
            ),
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
    case {os:getenv("CEL_CONFORMANCE"), os:getenv("CEL_CONFORMANCE_DESCRIPTORS")} of
        {Dir, Descriptors} when Dir =:= false; Descriptors =:= false ->
            undefined;
        {Dir, _} ->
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
        {message, Test} <- cel_expr_textproto:all(<<"test">>, Section)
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

%% Runs a test: checked with its declarations (`type_env') unless it
%% disables checking, which may be all it does (`check_only'), then
%% evaluated with its bindings.
run_test(Test) ->
    Extensions = [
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
    ],
    Parse = #{
        optional_syntax => true,
        macros => not flag(Test, <<"disable_macros">>),
        extensions => Extensions
    },
    Env0 = #{
        parse => Parse,
        container => text(Test, <<"container">>),
        provider => provider(),
        extensions => Extensions,
        regex => regex_backend()
    },
    Env =
        case flag(Test, <<"disable_check">>) of
            true -> Env0;
            false -> maps:merge(Env0, declarations(Test))
        end,
    Matcher = matcher(Test),
    case cel_expr:parse(text(Test, <<"expr">>), Parse) of
        {error, Errors} ->
            compare(Matcher, {error, {parse, Errors}});
        {ok, Ast} ->
            Checked =
                case Env of
                    #{variables := _} -> cel_expr:check(Ast, Env);
                    _ -> unchecked
                end,
            case {Checked, flag(Test, <<"check_only">>)} of
                {{error, Errors}, _} ->
                    compare(Matcher, {error, {check, Errors}});
                {_, true} ->
                    compare_type(Matcher, Checked);
                _ ->
                    Bindings = maps:from_list([
                        binding(Entry)
                     || {message, Entry} <- cel_expr_textproto:all(<<"bindings">>, Test)
                    ]),
                    Program = cel_expr_eval:plan(Ast, Env),
                    case compare(Matcher, cel_expr:eval(Program, Bindings)) of
                        pass -> compare_type(Matcher, Checked);
                        Fail -> Fail
                    end
            end
    end.

%% What runs `matches': `re', unless `CEL_EXPR_REGEX' says `re2'.
regex_backend() ->
    case os:getenv("CEL_EXPR_REGEX") of
        "re2" -> re2;
        _ -> re
    end.

%% The variables and functions a test declares.
declarations(Test) ->
    Decls = [D || {message, D} <- cel_expr_textproto:all(<<"type_env">>, Test)],
    Variables = maps:from_list([
        {text(D, <<"name">>), type(T)}
     || D <- Decls,
        {message, Ident} <- [cel_expr_textproto:get(<<"ident">>, D)],
        {message, T} <- [cel_expr_textproto:get(<<"type">>, Ident)]
    ]),
    Functions = lists:foldl(
        fun({Key, Signature}, Acc) ->
            maps:update_with(Key, fun(Ss) -> Ss ++ [Signature] end, [Signature], Acc)
        end,
        #{},
        [
            overload(text(D, <<"name">>), O)
         || D <- Decls,
            {message, F} <- [cel_expr_textproto:get(<<"function">>, D)],
            {message, O} <- cel_expr_textproto:all(<<"overloads">>, F)
        ]
    ),
    #{variables => Variables, function_types => Functions}.

overload(Name, O) ->
    Style =
        case flag(O, <<"is_instance_function">>) of
            true -> receiver;
            false -> global
        end,
    Params = [type(P) || {message, P} <- cel_expr_textproto:all(<<"params">>, O)],
    Result =
        case cel_expr_textproto:get(<<"result_type">>, O) of
            {message, R} -> type(R);
            undefined -> dyn
        end,
    {{Name, Style}, {Params, Result}}.

%% A cel.expr.Type as a type.
type([{<<"primitive">>, {word, P}}]) ->
    primitive(P);
type([{<<"wrapper">>, {word, P}}]) ->
    {wrapper, primitive(P)};
type([{<<"well_known">>, {word, <<"ANY">>}}]) ->
    any;
type([{<<"well_known">>, {word, <<"TIMESTAMP">>}}]) ->
    timestamp;
type([{<<"well_known">>, {word, <<"DURATION">>}}]) ->
    duration;
type([{<<"list_type">>, {message, L}}]) ->
    {list, sub_type(<<"elem_type">>, L)};
type([{<<"map_type">>, {message, M}}]) ->
    {map, sub_type(<<"key_type">>, M), sub_type(<<"value_type">>, M)};
type([{<<"message_type">>, {string, Name}}]) ->
    case cel_expr_decls:wkt_type(Name) of
        {ok, T} -> T;
        error -> {message, Name}
    end;
type([{<<"type_param">>, {string, Name}}]) ->
    {param, Name};
type([{<<"type">>, {message, []}}]) ->
    type;
type([{<<"type">>, {message, T}}]) ->
    {type, type(T)};
type([{<<"null">>, _}]) ->
    null_type;
type([{<<"dyn">>, _}]) ->
    dyn;
type([{<<"error">>, _}]) ->
    error;
type([{<<"abstract_type">>, {message, A}}]) ->
    {opaque, text(A, <<"name">>), [
        type(P)
     || {message, P} <- cel_expr_textproto:all(<<"parameter_types">>, A)
    ]};
type(Other) ->
    throw({unsupported, {type, Other}}).

sub_type(Field, Message) ->
    {message, T} = cel_expr_textproto:get(Field, Message),
    type(T).

primitive(<<"BOOL">>) -> bool;
primitive(<<"INT64">>) -> int;
primitive(<<"UINT64">>) -> uint;
primitive(<<"DOUBLE">>) -> double;
primitive(<<"STRING">>) -> string;
primitive(<<"BYTES">>) -> bytes.

%% A typed result's deduced type against the checker's.
compare_type({typed, _Value, Expected}, {ok, #{output := Actual}}) ->
    case Expected =:= Actual of
        true -> pass;
        false -> {fail, {expected_type, Expected, got_type, Actual}}
    end;
compare_type({typed, _Value, _Expected}, unchecked) ->
    {fail, typed_result_unchecked};
compare_type(_Matcher, _Checked) ->
    pass.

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
        [{<<"typed_result">>, {message, R}}] -> typed(R, Test);
        [{Error, _}] when Error =:= <<"eval_error">>; Error =:= <<"any_eval_errors">> -> error;
        [{Unknown, _}] -> throw({unsupported, binary_to_atom(Unknown)})
    end.

%% A typed result: its value, if the test evaluates, and its type.
typed(Result, Test) ->
    {message, Type} = cel_expr_textproto:get(<<"deduced_type">>, Result),
    Value =
        case {cel_expr_textproto:get(<<"result">>, Result), flag(Test, <<"check_only">>)} of
            {{message, V}, _} -> value(V);
            {undefined, true} -> undefined;
            {undefined, false} -> throw({unsupported, typed_result_without_value})
        end,
    {typed, Value, type(Type)}.

compare({typed, Value, _Type}, Result) ->
    compare({value, Value}, Result);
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
same({message, Type, _} = A, {message, Type, _} = B) ->
    cel_expr_value:equal(A, B, provider());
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
object(<<"google.protobuf.Any">>, [{Url, {message, Fields}}]) ->
    object(type_name(Url), Fields);
object(<<"google.protobuf.", Name/binary>> = Type, Fields) ->
    case cel_expr_wkt:is_wkt(Type) of
        true -> cel_expr_wkt:new(Type, [{F, wkt_field(Name, F, V)} || {F, V} <- Fields]);
        false -> message(Type, Fields)
    end;
object(Type, Fields) ->
    message(Type, Fields).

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

%%% Messages

%% The conformance protos' provider, read once.
provider() ->
    case persistent_term:get(?MODULE, undefined) of
        undefined ->
            {ok, Encoded} = file:read_file(os:getenv("CEL_CONFORMANCE_DESCRIPTORS")),
            {ok, Provider} = cel_expr_pb:provider(Encoded),
            persistent_term:put(?MODULE, Provider),
            Provider;
        Provider ->
            Provider
    end.

%% A message in the text format as a value, made as an expression makes
%% one: each field's value as a CEL value, then the provider's message.
message(Type, Fields) ->
    {cel_expr_pb, State} = Provider = provider(),
    Pool = cel_expr_pb:pool(Provider),
    Desc =
        case cel_expr_pb_descriptor:message(Pool, Type) of
            {ok, D} -> D;
            error -> throw({unsupported, {message, Type}})
        end,
    Named = [{field(Desc, Name), V} || {Name, V} <- Fields],
    Grouped = lists:foldl(
        fun({F, V}, Acc) -> maps:update_with(F, fun(Vs) -> Vs ++ [V] end, [V], Acc) end,
        #{},
        Named
    ),
    Values = [{maps:get(name, F), field_value(F, Vs)} || F := Vs <- Grouped],
    case cel_expr_pb:new_message(State, Type, Values) of
        {ok, Message} -> Message;
        {error, Error} -> throw({unsupported, {message, Type, Error}})
    end.

%% A field by name: an extension's by its full name (in brackets in the
%% text format, which the reader drops), and a group's by its type's name.
field(#{name := Type} = Desc, Name) ->
    Pool = cel_expr_pb:pool(provider()),
    Extensions = [
        X#{name => Name}
     || #{full_name := N} = X <- cel_expr_pb_descriptor:extensions(Pool, Type), N =:= Name
    ],
    Lower = string:lowercase(Name),
    Groups = [F || F <- maps:get(fields, Desc), maps:get(name, F) =:= Lower],
    case {cel_expr_pb_descriptor:field(Desc, Name), Extensions, Groups} of
        {{ok, F}, _, _} -> F;
        {error, [X], _} -> X;
        {error, [], [F]} -> F;
        _ -> throw({unsupported, {field, Name}})
    end.

field_value(#{type := {map, Key, Value}}, Entries) ->
    maps:from_list([
        {
            element_value(Key, cel_expr_textproto:get(<<"key">>, E)),
            element_value(Value, cel_expr_textproto:get(<<"value">>, E))
        }
     || {message, E} <- Entries
    ]);
field_value(#{cardinality := repeated} = F, Values) ->
    [element_value(F, V) || V <- Values];
field_value(F, Values) ->
    element_value(F, lists:last(Values)).

element_value(#{type := {message, Type}}, {message, Fields}) ->
    object(Type, Fields);
element_value(#{type := {message, Type}}, undefined) ->
    object(Type, []);
element_value(#{type := {enum, Name}}, {word, W}) ->
    Pool = cel_expr_pb:pool(provider()),
    {ok, #{by_name := ByName}} = cel_expr_pb_descriptor:enum(Pool, Name),
    case maps:find(W, ByName) of
        {ok, N} -> N;
        error -> binary_to_integer(W)
    end;
element_value(#{type := Type}, Value) ->
    scalar(Type, Value).

scalar(T, {word, W}) when T =:= double; T =:= float -> double(W);
scalar(T, {word, W}) when T =:= uint32; T =:= uint64; T =:= fixed32; T =:= fixed64 ->
    {uint, binary_to_integer(W)};
scalar(bool, {word, W}) ->
    W =:= <<"true">> orelse W =:= <<"1">>;
scalar(string, {string, S}) ->
    S;
scalar(bytes, {string, B}) ->
    {bytes, B};
scalar(_Int, {word, W}) ->
    binary_to_integer(W);
scalar(T, V) ->
    throw({unsupported, {scalar, T, V}}).
