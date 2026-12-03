%% @doc protovalidate (https://protovalidate.com) for Erlang, Elixir and
%% Gleam: checks protobuf messages against the `buf.validate' rules of
%% their descriptors, and reports the rules they break.
%%
%% Messages are checked in their encoded form, described by a
%% `FileDescriptorSet' that includes `buf/validate/validate.proto' (`protoc
%% --include_imports --descriptor_set_out', or `buf build -o'), so any
%% protobuf library's messages can be checked. A message type's rules are
%% compiled once, and checking a message decodes only the fields its rules
%% read. Compiled rules are small terms, which can be kept in
%% `persistent_term' or ETS, or sent to the processes that check messages:
%% the descriptors they read are kept once per descriptor set (see
%% {@link cel_expr_pb}).
%%
%% ```
%% {ok, Validator} = protovalidate:new(DescriptorSet),
%% {ok, Compiled} = protovalidate:compile(Validator, <<"example.v1.User">>),
%% ok = protovalidate:validate(Compiled, Encoded),
%% {error, {validation, [#{rule_id := <<"string.min_len">>}]}} = protovalidate:validate(Compiled, Bad).
%% '''
%%
%% Violations are the maps gpb decodes `buf.validate.Violation' into (see
%% {@link protovalidate_violations}). Rules that cannot be compiled, such as
%% a CEL expression that does not parse, fail the messages that reach them
%% with `{compilation, Message}'; expressions that fail to evaluate fail
%% them with `{runtime, Message}'.
%%
%% `string.pattern' rules, and rules' `matches' calls, run on OTP's `re' by
%% default, which refuses patterns it would run with another meaning than
%% RE2's and fails matches that backtrack too far. As patterns often match
%% what a peer sends, `protovalidate:new(DescriptorSet, #{regex => re2})'
%% runs them on RE2 itself, in time linear in the subject, through the NIF
%% of the re2 package (https://hex.pm/packages/re2), which an application
%% that wants it depends on (see {@link cel_expr}).
-module(protovalidate).

-export([new/1, new/2, compile/2, has_rules/1, validate/2, validate/3]).

-export_type([validator/0, compiled/0, error/0, options/0]).

-opaque validator() :: #{
    provider := cel_expr_provider:provider(), regex := cel_expr_stdlib:regex_backend()
}.

%% `regex' is what runs `matches', `re' unless it says `re2'.
-type options() :: #{regex => cel_expr_stdlib:regex_backend()}.

-opaque compiled() :: #{
    type := binary(),
    plans := protovalidate_compiler:plans(),
    provider := cel_expr_provider:provider()
}.

%% The plan of a type with nothing to check, whose messages need not be
%% decoded. The compiler leaves out nested types that have nothing to check,
%% however deep, so a type's plan is this exactly when it has no rules.
-define(NOTHING, #{error => undefined, cel => [], oneofs => [], fields => []}).

-type error() ::
    {validation, [protovalidate_violations:violation()]}
    | {compilation, binary()}
    | {runtime, binary()}.

%% @equiv new(Source, #{})
-spec new(binary() | cel_expr_provider:provider()) -> {ok, validator()} | {error, binary()}.
new(Source) ->
    new(Source, #{}).

%% @doc A validator of the types in an encoded `FileDescriptorSet', or of
%% a {@link cel_expr_pb} provider's. A `regex' backend that cannot be
%% used, such as `re2' without the re2 package, is an error.
-spec new(binary() | cel_expr_provider:provider(), options()) ->
    {ok, validator()} | {error, binary()}.
new(Source, Options) ->
    Regex = maps:get(regex, Options, re),
    case cel_expr_stdlib:regex_backend(Regex) of
        ok ->
            case provider(Source) of
                {ok, Provider} -> {ok, #{provider => Provider, regex => Regex}};
                {error, _} = Error -> Error
            end;
        {error, _} = Error ->
            Error
    end.

provider({cel_expr_pb, _} = Provider) ->
    {ok, Provider};
provider(DescriptorSet) when is_binary(DescriptorSet) ->
    cel_expr_pb:provider(DescriptorSet).

%% @doc Compiles the rules of the message type `Type' and of the types it
%% contains.
-spec compile(validator(), binary()) -> {ok, compiled()} | {error, binary()}.
compile(#{provider := Provider, regex := Regex}, Type) ->
    case protovalidate_compiler:compile(Provider, Type, #{regex => Regex}) of
        {ok, Plans} -> {ok, #{type => Type, plans => Plans, provider => Provider}};
        {error, _} = Error -> Error
    end.

%% @doc Whether a compiled type has any rules to check, its own or those
%% of the types it contains. Without any, {@link validate/2} passes every
%% message without decoding it, so a caller can skip checking the type's
%% messages altogether. A rule that cannot be compiled is a rule to check,
%% as it fails the messages that reach it.
-spec has_rules(compiled()) -> boolean().
has_rules(#{type := Type, plans := Plans}) ->
    map_get(Type, Plans) =/= ?NOTHING.

%% @doc Checks an encoded message of a compiled type.
-spec validate(compiled(), binary()) -> ok | {error, error()}.
validate(#{type := Type, plans := Plans}, _Encoded) when map_get(Type, Plans) =:= ?NOTHING ->
    ok;
validate(#{type := Type, plans := Plans, provider := Provider}, Encoded) ->
    case cel_expr_pb:message(Provider, Type, Encoded) of
        {ok, Message} ->
            Ctx = #{
                plans => Plans,
                provider => Provider,
                pool => cel_expr_pb:pool(Provider),
                now => {timestamp, os:system_time(nanosecond)}
            },
            try eval_message(Type, Message, Ctx, []) of
                [] -> ok;
                Violations -> {error, {validation, lists:reverse([finish(V) || V <- Violations])}}
            catch
                throw:{?MODULE, Error} -> {error, Error}
            end;
        {error, Message} ->
            {error, {runtime, Message}}
    end.

%% @doc Checks an encoded message of the type `Type', compiling its rules
%% first. To check many messages, compile once with {@link compile/2}.
-spec validate(validator(), binary(), binary()) -> ok | {error, error() | binary()}.
validate(Validator, Type, Encoded) ->
    case compile(Validator, Type) of
        {ok, Compiled} -> validate(Compiled, Encoded);
        {error, Message} -> {error, {compilation, Message}}
    end.

%%% Messages

%% The evaluation adds each violation it finds to the head of a list, `Acc',
%% so that a valid message builds no lists; nested values' violations,
%% which their field paths and rule prefixes rewrite, are found in a list
%% of their own.

eval_message(Type, Message, #{plans := Plans} = Ctx, Acc) ->
    case maps:get(Type, Plans) of
        #{error := Error} when Error =/= undefined ->
            throw({?MODULE, {compilation, Error}});
        #{cel := Cel, oneofs := Oneofs, fields := Fields} ->
            Acc1 = programs(Cel, Message, undefined, [], Ctx, Acc),
            Acc2 = oneofs(Oneofs, Message, Ctx, Acc1),
            fields(Fields, Message, Ctx, Acc2)
    end.

oneofs([], _Message, _Ctx, Acc) ->
    Acc;
oneofs([Oneof | Rest], Message, Ctx, Acc) ->
    oneofs(Rest, Message, Ctx, oneof(Oneof, Message, Ctx, Acc)).

fields([], _Message, _Ctx, Acc) ->
    Acc;
fields([Field | Rest], Message, Ctx, Acc) ->
    fields(Rest, Message, Ctx, field(Field, Message, Ctx, Acc)).

oneof({message_oneof, Names, Required}, Message, Ctx, Acc) ->
    Set = length([N || N <- Names, has(Message, N, Ctx)]),
    if
        Set > 1 ->
            Fields = lists:join(<<", ">>, Names),
            [
                #{
                    rule_id => <<"message.oneof">>,
                    message => iolist_to_binary([<<"only one of ">>, Fields, <<" can be set">>])
                }
                | Acc
            ];
        Required, Set =/= 1 ->
            Fields = lists:join(<<", ">>, Names),
            [
                #{
                    rule_id => <<"message.oneof">>,
                    message => iolist_to_binary([<<"one of ">>, Fields, <<" must be set">>])
                }
                | Acc
            ];
        true ->
            Acc
    end;
oneof({oneof, Name, Members}, Message, Ctx, Acc) ->
    case lists:any(fun(M) -> has(Message, M, Ctx) end, Members) of
        true ->
            Acc;
        false ->
            [
                #{
                    field => [#{field_name => Name}],
                    rule_id => <<"required">>,
                    message => <<"exactly one field is required in oneof">>
                }
                | Acc
            ]
    end.

field(#{error := Error}, _Message, _Ctx, _Acc) when Error =/= undefined ->
    throw({?MODULE, {compilation, Error}});
field(Plan, Message, Ctx, Acc) ->
    {Has, Value} = read(Plan, Message, Ctx),
    #{required := Required, has_presence := HasPresence, ignore := Ignore} = Plan,
    if
        Required, not Has ->
            [
                #{
                    field => [maps:get(element, Plan)],
                    rule => maps:get(required_path, Plan),
                    rule_id => <<"required">>,
                    message => <<"value is required">>
                }
                | Acc
            ];
        not Has, HasPresence orelse Ignore =:= 1 ->
            Acc;
        true ->
            value(maps:get(value, Plan), Value, Ctx, Acc)
    end.

has({message, Type, Raw}, Name, #{provider := Provider}) ->
    cel_expr_provider:has_field(Provider, Type, Raw, Name).

%% Whether a message has a field, and the field's value: an Any's kept
%% encoded, as its rules read its type URL, singular (`null' when unset) or
%% repeated.
read(#{any := true, name := Name} = Plan, Message, Ctx) ->
    {has(Message, Name, Ctx), any_value(Plan, Message)};
read(#{descriptor := Descriptor}, Message, #{pool := Pool}) ->
    try
        cel_expr_pb:read_field(Pool, Descriptor, Message)
    catch
        throw:{cel_expr_error, Error} -> runtime_error(Error)
    end.

any_value(#{element := #{field_number := N}, has_presence := Singular}, Message) ->
    Raws = maps:get(N, cel_expr_pb:wire_index(Message), []),
    Payloads = [B || {bytes, B} <- Raws],
    length(Payloads) =:= length(Raws) orelse runtime_error(<<"malformed google.protobuf.Any">>),
    case {Singular, Payloads} of
        {true, []} -> null;
        {true, _} -> {any_raw, iolist_to_binary(Payloads)};
        {false, _} -> [{any_raw, P} || P <- Payloads]
    end.

%%% Values

value(#{ignore_empty := true, zero := Zero} = Plan, Value, #{provider := Provider} = Ctx, Acc) ->
    case cel_expr_value:equal(cel_value(Value, Ctx), Zero, Provider) of
        true -> Acc;
        false -> value(Plan#{ignore_empty := false}, Value, Ctx, Acc)
    end;
value(#{rules := Rules, nested := Nested}, Value, Ctx, Acc) ->
    evals(Nested, Value, Ctx, evals(Rules, Value, Ctx, Acc)).

evals([], _Value, _Ctx, Acc) ->
    Acc;
evals([Eval | Rest], Value, Ctx, Acc) ->
    evals(Rest, Value, Ctx, eval(Eval, Value, Ctx, Acc)).

eval({programs, Element, Prefix, Programs}, Value, Ctx, Acc) ->
    programs(Programs, cel_value(Value, Ctx), Element, Prefix, Ctx, Acc);
eval({embedded, Element, Type}, {message, Type, _} = Message, Ctx, Acc) ->
    nested(eval_message(Type, Message, Ctx, []), Element, [], Acc);
eval({embedded, _Element, _Type}, _Value, _Ctx, Acc) ->
    Acc;
eval({defined_enum, Element, Path, Numbers}, Value, _Ctx, Acc) ->
    case lists:member(Value, Numbers) of
        true ->
            Acc;
        false ->
            [
                violation(
                    Element,
                    Path,
                    <<"enum.defined_only">>,
                    <<"value must be one of the defined enum values">>
                )
                | Acc
            ]
    end;
eval({any, Element, Prefix, {InPath, In}, {NotInPath, NotIn}}, {any_raw, Bin}, _Ctx, Acc0) ->
    Url = type_url(Bin),
    Acc1 =
        case In =/= [] andalso not lists:member(Url, In) of
            true ->
                [
                    violation(
                        Element,
                        Prefix ++ InPath,
                        <<"any.in">>,
                        <<"type URL must be in the allow list">>
                    )
                    | Acc0
                ];
            false ->
                Acc0
        end,
    case lists:member(Url, NotIn) of
        true ->
            [
                violation(
                    Element,
                    Prefix ++ NotInPath,
                    <<"any.not_in">>,
                    <<"type URL must not be in the block list">>
                )
                | Acc1
            ];
        false ->
            Acc1
    end;
eval({any, _Element, _Prefix, _In, _NotIn}, _Value, _Ctx, Acc) ->
    Acc;
eval({items, Element, Prefix, ItemPlan}, List, Ctx, Acc) when is_list(List) ->
    items(List, 0, Element, Prefix, ItemPlan, Ctx, Acc);
eval({pairs, Element, Prefix, Types, KeyPlan, ValuePlan}, Map, Ctx, Acc) when is_map(Map) ->
    %% In key order, as a runtime error is the first one met.
    maps:fold(
        fun(K, V, A) ->
            case {value(KeyPlan, K, Ctx, []), value(ValuePlan, V, Ctx, [])} of
                {[], []} ->
                    A;
                {Keyed, Valued} ->
                    {KeyType, ValueType} = Types,
                    At = (subscripted(Element, key_subscript(K)))#{
                        key_type => KeyType, value_type => ValueType
                    },
                    nested(Valued ++ [KV#{for_key => true} || KV <- Keyed], At, Prefix, A)
            end
        end,
        Acc,
        maps:iterator(Map, ordered)
    ).

items([], _I, _Element, _Prefix, _ItemPlan, _Ctx, Acc) ->
    Acc;
items([Item | Rest], I, Element, Prefix, ItemPlan, Ctx, Acc) ->
    Acc1 =
        case value(ItemPlan, Item, Ctx, []) of
            [] -> Acc;
            Violations -> nested(Violations, subscripted(Element, {index, I}), Prefix, Acc)
        end,
    items(Rest, I + 1, Element, Prefix, ItemPlan, Ctx, Acc1).

%% A nested value's violations, newest first, added to `Acc' with their
%% field paths starting at `Element' and their rule paths at `Prefix'.
nested([], _Element, _Prefix, Acc) ->
    Acc;
nested(Violations, Element, Prefix, Acc) ->
    with_rule_prefix(Prefix, in_field(Element, Violations)) ++ Acc.

subscripted(Element, Subscript) -> Element#{subscript => Subscript}.

key_subscript(K) when is_boolean(K) -> {bool_key, K};
key_subscript(K) when is_integer(K) -> {int_key, K};
key_subscript({uint, K}) -> {uint_key, K};
key_subscript(K) when is_binary(K) -> {string_key, K}.

%% An Any's type URL, its field 1.
type_url(Bin) ->
    case cel_expr_pb_wire:index(Bin) of
        {ok, Index} ->
            case [U || {bytes, U} <- maps:get(1, Index, [])] of
                [] -> <<>>;
                Urls -> lists:last(Urls)
            end;
        error ->
            runtime_error(<<"malformed google.protobuf.Any">>)
    end.

%% A value as CEL sees it: an Any unpacked.
cel_value({any_raw, Bin}, #{provider := Provider}) ->
    case cel_expr_pb:message(Provider, <<"google.protobuf.Any">>, Bin) of
        {ok, Value} -> Value;
        {error, Error} -> runtime_error(Error)
    end;
cel_value([{any_raw, _} | _] = List, Ctx) ->
    %% A repeated field's values are all Anys or none are.
    [cel_value(V, Ctx) || V <- List];
cel_value(Value, _Ctx) ->
    Value.

%%% Programs

%% The violations of CEL programs with `this' bound to `This', added to
%% `Acc': a program fails with `false', or a non-empty string as its
%% message.
programs([], _This, _Element, _Prefix, _Ctx, Acc) ->
    Acc;
programs([P | Rest], This, Element, Prefix, Ctx, Acc) ->
    programs(Rest, This, Element, Prefix, Ctx, program(P, This, Element, Prefix, Ctx, Acc)).

%% A program whose native check tells passes or fails without running.
program(#{native := Native} = P, This, Element, Prefix, Ctx, Acc) when Native =/= undefined ->
    case Native(This) of
        pass ->
            Acc;
        fail when map_get(message, P) =/= <<>> ->
            #{id := Id, path := Path, message := Message} = P,
            [violation(Element, Prefix ++ Path, Id, Message) | Acc];
        _ ->
            run(P, This, Element, Prefix, Ctx, Acc)
    end;
program(P, This, Element, Prefix, Ctx, Acc) ->
    run(P, This, Element, Prefix, Ctx, Acc).

run(#{program := Program, id := Id} = P, This, Element, Prefix, #{now := Now}, Acc) ->
    case cel_expr:eval(Program, #{<<"this">> => This, <<"now">> => Now}) of
        {ok, true} ->
            Acc;
        {ok, <<>>} ->
            Acc;
        {ok, false} ->
            [violation(Element, Prefix ++ maps:get(path, P), Id, false_message(P)) | Acc];
        {ok, Message} when is_binary(Message) ->
            [violation(Element, Prefix ++ maps:get(path, P), Id, Message) | Acc];
        {ok, Other} ->
            runtime_error([
                "error evaluating ",
                Id,
                ": resolved to an unexpected type ",
                cel_expr_value:type_name(Other)
            ]);
        {error, Error} ->
            runtime_error(["error evaluating ", Id, ": ", Error])
    end.

false_message(#{message := <<>>, expression := Expression}) ->
    iolist_to_binary([quote(Expression), " returned false"]);
false_message(#{message := Message}) ->
    Message.

%% A string quoted as Go's `%q' quotes printable text.
quote(S) ->
    [$", [quote_char(C) || C <- unicode:characters_to_list(S)], $"].

quote_char($") -> "\\\"";
quote_char($\\) -> "\\\\";
quote_char($\n) -> "\\n";
quote_char($\t) -> "\\t";
quote_char($\r) -> "\\r";
quote_char(C) -> <<C/utf8>>.

%%% Violations

violation(Element, Rule, Id, Message) ->
    V = #{rule_id => Id, message => Message},
    V1 =
        case Element of
            undefined -> V;
            _ -> V#{field => [Element]}
        end,
    case Rule of
        [] -> V1;
        _ -> V1#{rule => Rule}
    end.

%% Violations of a nested value, whose field paths start at `Element'.
in_field(undefined, Violations) ->
    Violations;
in_field(Element, Violations) ->
    [V#{field => [Element | maps:get(field, V, [])]} || V <- Violations].

with_rule_prefix([], Violations) ->
    Violations;
with_rule_prefix(Prefix, Violations) ->
    [V#{rule => Prefix ++ maps:get(rule, V, [])} || V <- Violations].

%% A violation as gpb has it, its paths in FieldPath messages.
finish(V) ->
    maps:map(
        fun
            (Key, Elements) when Key =:= field; Key =:= rule -> #{elements => Elements};
            (_Key, Value) -> Value
        end,
        V
    ).

-spec runtime_error(iodata()) -> no_return().
runtime_error(Message) ->
    throw({?MODULE, {runtime, unicode:characters_to_binary(Message)}}).
