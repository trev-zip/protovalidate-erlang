%% @doc Protobuf descriptors: the message and enum types of a
%% `FileDescriptorSet' (`protoc --include_imports --descriptor_set_out', or
%% `buf build -o'), decoded by hand so that no protobuf library is needed.
%%
%% Each field's features are resolved as protoc resolves them, whether its
%% file is proto2, proto3 or an edition: whether it tracks presence,
%% whether a repeated scalar field is packed, and whether a message field
%% is delimited (a group). Options are kept as their encoded bytes, with
%% any extensions on them, for the users of a pool to read.
-module(cel_expr_pb_descriptor).

-export([pool/1, message/2, enum/2, field/2, field_by_number/2, extensions/2]).

-export_type([pool/0, message_desc/0, field/0, enum_desc/0, field_type/0]).

-type field_type() ::
    cel_expr_pb_wire:scalar_type()
    | {message, binary()}
    | {enum, binary()}
    | {map, field(), field()}.

%% A field: `cardinality' is `repeated' for repeated and map fields;
%% `presence' says whether a singular field tracks presence (`explicit') or
%% is unset when it has its default (`implicit').
-type field() :: #{
    name := binary(),
    number := pos_integer(),
    type := field_type(),
    cardinality := singular | repeated,
    presence := explicit | implicit,
    packed := boolean(),
    delimited := boolean(),
    oneof => binary(),
    default => term(),
    json_name := binary(),
    options := binary(),
    extendee => binary(),
    full_name => binary()
}.

-type message_desc() :: #{
    name := binary(),
    fields := [field()],
    by_name := #{binary() => field()},
    by_number := #{pos_integer() => field()},
    oneofs := [{binary(), binary()}],
    map_entry := boolean(),
    options := binary(),
    file := binary()
}.

-type enum_desc() :: #{
    name := binary(),
    values := [{binary(), integer()}],
    by_name := #{binary() => integer()},
    by_number := #{integer() => binary()},
    closed := boolean(),
    options := binary()
}.

-type pool() :: #{
    messages := #{binary() => message_desc()},
    enums := #{binary() => enum_desc()},
    extensions := #{binary() => [field()]}
}.

%% Feature values, as descriptor.proto numbers them.
-define(EXPLICIT, 1).
-define(IMPLICIT, 2).
-define(LEGACY_REQUIRED, 3).
-define(PACKED, 1).
-define(EXPANDED, 2).
-define(DELIMITED, 2).
-define(CLOSED, 2).

%% @doc The types of an encoded `FileDescriptorSet'.
-spec pool(binary()) -> {ok, pool()} | {error, binary()}.
pool(Encoded) ->
    try
        Files = [file(F) || F <- repeated(1, decode(Encoded))],
        Enums = maps:from_list([{maps:get(name, E), E} || F <- Files, E <- maps:get(enums, F)]),
        Raw = [{F, M} || F <- Files, M <- maps:get(messages, F)],
        MapEntries = maps:from_list([
            {maps:get(name, M), M}
         || {_, M} <- Raw, maps:get(map_entry, M)
        ]),
        Messages = maps:from_list([
            {maps:get(name, M), resolve_message(M, MapEntries, Enums)}
         || {_, M} <- Raw
        ]),
        Extensions = lists:foldl(
            fun(#{extendee := Extendee} = X, Acc) ->
                maps:update_with(Extendee, fun(Xs) -> [X | Xs] end, [X], Acc)
            end,
            #{},
            [resolve_field(X, MapEntries, Enums) || F <- Files, X <- maps:get(extensions, F)]
        ),
        {ok, #{messages => Messages, enums => Enums, extensions => Extensions}}
    catch
        error:Reason:Stack ->
            {error,
                iolist_to_binary(
                    io_lib:format("invalid FileDescriptorSet: ~p ~p", [Reason, hd(Stack)])
                )}
    end.

%% @doc A message type by full name.
-spec message(pool(), binary()) -> {ok, message_desc()} | error.
message(#{messages := Messages}, Name) -> maps:find(Name, Messages).

%% @doc An enum type by full name.
-spec enum(pool(), binary()) -> {ok, enum_desc()} | error.
enum(#{enums := Enums}, Name) -> maps:find(Name, Enums).

%% @doc A field of a message type by name.
-spec field(message_desc(), binary()) -> {ok, field()} | error.
field(#{by_name := ByName}, Name) -> maps:find(Name, ByName).

%% @doc A field of a message type by number.
-spec field_by_number(message_desc(), pos_integer()) -> {ok, field()} | error.
field_by_number(#{by_number := ByNumber}, Number) -> maps:find(Number, ByNumber).

%% @doc The extensions of a message type.
-spec extensions(pool(), binary()) -> [field()].
extensions(#{extensions := Extensions}, Name) -> maps:get(Name, Extensions, []).

%%% Files

%% FileDescriptorProto: name 1, package 2, message_type 4, enum_type 5,
%% extension 7, options 8, syntax 12, edition 14.
file(Bin) ->
    F = decode(Bin),
    Name = string(1, F, <<>>),
    Package = string(2, F, <<>>),
    Edition =
        case {string(12, F, <<"proto2">>), int(14, F, 0)} of
            {<<"editions">>, E} -> E;
            {<<"proto3">>, _} -> proto3;
            _ -> proto2
        end,
    Features = features(Edition, bytes(8, F), 50),
    Ctx = #{file => Name, edition => Edition, features => Features},
    {Messages, Enums, Extensions} = scope(Package, F, {4, 5, 7}, Ctx),
    #{messages => Messages, enums => Enums, extensions => Extensions}.

%% The messages, enums and extensions declared in a file or message.
scope(Prefix, Decoded, {MessageField, EnumField, ExtensionField}, Ctx) ->
    Nested = [message(Prefix, M, Ctx) || M <- repeated(MessageField, Decoded)],
    Enums = [enum(Prefix, E, Ctx) || E <- repeated(EnumField, Decoded)],
    Extensions = [extension(Prefix, X, Ctx) || X <- repeated(ExtensionField, Decoded)],
    lists:foldl(
        fun({Ms, Es, Xs}, {AccM, AccE, AccX}) -> {AccM ++ Ms, AccE ++ Es, AccX ++ Xs} end,
        {[], Enums, Extensions},
        Nested
    ).

%% DescriptorProto: name 1, field 2, nested_type 3, enum_type 4,
%% extension 6, options 7, oneof_decl 8.
message(Prefix, Bin, #{features := Outer} = Ctx) ->
    M = decode(Bin),
    Name = qualify(Prefix, string(1, M, <<>>)),
    Options = bytes(7, M),
    Features = features(Outer, Options, 12),
    Inner = Ctx#{features => Features},
    Oneofs = [string(1, decode(O), <<>>) || O <- repeated(8, M)],
    Fields = [raw_field(FBin, Oneofs, Inner) || FBin <- repeated(2, M)],
    Message = #{
        name => Name,
        fields => Fields,
        oneofs => [{O, bytes(2, decode(OBin))} || {O, OBin} <- lists:zip(Oneofs, repeated(8, M))],
        map_entry => bool(7, decode(Options), false),
        options => Options,
        file => maps:get(file, Ctx)
    },
    {Messages, Enums, Extensions} = scope(Name, M, {3, 4, 6}, Inner),
    {[Message | Messages], Enums, Extensions}.

extension(Prefix, Bin, Ctx) ->
    Field = raw_field(Bin, [], Ctx),
    Field#{full_name => qualify(Prefix, maps:get(name, Field))}.

%% FieldDescriptorProto: name 1, extendee 2, number 3, label 4, type 5,
%% type_name 6, default_value 7, options 8, oneof_index 9, json_name 10,
%% proto3_optional 17. The type is resolved once every type is known.
raw_field(Bin, Oneofs, #{edition := Edition, features := Outer}) ->
    F = decode(Bin),
    Name = string(1, F, <<>>),
    Options = bytes(8, F),
    Features = features(Outer, Options, 21),
    Label = int(4, F, 1),
    TypeNumber = int(5, F, 0),
    Proto3Optional = bool(17, F, false),
    OneofIndex = int(9, F, undefined),
    Oneof =
        case OneofIndex of
            undefined -> undefined;
            I -> lists:nth(I + 1, Oneofs)
        end,
    Presence =
        if
            Label =:= 3 ->
                explicit;
            TypeNumber =:= 10; TypeNumber =:= 11 ->
                explicit;
            Oneof =/= undefined; Proto3Optional; Label =:= 2 ->
                explicit;
            Edition =:= proto2 ->
                explicit;
            Edition =:= proto3 ->
                implicit;
            true ->
                case maps:get(field_presence, Features) of
                    ?IMPLICIT -> implicit;
                    _ -> explicit
                end
        end,
    Packed =
        case {Edition, int(2, decode(Options), undefined)} of
            {_, P} when P =/= undefined, (Edition =:= proto2 orelse Edition =:= proto3) -> P =:= 1;
            {proto2, _} -> false;
            {proto3, _} -> true;
            _ -> maps:get(repeated_field_encoding, Features) =/= ?EXPANDED
        end,
    Field = #{
        name => Name,
        number => int(3, F, 0),
        raw_type => {TypeNumber, strip_dot(string(6, F, <<>>))},
        cardinality =>
            case Label of
                3 -> repeated;
                _ -> singular
            end,
        presence => Presence,
        packed => Packed,
        delimited => TypeNumber =:= 10 orelse
            (TypeNumber =:= 11 andalso maps:get(message_encoding, Features) =:= ?DELIMITED),
        json_name => string(10, F, Name),
        options => Options
    },
    WithOneof =
        case Oneof of
            undefined -> Field;
            _ -> Field#{oneof => Oneof, synthetic_oneof => Proto3Optional}
        end,
    WithDefault =
        case string(7, F, undefined) of
            undefined -> WithOneof;
            Default -> WithOneof#{raw_default => Default}
        end,
    case string(2, F, undefined) of
        undefined -> WithDefault;
        Extendee -> WithDefault#{extendee => strip_dot(Extendee)}
    end.

%% EnumDescriptorProto: name 1, value 2, options 3; EnumValueDescriptorProto:
%% name 1, number 2.
enum(Prefix, Bin, #{edition := Edition, features := Outer}) ->
    E = decode(Bin),
    Options = bytes(3, E),
    Features = features(Outer, Options, 7),
    Values = [{string(1, V, <<>>), int(2, V, 0)} || VBin <- repeated(2, E), V <- [decode(VBin)]],
    #{
        name => qualify(Prefix, string(1, E, <<>>)),
        values => Values,
        by_name => maps:from_list(Values),
        by_number => maps:from_list(lists:reverse([{N, V} || {V, N} <- Values])),
        closed => Edition =:= proto2 orelse maps:get(enum_type, Features) =:= ?CLOSED,
        options => Options
    }.

%%% Resolution

resolve_message(#{fields := Raw} = M, MapEntries, Enums) ->
    Fields = [resolve_field(F, MapEntries, Enums) || F <- Raw],
    M#{
        fields => Fields,
        by_name => maps:from_list([{maps:get(name, F), F} || F <- Fields]),
        by_number => maps:from_list([{maps:get(number, F), F} || F <- Fields])
    }.

resolve_field(#{raw_type := {TypeNumber, TypeName}} = F, MapEntries, Enums) ->
    Type =
        case TypeNumber of
            N when N =:= 10; N =:= 11 ->
                case maps:find(TypeName, MapEntries) of
                    {ok, #{fields := [Key, Value]}} when map_get(cardinality, F) =:= repeated ->
                        {map, resolve_field(Key, MapEntries, Enums),
                            resolve_field(Value, MapEntries, Enums)};
                    _ ->
                        {message, TypeName}
                end;
            14 ->
                {enum, TypeName};
            N ->
                scalar_type(N)
        end,
    Resolved = maps:remove(raw_type, F#{type => Type}),
    case maps:take(raw_default, Resolved) of
        {Text, Rest} -> Rest#{default => default(Type, Text, Enums)};
        error -> Resolved
    end.

scalar_type(1) -> double;
scalar_type(2) -> float;
scalar_type(3) -> int64;
scalar_type(4) -> uint64;
scalar_type(5) -> int32;
scalar_type(6) -> fixed64;
scalar_type(7) -> fixed32;
scalar_type(8) -> bool;
scalar_type(9) -> string;
scalar_type(12) -> bytes;
scalar_type(13) -> uint32;
scalar_type(15) -> sfixed32;
scalar_type(16) -> sfixed64;
scalar_type(17) -> sint32;
scalar_type(18) -> sint64.

%% A proto2 default, as protoc writes it in a descriptor.
default({enum, Name}, Text, Enums) ->
    maps:get(Text, maps:get(by_name, maps:get(Name, Enums)));
default(bool, Text, _Enums) ->
    Text =:= <<"true">>;
default(string, Text, _Enums) ->
    Text;
default(bytes, Text, _Enums) ->
    unescape(Text);
default(Type, Text, _Enums) when Type =:= double; Type =:= float ->
    case Text of
        <<"inf">> ->
            infinity;
        <<"-inf">> ->
            '-infinity';
        <<"nan">> ->
            nan;
        _ ->
            cel_expr_stdlib:call(<<"double">>, global, [Text], #{
                provider => undefined, regex => re
            })
    end;
default(_Integer, Text, _Enums) ->
    binary_to_integer(Text).

%% protoc escapes bytes defaults C-style.
unescape(Text) ->
    unescape(Text, <<>>).

unescape(<<>>, Acc) ->
    Acc;
unescape(<<$\\, A, B, C, Rest/binary>>, Acc) when
    A >= $0, A =< $7, B >= $0, B =< $7, C >= $0, C =< $7
->
    unescape(Rest, <<Acc/binary, (binary_to_integer(<<A, B, C>>, 8))>>);
unescape(<<$\\, $x, H1, H2, Rest/binary>>, Acc) ->
    unescape(Rest, <<Acc/binary, (binary_to_integer(<<H1, H2>>, 16))>>);
unescape(<<$\\, C, Rest/binary>>, Acc) ->
    Value =
        case C of
            $n -> $\n;
            $r -> $\r;
            $t -> $\t;
            _ -> C
        end,
    unescape(Rest, <<Acc/binary, Value>>);
unescape(<<C, Rest/binary>>, Acc) ->
    unescape(Rest, <<Acc/binary, C>>).

%%% Features

%% The features in effect: an edition's defaults (for a file), refined by
%% the `features' option (field `FeaturesField' of the options).
features(Edition, Options, FeaturesField) when is_atom(Edition); is_integer(Edition) ->
    features(edition_defaults(Edition), Options, FeaturesField);
features(Outer, Options, FeaturesField) ->
    case bytes(FeaturesField, decode(Options)) of
        <<>> ->
            Outer;
        FeatureSet ->
            Set = decode(FeatureSet),
            maps:map(
                fun(Key, Value) -> int(feature_number(Key), Set, Value) end,
                Outer
            )
    end.

feature_number(field_presence) -> 1;
feature_number(enum_type) -> 2;
feature_number(repeated_field_encoding) -> 3;
feature_number(message_encoding) -> 5.

edition_defaults(proto2) ->
    #{
        field_presence => ?EXPLICIT,
        enum_type => ?CLOSED,
        repeated_field_encoding => ?EXPANDED,
        message_encoding => 1
    };
edition_defaults(proto3) ->
    #{
        field_presence => ?IMPLICIT,
        enum_type => 1,
        repeated_field_encoding => ?PACKED,
        message_encoding => 1
    };
edition_defaults(_Edition) ->
    #{
        field_presence => ?EXPLICIT,
        enum_type => 1,
        repeated_field_encoding => ?PACKED,
        message_encoding => 1
    }.

%%% Decoding

decode(Bin) ->
    {ok, Fields} = cel_expr_pb_wire:fields(Bin),
    Fields.

repeated(Number, Fields) ->
    [B || {N, {bytes, B}} <- Fields, N =:= Number].

bytes(Number, Fields) ->
    case [B || {N, {bytes, B}} <- Fields, N =:= Number] of
        [] -> <<>>;
        Bs -> iolist_to_binary(Bs)
    end.

string(Number, Fields, Default) ->
    case [B || {N, {bytes, B}} <- Fields, N =:= Number] of
        [] -> Default;
        Bs -> lists:last(Bs)
    end.

int(Number, Fields, Default) ->
    case [V || {N, {varint, V}} <- Fields, N =:= Number] of
        [] -> Default;
        Vs -> lists:last(Vs)
    end.

bool(Number, Fields, Default) ->
    case int(Number, Fields, undefined) of
        undefined -> Default;
        V -> V =/= 0
    end.

qualify(<<>>, Name) -> Name;
qualify(Prefix, Name) -> <<Prefix/binary, ".", Name/binary>>.

strip_dot(<<".", Name/binary>>) -> Name;
strip_dot(Name) -> Name.
