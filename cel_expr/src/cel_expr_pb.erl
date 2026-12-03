%% @doc A type provider for protobuf messages in their encoded form,
%% described by a `FileDescriptorSet'.
%%
%% A message is `{message, TypeName, Raw}' where `Raw' holds its bytes and
%% their fields by number, read in one pass; a field's value is decoded
%% when an expression reads it. So any protobuf library's messages can be
%% evaluated, once encoded:
%%
%% ```
%% {ok, Provider} = cel_expr_pb:provider(DescriptorSet),
%% {ok, Message} = cel_expr_pb:message(Provider, <<"example.v1.User">>, Encoded),
%% {ok, Program} = cel_expr:compile(<<"user.name != ''">>, #{provider => Provider}),
%% {ok, true} = cel_expr:eval(Program, #{<<"user">> => Message}).
%% '''
%%
%% Fields read as CEL reads them: enums are ints, unset fields are their
%% defaults, and the well-known types are their CEL values (an unset
%% wrapper is `null'). Messages created by expressions are encoded.
%%
%% The descriptors are kept in `persistent_term', once per descriptor set,
%% and the provider names them: programs hold their provider in many
%% places, which a copy of a program (sent to another process, or stored in
%% ETS or `persistent_term') would each copy whole if they held the
%% descriptors themselves. They are never erased: a descriptor set's stay
%% as long as the node does.
-module(cel_expr_pb).

-behaviour(cel_expr_provider).

-export([provider/1, pool/1, message/3, read_field/3, encode/1, wire_index/1, cel_type/2]).
-export([field/4, has_field/4, new_message/3, find_type/2, find_enum_value/2, equal/4, field_type/3]).

-export_type([raw/0]).

%% A provider's state: the key of its descriptors in `persistent_term',
%% small, as it is looked up for every field read.
-type key() :: {?MODULE, non_neg_integer()}.

-opaque raw() :: {pb, binary(), cel_expr_pb_wire:index()}.

-define(INT32_MIN, -16#80000000).
-define(INT32_MAX, 16#7FFFFFFF).
-define(INT64_MIN, -16#8000000000000000).
-define(INT64_MAX, 16#7FFFFFFFFFFFFFFF).
-define(UINT32_MAX, 16#FFFFFFFF).
-define(UINT64_MAX, 16#FFFFFFFFFFFFFFFF).
-define(TYPE_URL_PREFIX, <<"type.googleapis.com/">>).
%% The largest integer a JSON number holds exactly; larger ones are strings.
-define(MAX_JSON_INT, 16#1FFFFFFFFFFFFF).

%% @doc A provider of the types in an encoded `FileDescriptorSet', whose
%% descriptors are read once per descriptor set and kept.
-spec provider(binary()) -> {ok, cel_expr_provider:provider()} | {error, binary()}.
provider(DescriptorSet) ->
    provider(DescriptorSet, erlang:phash2(DescriptorSet)).

%% The descriptors are keyed by the descriptor set's hash, or the next
%% number not taken by a set whose hash collides with it.
provider(DescriptorSet, Slot) ->
    Key = {?MODULE, Slot},
    case persistent_term:get(Key, undefined) of
        {DescriptorSet, _Pool} ->
            {ok, {?MODULE, Key}};
        undefined ->
            case cel_expr_pb_descriptor:pool(DescriptorSet) of
                {ok, Pool} ->
                    persistent_term:put(Key, {binary:copy(DescriptorSet), Pool}),
                    {ok, {?MODULE, Key}};
                {error, _} = Error ->
                    Error
            end;
        {_Other, _Pool} ->
            provider(DescriptorSet, Slot + 1)
    end.

%% @doc The descriptors of a provider's types.
-spec pool(cel_expr_provider:provider()) -> cel_expr_pb_descriptor:pool().
pool({?MODULE, Key}) -> descriptors(Key).

descriptors(Key) ->
    element(2, persistent_term:get(Key)).

%% @doc An encoded message of the type `Type', as a CEL value.
-spec message(cel_expr_provider:provider(), binary(), binary()) ->
    {ok, cel_expr_value:value()} | {error, binary()}.
message({?MODULE, Key}, Type, Encoded) ->
    Pool = descriptors(Key),
    case cel_expr_pb_descriptor:message(Pool, Type) of
        {ok, _} ->
            try
                {ok, message_value(Pool, Type, Encoded)}
            catch
                throw:{cel_expr_error, Message} -> {error, Message}
            end;
        error ->
            {error, <<"unknown message type: ", Type/binary>>}
    end.

%% @doc Whether a message has a field, as `has()' tests it, and the field's
%% value, read with the field's descriptor from the provider's descriptors
%% ({@link pool/1}), for a reader that has looked them up beforehand. Fails
%% with `{cel_expr_error, Message}' if the field's encoding is malformed.
-spec read_field(
    cel_expr_pb_descriptor:pool(), cel_expr_pb_descriptor:field(), cel_expr_value:value()
) ->
    {boolean(), cel_expr_value:value()}.
read_field(Pool, #{number := N} = Field, {message, _Type, {pb, _, Index}}) ->
    Raws = maps:get(N, Index, []),
    Value = field_value(Pool, Field, Raws),
    {present(Field, Raws, Value), Value}.

%% has/3, from a field's value.
present(#{cardinality := repeated}, _Raws, Value) -> Value =/= [] andalso Value =/= #{};
present(#{presence := explicit}, Raws, _Value) -> Raws =/= [];
present(_Field, [], _Value) -> false;
present(#{type := Type}, _Raws, Value) -> Value =/= zero(scalar_type(Type)).

%% @doc The encoding of a message value.
-spec encode(cel_expr_value:value()) -> binary().
encode({message, _Type, {pb, Bin, _Index}}) -> Bin.

%% @doc A message value's fields as they are on the wire, by number, for
%% reading what CEL's view of it hides, such as an `Any''s type URL.
-spec wire_index(cel_expr_value:value()) -> cel_expr_pb_wire:index().
wire_index({message, _Type, {pb, _Bin, Index}}) -> Index.

%%% Provider

-spec field(key(), binary(), raw(), binary()) -> {ok, cel_expr_value:value()} | error.
field(Key, Type, {pb, _, Index}, Name) ->
    Pool = descriptors(Key),
    case lookup(Pool, Type, Name) of
        {ok, Field} -> {ok, field_value(Pool, Field, maps:get(maps:get(number, Field), Index, []))};
        error -> error
    end.

-spec field_type(key(), binary(), binary()) -> {ok, cel_expr_types:type()} | error.
field_type(Key, Type, Name) ->
    Pool = descriptors(Key),
    case lookup(Pool, Type, Name) of
        {ok, Field} -> {ok, cel_type(Field)};
        error -> error
    end.

%% @doc A field's CEL type: a list for a repeated field, a map for a map
%% field, and the well-known types as CEL has them; with `items', the type
%% of a repeated field's elements.
-spec cel_type(cel_expr_pb_descriptor:field(), items | field) -> cel_expr_types:type().
cel_type(#{type := {map, _, _}} = Field, items) -> cel_type(Field);
cel_type(#{cardinality := repeated} = Field, items) -> element_type(Field);
cel_type(Field, _) -> cel_type(Field).

cel_type(#{type := {map, Key, Value}}) -> {map, element_type(Key), element_type(Value)};
cel_type(#{cardinality := repeated} = Field) -> {list, element_type(Field)};
cel_type(Field) -> element_type(Field).

element_type(#{type := {message, Type}}) ->
    case cel_expr_decls:wkt_type(Type) of
        {ok, T} -> T;
        error -> {message, Type}
    end;
element_type(#{type := {enum, _}}) ->
    int;
element_type(#{type := T}) when T =:= double; T =:= float -> double;
element_type(#{type := T}) when T =:= uint32; T =:= uint64; T =:= fixed32; T =:= fixed64 -> uint;
element_type(#{type := T}) when T =:= bool; T =:= string; T =:= bytes -> T;
element_type(_) ->
    int.

-spec has_field(key(), binary(), raw(), binary()) -> boolean() | error.
has_field(Key, Type, {pb, _, Index}, Name) ->
    Pool = descriptors(Key),
    case lookup(Pool, Type, Name) of
        {ok, Field} -> has(Pool, Field, maps:get(maps:get(number, Field), Index, []));
        error -> error
    end.

-spec new_message(key(), binary(), [{binary(), cel_expr_value:value()}]) ->
    {ok, cel_expr_value:value()} | {error, binary()}.
new_message(Key, Type, Fields) ->
    Pool = descriptors(Key),
    {ok, Desc} = cel_expr_pb_descriptor:message(Pool, Type),
    try
        Encoded = [
            case field_or_extension(Pool, Desc, Name) of
                {ok, Field} -> encode_field(Pool, Field, Value);
                error -> cel_expr_value:error(<<"no such field: ", Name/binary>>)
            end
         || {Name, Value} <- Fields
        ],
        {ok, message_value(Pool, Type, iolist_to_binary(Encoded))}
    catch
        throw:{cel_expr_error, Message} -> {error, Message}
    end.

-spec find_type(key(), binary()) -> boolean().
find_type(Key, Name) ->
    case cel_expr_pb_descriptor:message(descriptors(Key), Name) of
        {ok, #{map_entry := false}} -> true;
        _ -> false
    end.

-spec find_enum_value(key(), binary()) -> {ok, integer()} | error.
find_enum_value(Key, Name) ->
    case string:split(Name, ".", trailing) of
        [Enum, Value] ->
            case cel_expr_pb_descriptor:enum(descriptors(Key), Enum) of
                {ok, #{by_name := ByName}} -> maps:find(Value, ByName);
                error -> error
            end;
        _ ->
            error
    end.

%% Messages are equal if their fields are: set or unset alike where they
%% track presence, and with equal values (NaN equals nothing), and their
%% unknown fields are the same bytes.
-spec equal(key(), binary(), raw(), raw()) -> boolean().
equal(Key, Type, {pb, _, IndexA}, {pb, _, IndexB}) ->
    Pool = descriptors(Key),
    {ok, #{fields := Fields, by_number := ByNumber}} = cel_expr_pb_descriptor:message(Pool, Type),
    Unknown = fun(Index) -> maps:filter(fun(N, _) -> not is_map_key(N, ByNumber) end, Index) end,
    Unknown(IndexA) =:= Unknown(IndexB) andalso
        lists:all(fun(F) -> equal_field(Key, Pool, F, IndexA, IndexB) end, Fields).

equal_field(Key, Pool, #{number := N} = Field, IndexA, IndexB) ->
    RawA = maps:get(N, IndexA, []),
    RawB = maps:get(N, IndexB, []),
    case {has(Pool, Field, RawA), has(Pool, Field, RawB)} of
        {false, false} ->
            true;
        {HasA, HasB} when HasA =/= HasB, map_get(presence, Field) =:= explicit ->
            false;
        _ ->
            try
                cel_expr_value:equal(
                    field_value(Pool, Field, RawA), field_value(Pool, Field, RawB), {?MODULE, Key}
                )
            catch
                %% An Any of a type the pool does not have compares by its
                %% bytes.
                throw:{cel_expr_error, _} -> RawA =:= RawB
            end
    end.

lookup(Pool, Type, Name) ->
    case cel_expr_pb_descriptor:message(Pool, Type) of
        {ok, Desc} -> field_or_extension(Pool, Desc, Name);
        error -> error
    end.

%% A field by name, or an extension of the type by full name.
field_or_extension(Pool, #{name := Type} = Desc, Name) ->
    case cel_expr_pb_descriptor:field(Desc, Name) of
        {ok, _} = Found ->
            Found;
        error ->
            case
                [
                    X
                 || #{full_name := N} = X <- cel_expr_pb_descriptor:extensions(Pool, Type),
                    N =:= Name
                ]
            of
                [Extension] -> {ok, Extension};
                [] -> error
            end
    end.

%%% Reading

%% A message's bytes as a value: its well-known value, or the message.
message_value(Pool, Type, Bin) ->
    case wkt_value(Pool, Type, Bin) of
        {ok, Value} ->
            Value;
        not_wkt ->
            case cel_expr_pb_wire:index(Bin) of
                {ok, Index} -> {message, Type, {pb, Bin, Index}};
                error -> cel_expr_value:error(<<"malformed message: ", Type/binary>>)
            end
    end.

field_value(Pool, #{type := {map, Key, Value}}, Raws) ->
    lists:foldl(
        fun(Raw, Acc) ->
            Index = index(payload(Raw)),
            K = field_value(Pool, Key, maps:get(1, Index, [])),
            V = field_value(Pool, Value, maps:get(2, Index, [])),
            Acc#{K => V}
        end,
        #{},
        Raws
    );
field_value(Pool, #{cardinality := repeated, type := Type}, Raws) ->
    lists:append([repeated_values(Pool, Type, Raw) || Raw <- Raws]);
field_value(_Pool, #{type := {message, Type}}, []) ->
    unset_message(Type);
field_value(Pool, #{type := {message, Type}}, Raws) ->
    %% A message that appears more than once is their merge, which is their
    %% concatenation.
    message_value(Pool, Type, iolist_to_binary([payload(R) || R <- Raws]));
field_value(Pool, Field, []) ->
    default(Pool, Field);
field_value(_Pool, #{type := Type}, Raws) ->
    scalar(Type, lists:last(Raws)).

repeated_values(Pool, {message, Type}, Raw) ->
    [message_value(Pool, Type, payload(Raw))];
repeated_values(_Pool, Type, {bytes, Bin}) when Type =/= string, Type =/= bytes ->
    WireType = scalar_type(Type),
    case cel_expr_pb_wire:decode_packed(WireType, Bin) of
        {ok, Values} -> [to_cel(WireType, V) || V <- Values];
        error -> malformed()
    end;
repeated_values(_Pool, Type, Raw) ->
    [scalar(Type, Raw)].

scalar(Type, Raw) ->
    WireType = scalar_type(Type),
    case cel_expr_pb_wire:decode(WireType, Raw) of
        {ok, V} -> to_cel(WireType, V);
        error -> malformed()
    end.

scalar_type({enum, _}) -> enum;
scalar_type(Type) -> Type.

to_cel(T, V) when T =:= uint32; T =:= uint64; T =:= fixed32; T =:= fixed64 -> {uint, V};
to_cel(bytes, V) -> {bytes, V};
to_cel(_, V) -> V.

payload({bytes, B}) -> B;
payload({group, B}) -> B;
payload(_) -> malformed().

index(Bin) ->
    case cel_expr_pb_wire:index(Bin) of
        {ok, Index} -> Index;
        error -> malformed()
    end.

-spec malformed() -> no_return().
malformed() ->
    cel_expr_value:error(<<"malformed message">>).

%% The value of an unset field.
default(_Pool, #{default := Default, type := Type}) ->
    to_cel(scalar_type(Type), Default);
default(Pool, #{type := {enum, Name}}) ->
    case cel_expr_pb_descriptor:enum(Pool, Name) of
        {ok, #{closed := true, values := [{_, First} | _]}} -> First;
        _ -> 0
    end;
default(_Pool, #{type := Type}) ->
    zero(Type).

zero(T) when T =:= double; T =:= float -> 0.0;
zero(T) when T =:= uint32; T =:= uint64; T =:= fixed32; T =:= fixed64 -> {uint, 0};
zero(bool) -> false;
zero(string) -> <<>>;
zero(bytes) -> {bytes, <<>>};
zero(_) -> 0.

unset_message(<<"google.protobuf.", Name/binary>> = Type) ->
    case Name of
        <<"Timestamp">> ->
            {timestamp, 0};
        <<"Duration">> ->
            {duration, 0};
        <<"Value">> ->
            null;
        <<"Struct">> ->
            #{};
        <<"ListValue">> ->
            [];
        <<"Any">> ->
            null;
        _ ->
            case is_wrapper(Name) of
                true -> null;
                false -> {message, Type, {pb, <<>>, #{}}}
            end
    end;
unset_message(Type) ->
    {message, Type, {pb, <<>>, #{}}}.

%% Whether a field is set: a repeated field with elements, a field that
%% tracks presence on the wire, or one that does not with a value other
%% than its default.
has(Pool, #{cardinality := repeated} = Field, Raws) ->
    Raws =/= [] andalso not lists:member(field_value(Pool, Field, Raws), [[], #{}]);
has(_Pool, #{presence := explicit}, Raws) ->
    Raws =/= [];
has(_Pool, _Field, []) ->
    false;
has(Pool, #{type := Type} = Field, Raws) ->
    field_value(Pool, Field, Raws) =/= zero(scalar_type(Type)).

%%% Well-known types

wkt_value(Pool, <<"google.protobuf.", Name/binary>>, Bin) ->
    case Name of
        <<"Timestamp">> ->
            {Seconds, Nanos} = seconds_and_nanos(Bin),
            {ok, cel_expr_time:timestamp(Seconds * 1000000000 + Nanos)};
        <<"Duration">> ->
            {Seconds, Nanos} = seconds_and_nanos(Bin),
            {ok, cel_expr_time:duration(Seconds * 1000000000 + Nanos)};
        <<"Value">> ->
            {ok, json_value(Bin)};
        <<"Struct">> ->
            {ok, struct_value(Bin)};
        <<"ListValue">> ->
            {ok, list_value(Bin)};
        <<"Any">> ->
            {ok, unpack(Pool, Bin)};
        _ ->
            case wrapper_type(Name) of
                undefined ->
                    not_wkt;
                Type ->
                    {ok,
                        field_value(
                            Pool,
                            #{type => Type, cardinality => singular},
                            maps:get(1, index(Bin), [])
                        )}
            end
    end;
wkt_value(_Pool, _Type, _Bin) ->
    not_wkt.

is_wrapper(Name) -> wrapper_type(Name) =/= undefined.

wrapper_type(<<"BoolValue">>) -> bool;
wrapper_type(<<"BytesValue">>) -> bytes;
wrapper_type(<<"DoubleValue">>) -> double;
wrapper_type(<<"FloatValue">>) -> float;
wrapper_type(<<"Int32Value">>) -> int32;
wrapper_type(<<"Int64Value">>) -> int64;
wrapper_type(<<"StringValue">>) -> string;
wrapper_type(<<"UInt32Value">>) -> uint32;
wrapper_type(<<"UInt64Value">>) -> uint64;
wrapper_type(_) -> undefined.

seconds_and_nanos(Bin) ->
    Index = index(Bin),
    Seconds = field_value(
        undefined, #{type => int64, cardinality => singular}, maps:get(1, Index, [])
    ),
    Nanos = field_value(
        undefined, #{type => int32, cardinality => singular}, maps:get(2, Index, [])
    ),
    {Seconds, Nanos}.

%% google.protobuf.Value: null_value 1, number_value 2, string_value 3,
%% bool_value 4, struct_value 5, list_value 6.
json_value(Bin) ->
    case cel_expr_pb_wire:fields(Bin) of
        {ok, []} ->
            null;
        {ok, Fields} ->
            case lists:last(Fields) of
                {1, _} -> null;
                {2, Raw} -> scalar(double, Raw);
                {3, Raw} -> scalar(string, Raw);
                {4, Raw} -> scalar(bool, Raw);
                {5, Raw} -> struct_value(payload(Raw));
                {6, Raw} -> list_value(payload(Raw));
                _ -> malformed()
            end;
        error ->
            malformed()
    end.

%% google.protobuf.Struct: fields 1 (map<string, Value>).
struct_value(Bin) ->
    lists:foldl(
        fun(Raw, Acc) ->
            Entry = index(payload(Raw)),
            Key = field_value(
                undefined, #{type => string, cardinality => singular}, maps:get(1, Entry, [])
            ),
            Acc#{Key => json_value(iolist_to_binary([payload(R) || R <- maps:get(2, Entry, [])]))}
        end,
        #{},
        maps:get(1, index(Bin), [])
    ).

%% google.protobuf.ListValue: values 1.
list_value(Bin) ->
    [json_value(payload(Raw)) || Raw <- maps:get(1, index(Bin), [])].

%% google.protobuf.Any: type_url 1, value 2.
unpack(Pool, Bin) ->
    Index = index(Bin),
    Url = field_value(
        undefined, #{type => string, cardinality => singular}, maps:get(1, Index, [])
    ),
    Value = iolist_to_binary([payload(R) || R <- maps:get(2, Index, [])]),
    Type = lists:last(binary:split(Url, <<"/">>, [global])),
    case cel_expr_pb_descriptor:message(Pool, Type) of
        {ok, _} ->
            message_value(Pool, Type, Value);
        error ->
            case wkt_value(Pool, Type, Value) of
                {ok, V} ->
                    V;
                not_wkt ->
                    cel_expr_value:error(<<"unknown type in google.protobuf.Any: ", Url/binary>>)
            end
    end.

%%% Writing

encode_field(Pool, #{type := {map, Key, Value}, number := N} = Field, Map) when is_map(Map) ->
    [
        length_delimited(N, [
            encode_field(Pool, Key, K), encode_field(Pool, Value#{presence => explicit}, V)
        ])
     || {K, V} <- lists:sort(maps:to_list(Map)),
        check_key(Field, K),
        not pruned(Value, V)
    ];
encode_field(_Pool, #{type := {map, _, _}} = Field, Value) ->
    type_error(Field, Value);
encode_field(Pool, #{cardinality := repeated, type := Type, packed := Packed} = Field, List) when
    is_list(List)
->
    Element = Field#{cardinality => singular, presence => explicit},
    case Packed andalso packable(Type) of
        true ->
            WireType = scalar_type(Type),
            Values = [scalar_value(Element, V) || V <- List],
            cel_expr_pb_wire:encode_packed(maps:get(number, Field), WireType, Values);
        false ->
            [encode_field(Pool, Element, V) || V <- List]
    end;
encode_field(_Pool, #{cardinality := repeated} = Field, Value) ->
    type_error(Field, Value);
encode_field(Pool, #{type := {message, Type}} = Field, Value) ->
    case message_bytes(Pool, Type, Field, Value) of
        unset -> [];
        Bytes -> embed(Field, Bytes)
    end;
encode_field(_Pool, #{type := Type, number := N, presence := Presence} = Field, Value) ->
    Scalar = scalar_value(Field, Value),
    case Presence =:= implicit andalso Scalar =:= zero_scalar(Type) of
        true -> [];
        false -> cel_expr_pb_wire:encode(N, scalar_type(Type), Scalar)
    end.

embed(#{number := N, delimited := true}, Bytes) ->
    [cel_expr_pb_wire:tag(N, 3), Bytes, cel_expr_pb_wire:tag(N, 4)];
embed(#{number := N}, Bytes) ->
    length_delimited(N, Bytes).

length_delimited(N, Payload) ->
    cel_expr_pb_wire:length_delimited(N, Payload).

packable({message, _}) -> false;
packable(string) -> false;
packable(bytes) -> false;
packable(_) -> true.

check_key(#{type := {map, Key, _}}, K) ->
    _ = scalar_value(Key, K),
    true.

%% A CEL value as a scalar field's value, checking its type and range.
scalar_value(#{type := Type} = Field, Value) ->
    case {Type, Value} of
        {T, V} when (T =:= int32 orelse T =:= sint32 orelse T =:= sfixed32), is_integer(V) ->
            in_range(Field, V, ?INT32_MIN, ?INT32_MAX);
        {{enum, _}, V} when is_integer(V) ->
            in_range(Field, V, ?INT32_MIN, ?INT32_MAX);
        {T, V} when (T =:= int64 orelse T =:= sint64 orelse T =:= sfixed64), is_integer(V) ->
            V;
        {T, {uint, V}} when T =:= uint32; T =:= fixed32 ->
            in_range(Field, V, 0, ?UINT32_MAX);
        {T, {uint, V}} when T =:= uint64; T =:= fixed64 ->
            V;
        {bool, V} when is_boolean(V) ->
            V;
        {string, V} when is_binary(V) ->
            V;
        {bytes, {bytes, V}} ->
            V;
        {T, V} when T =:= double; T =:= float ->
            case cel_expr_value:is_double(V) of
                true -> float_value(T, V);
                false -> type_error(Field, Value)
            end;
        _ ->
            type_error(Field, Value)
    end.

float_value(_, V) ->
    V.

in_range(_Field, V, Min, Max) when V >= Min, V =< Max -> V;
in_range(#{name := Name}, _V, _Min, _Max) ->
    cel_expr_value:error(<<"value out of range for field ", Name/binary>>).

zero_scalar(T) when T =:= double; T =:= float -> 0.0;
zero_scalar(bool) -> false;
zero_scalar(T) when T =:= string; T =:= bytes -> <<>>;
zero_scalar(_) -> 0.

-spec type_error(cel_expr_pb_descriptor:field(), cel_expr_value:value()) -> no_return().
type_error(#{name := Name}, Value) ->
    Type = cel_expr_value:type_name(Value),
    cel_expr_value:error(<<"field ", Name/binary, " cannot be set to a ", Type/binary>>).

%% Whether a map entry or list element is left out: a `null' message other
%% than a JSON value or an Any, which hold it.
pruned(#{type := {message, Type}}, null) ->
    Type =/= <<"google.protobuf.Value">> andalso Type =/= <<"google.protobuf.Any">>;
pruned(_Field, _Value) ->
    false.

%% The encoding of a value for a message field of the type `Type', or
%% `unset' for `null', which leaves it unset.
message_bytes(_Pool, Type, _Field, {message, Type, {pb, Bin, _}}) ->
    Bin;
message_bytes(_Pool, <<"google.protobuf.Value">>, _Field, Value) ->
    json_bytes(Value);
message_bytes(Pool, <<"google.protobuf.Any">>, _Field, Value) ->
    {Url, Bin} = pack(Pool, Value),
    [length_delimited(1, Url), length_delimited(2, Bin)];
message_bytes(_Pool, Type, Field, null) when
    Type =:= <<"google.protobuf.Struct">>; Type =:= <<"google.protobuf.ListValue">>
->
    type_error(Field, null);
message_bytes(_Pool, _Type, _Field, null) ->
    unset;
message_bytes(_Pool, <<"google.protobuf.", Name/binary>> = Type, Field, Value) ->
    case wkt_bytes(Name, Value) of
        {ok, Bytes} ->
            Bytes;
        error ->
            type_error(
                Field#{name => <<(maps:get(name, Field))/binary, " (", Type/binary, ")">>}, Value
            )
    end;
message_bytes(_Pool, Type, Field, Value) ->
    type_error(Field#{name => <<(maps:get(name, Field))/binary, " (", Type/binary, ")">>}, Value).

wkt_bytes(<<"Timestamp">>, {timestamp, N}) ->
    {ok,
        seconds_and_nanos_bytes(
            cel_expr_time:floor_div(N, 1000000000),
            N - cel_expr_time:floor_div(N, 1000000000) * 1000000000
        )};
wkt_bytes(<<"Duration">>, {duration, N}) ->
    {ok, seconds_and_nanos_bytes(N div 1000000000, N rem 1000000000)};
wkt_bytes(<<"Struct">>, Map) when is_map(Map) ->
    {ok, struct_bytes(Map)};
wkt_bytes(<<"ListValue">>, List) when is_list(List) ->
    {ok, [length_delimited(1, json_bytes(V)) || V <- List]};
wkt_bytes(Name, Value) ->
    case wrapper_type(Name) of
        undefined ->
            error;
        Type ->
            Field = #{name => <<"value">>, number => 1, type => Type, presence => implicit},
            try
                {ok, encode_field(undefined, Field, Value)}
            catch
                throw:{cel_expr_error, _} -> error
            end
    end.

seconds_and_nanos_bytes(Seconds, Nanos) ->
    [
        encode_field(
            undefined,
            #{number => 1, type => int64, presence => implicit, name => <<"seconds">>},
            Seconds
        ),
        encode_field(
            undefined,
            #{number => 2, type => int32, presence => implicit, name => <<"nanos">>},
            Nanos
        )
    ].

struct_bytes(Map) ->
    [
        case is_binary(K) of
            true ->
                length_delimited(1, [length_delimited(1, K), length_delimited(2, json_bytes(V))]);
            false ->
                cel_expr_value:error(<<"google.protobuf.Struct keys must be strings">>)
        end
     || {K, V} <- lists:sort(maps:to_list(Map))
    ].

%% A CEL value as a google.protobuf.Value.
json_bytes(null) ->
    cel_expr_pb_wire:encode(1, enum, 0);
json_bytes(B) when is_boolean(B) ->
    cel_expr_pb_wire:encode(4, bool, B);
json_bytes(S) when is_binary(S) ->
    cel_expr_pb_wire:encode(3, string, S);
json_bytes(N) when is_integer(N), abs(N) > ?MAX_JSON_INT ->
    json_bytes(integer_to_binary(N));
json_bytes(N) when is_integer(N) ->
    cel_expr_pb_wire:encode(2, double, float(N));
json_bytes({uint, N}) ->
    json_bytes(N);
json_bytes({message, <<"google.protobuf.Empty">>, _}) ->
    json_bytes(#{});
json_bytes({message, <<"google.protobuf.FieldMask">>, {pb, _, Index}}) ->
    Paths = [P || {bytes, P} <- maps:get(1, Index, [])],
    json_bytes(iolist_to_binary(lists:join(<<",">>, Paths)));
json_bytes(L) when is_list(L) ->
    length_delimited(6, [length_delimited(1, json_bytes(V)) || V <- L]);
json_bytes(M) when is_map(M) ->
    length_delimited(5, struct_bytes(M));
json_bytes({bytes, B}) ->
    json_bytes(base64:encode(B));
json_bytes({timestamp, N}) ->
    json_bytes(cel_expr_time:format_timestamp(N));
json_bytes({duration, N}) ->
    json_bytes(cel_expr_time:format_duration(N));
json_bytes(V) ->
    case cel_expr_value:is_double(V) of
        true ->
            cel_expr_pb_wire:encode(2, double, V);
        false ->
            cel_expr_value:error(
                <<"cannot convert a ", (cel_expr_value:type_name(V))/binary, " to JSON">>
            )
    end.

%% A value packed in an Any: its type URL and encoding.
pack(_Pool, {message, Type, {pb, Bin, _}}) ->
    {<<?TYPE_URL_PREFIX/binary, Type/binary>>, Bin};
pack(_Pool, null) ->
    {<<?TYPE_URL_PREFIX/binary, "google.protobuf.Value">>, iolist_to_binary(json_bytes(null))};
pack(_Pool, Value) ->
    Name =
        case Value of
            V when is_integer(V) -> <<"Int64Value">>;
            {uint, _} ->
                <<"UInt64Value">>;
            V when is_boolean(V) -> <<"BoolValue">>;
            V when is_binary(V) -> <<"StringValue">>;
            {bytes, _} ->
                <<"BytesValue">>;
            {timestamp, _} ->
                <<"Timestamp">>;
            {duration, _} ->
                <<"Duration">>;
            V when is_list(V) -> <<"ListValue">>;
            V when is_map(V) -> <<"Struct">>;
            V ->
                case cel_expr_value:is_double(V) of
                    true ->
                        <<"DoubleValue">>;
                    false ->
                        cel_expr_value:error(
                            <<"cannot pack a ", (cel_expr_value:type_name(V))/binary>>
                        )
                end
        end,
    {ok, Bytes} = wkt_bytes(Name, Value),
    {<<?TYPE_URL_PREFIX/binary, "google.protobuf.", Name/binary>>, iolist_to_binary(Bytes)}.
