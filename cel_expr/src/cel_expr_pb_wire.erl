%% @doc The protobuf wire format: reading a message's fields without a
%% schema, and decoding and encoding their values once their types are
%% known.
-module(cel_expr_pb_wire).

-export([
    fields/1,
    index/1,
    decode/2,
    decode_packed/2,
    encode/3,
    encode_packed/3,
    tag/2,
    varint/1,
    length_delimited/2,
    scalar_wire_type/1
]).

-export_type([raw/0, scalar_type/0, index/0]).

%% A field's value as it is on the wire: a varint, the 8 or 4 bytes of a
%% fixed-width value, a length-delimited payload, or a group's contents.
-type raw() ::
    {varint, non_neg_integer()}
    | {fixed64, binary()}
    | {fixed32, binary()}
    | {bytes, binary()}
    | {group, binary()}.

-type scalar_type() ::
    double
    | float
    | int64
    | uint64
    | int32
    | fixed64
    | fixed32
    | bool
    | string
    | bytes
    | uint32
    | enum
    | sfixed32
    | sfixed64
    | sint32
    | sint64.

%% A message's fields by number, each with its values in the order they
%% appear.
-type index() :: #{pos_integer() => [raw()]}.

-define(MASK32, 16#FFFFFFFF).
-define(MASK64, 16#FFFFFFFFFFFFFFFF).

%%% Reading

%% @doc The fields of an encoded message, in order, or an error if it is
%% malformed.
-spec fields(binary()) -> {ok, [{pos_integer(), raw()}]} | error.
fields(Bin) ->
    try
        {ok, fields(Bin, [])}
    catch
        error:_ -> error
    end.

fields(<<>>, Acc) ->
    lists:reverse(Acc);
fields(Bin, Acc) ->
    {Key, Rest} = read_varint(Bin),
    Number = Key bsr 3,
    true = Number > 0,
    {Value, Rest1} = value(Key band 7, Number, Rest),
    fields(Rest1, [{Number, Value} | Acc]).

value(0, _Number, Bin) ->
    {V, Rest} = read_varint(Bin),
    {{varint, V}, Rest};
value(1, _Number, <<V:8/binary, Rest/binary>>) ->
    {{fixed64, V}, Rest};
value(2, _Number, Bin) ->
    {Len, Rest} = read_varint(Bin),
    <<V:Len/binary, Rest1/binary>> = Rest,
    {{bytes, V}, Rest1};
value(3, Number, Bin) ->
    {Contents, Rest} = group(Bin, Number, 0),
    {{group, Contents}, Rest};
value(5, _Number, <<V:4/binary, Rest/binary>>) ->
    {{fixed32, V}, Rest}.

%% The contents of a group, up to the end tag of its number.
group(Bin, Number, Offset) ->
    <<_:Offset/binary, At/binary>> = Bin,
    {Key, Rest} = read_varint(At),
    case Key band 7 of
        4 when Key bsr 3 =:= Number ->
            <<Contents:Offset/binary, _/binary>> = Bin,
            {Contents, Rest};
        Type ->
            {_, Rest1} = value(Type, Key bsr 3, Rest),
            group(Bin, Number, byte_size(Bin) - byte_size(Rest1))
    end.

%% @doc The fields of an encoded message by number, or an error if it is
%% malformed.
-spec index(binary()) -> {ok, index()} | error.
index(Bin) ->
    try index(Bin, #{}, false) of
        {Index, false} -> {ok, Index};
        {Index, true} -> {ok, maps:map(fun(_, Values) -> lists:reverse(Values) end, Index)}
    catch
        error:_ -> error
    end.

%% The fields by number in one pass, each number's values last first, and
%% whether a number has more than one, which need reversing.
index(<<>>, Acc, Repeated) ->
    {Acc, Repeated};
index(Bin, Acc, Repeated) ->
    {Key, Rest} = read_varint(Bin),
    Number = Key bsr 3,
    true = Number > 0,
    {Value, Rest1} = value(Key band 7, Number, Rest),
    case Acc of
        #{Number := Values} -> index(Rest1, Acc#{Number := [Value | Values]}, true);
        #{} -> index(Rest1, Acc#{Number => [Value]}, Repeated)
    end.

read_varint(<<0:1, B:7, Rest/binary>>) ->
    {B, Rest};
read_varint(Bin) ->
    read_varint(Bin, 0, 0).

read_varint(<<1:1, B:7, Rest/binary>>, Shift, Acc) when Shift < 63 ->
    read_varint(Rest, Shift + 7, Acc bor (B bsl Shift));
read_varint(<<0:1, B:7, Rest/binary>>, Shift, Acc) ->
    {(Acc bor (B bsl Shift)) band ?MASK64, Rest}.

%% @doc Decodes a scalar value of `Type' from its raw form, or `error' if
%% the wire type does not suit it.
-spec decode(scalar_type(), raw()) -> {ok, term()} | error.
decode(Type, {varint, V}) ->
    case Type of
        int64 -> {ok, signed(V, 64)};
        int32 -> {ok, signed(V band ?MASK32, 32)};
        enum -> {ok, signed(V band ?MASK32, 32)};
        uint64 -> {ok, V};
        uint32 -> {ok, V band ?MASK32};
        bool -> {ok, V =/= 0};
        sint64 -> {ok, unzigzag(V)};
        sint32 -> {ok, unzigzag(V band ?MASK32)};
        _ -> error
    end;
decode(Type, {fixed64, <<V:64/little>> = B}) ->
    case Type of
        fixed64 -> {ok, V};
        sfixed64 -> {ok, signed(V, 64)};
        double -> {ok, double(B)};
        _ -> error
    end;
decode(Type, {fixed32, <<V:32/little>> = B}) ->
    case Type of
        fixed32 -> {ok, V};
        sfixed32 -> {ok, signed(V, 32)};
        float -> {ok, float32(B)};
        _ -> error
    end;
decode(Type, {bytes, B}) when Type =:= string; Type =:= bytes ->
    {ok, B};
decode(_Type, _Raw) ->
    error.

%% @doc The values of a packed repeated field's payload.
-spec decode_packed(scalar_type(), binary()) -> {ok, [term()]} | error.
decode_packed(Type, Bin) ->
    try
        {ok, packed(scalar_wire_type(Type), Type, Bin, [])}
    catch
        error:_ -> error
    end.

packed(_WireType, _Type, <<>>, Acc) ->
    lists:reverse(Acc);
packed(WireType, Type, Bin, Acc) ->
    {Raw, Rest} = value(WireType, 1, Bin),
    {ok, V} = decode(Type, Raw),
    packed(WireType, Type, Rest, [V | Acc]).

signed(V, Bits) ->
    case V bsr (Bits - 1) of
        0 -> V;
        _ -> V - (1 bsl Bits)
    end.

unzigzag(V) when V band 1 =:= 0 -> V bsr 1;
unzigzag(V) -> -((V + 1) bsr 1).

%% Doubles and floats, with NaN and the infinities, which Erlang floats
%% cannot hold, as atoms.
double(<<V:64/little>> = B) ->
    case (V bsr 52) band 16#7FF of
        16#7FF ->
            non_finite(V band ((1 bsl 52) - 1), V bsr 63);
        _ ->
            <<F:64/little-float>> = B,
            F
    end.

float32(<<V:32/little>> = B) ->
    case (V bsr 23) band 16#FF of
        16#FF ->
            non_finite(V band ((1 bsl 23) - 1), V bsr 31);
        _ ->
            <<F:32/little-float>> = B,
            F
    end.

non_finite(0, 0) -> infinity;
non_finite(0, 1) -> '-infinity';
non_finite(_Mantissa, _Sign) -> nan.

%%% Writing

%% @doc A field of number `Number' with the scalar value `Value' of `Type'.
-spec encode(pos_integer(), scalar_type(), term()) -> iodata().
encode(Number, Type, Value) ->
    [tag(Number, scalar_wire_type(Type)), payload(Type, Value)].

%% @doc A packed repeated field.
-spec encode_packed(pos_integer(), scalar_type(), [term()]) -> iodata().
encode_packed(_Number, _Type, []) ->
    [];
encode_packed(Number, Type, Values) ->
    length_delimited(Number, [payload(Type, V) || V <- Values]).

%% @doc A length-delimited field.
-spec length_delimited(pos_integer(), iodata()) -> iodata().
length_delimited(Number, Payload) ->
    [tag(Number, 2), varint(iolist_size(Payload)), Payload].

%% @doc A field's tag.
-spec tag(pos_integer(), 0..5) -> binary().
tag(Number, WireType) ->
    varint((Number bsl 3) bor WireType).

%% @doc The wire type of a scalar type.
-spec scalar_wire_type(scalar_type()) -> 0 | 1 | 2 | 5.
scalar_wire_type(T) when T =:= double; T =:= fixed64; T =:= sfixed64 -> 1;
scalar_wire_type(T) when T =:= float; T =:= fixed32; T =:= sfixed32 -> 5;
scalar_wire_type(T) when T =:= string; T =:= bytes -> 2;
scalar_wire_type(_) -> 0.

payload(T, V) when T =:= int64; T =:= int32; T =:= enum -> varint(V band ?MASK64);
payload(T, V) when T =:= uint64; T =:= uint32 -> varint(V);
payload(bool, V) -> varint(bool_int(V));
payload(T, V) when T =:= sint64; T =:= sint32 -> varint(zigzag(V));
payload(fixed64, V) -> <<V:64/little>>;
payload(sfixed64, V) -> <<V:64/little-signed>>;
payload(fixed32, V) -> <<V:32/little>>;
payload(sfixed32, V) -> <<V:32/little-signed>>;
payload(double, nan) -> <<0, 0, 0, 0, 0, 0, 16#F8, 16#7F>>;
payload(double, infinity) -> <<0, 0, 0, 0, 0, 0, 16#F0, 16#7F>>;
payload(double, '-infinity') -> <<0, 0, 0, 0, 0, 0, 16#F0, 16#FF>>;
payload(double, V) -> <<V:64/little-float>>;
payload(float, nan) -> <<0, 0, 16#C0, 16#7F>>;
payload(float, infinity) -> <<0, 0, 16#80, 16#7F>>;
payload(float, '-infinity') -> <<0, 0, 16#80, 16#FF>>;
payload(float, V) -> float32_payload(V);
payload(T, V) when T =:= string; T =:= bytes -> [varint(byte_size(V)), V].

bool_int(true) -> 1;
bool_int(false) -> 0.

%% A float's bytes, which overflow to an infinity.
float32_payload(V) ->
    try
        <<V:32/little-float>>
    catch
        error:badarg when V > 0 -> payload(float, infinity);
        error:badarg -> payload(float, '-infinity')
    end.

zigzag(V) when V >= 0 -> V bsl 1;
zigzag(V) -> ((-V) bsl 1) - 1.

%% @doc A base-128 varint.
-spec varint(non_neg_integer()) -> binary().
varint(V) when V < 16#80 -> <<V>>;
varint(V) -> <<1:1, (V band 16#7F):7, (varint(V bsr 7))/binary>>.
