%% @doc The protobuf well-known types that CEL treats as its own values:
%% wrappers are their values, `Timestamp' and `Duration' are timestamps and
%% durations, and `Struct', `Value' and `ListValue' are maps, JSON values
%% and lists. Creating one with a message literal makes that value.
-module(cel_expr_wkt).

-export([is_wkt/1, new/2]).

-define(INT32_MIN, -16#80000000).
-define(INT32_MAX, 16#7FFFFFFF).
-define(UINT32_MAX, 16#FFFFFFFF).

%% @doc Whether `Name' is a well-known type that `cel_expr' creates itself.
-spec is_wkt(binary()) -> boolean().
is_wkt(<<"google.protobuf.", Name/binary>>) ->
    lists:member(Name, [
        <<"BoolValue">>,
        <<"BytesValue">>,
        <<"DoubleValue">>,
        <<"FloatValue">>,
        <<"Int32Value">>,
        <<"Int64Value">>,
        <<"StringValue">>,
        <<"UInt32Value">>,
        <<"UInt64Value">>,
        <<"Timestamp">>,
        <<"Duration">>,
        <<"Value">>,
        <<"Struct">>,
        <<"ListValue">>
    ]);
is_wkt(_) ->
    false.

%% @doc The value a message literal of a well-known type creates.
-spec new(binary(), [{binary(), cel_expr_value:value()}]) -> cel_expr_value:value().
new(<<"google.protobuf.", Name/binary>>, Fields) ->
    new_wkt(Name, Fields).

new_wkt(<<"BoolValue">>, Fields) ->
    wrapper(Fields, false, fun is_boolean/1);
new_wkt(<<"BytesValue">>, Fields) ->
    wrapper(Fields, {bytes, <<>>}, fun(V) -> element(1, V) =:= bytes end);
new_wkt(<<"DoubleValue">>, Fields) ->
    wrapper(Fields, 0.0, fun cel_expr_value:is_double/1);
new_wkt(<<"FloatValue">>, Fields) ->
    to_float32(wrapper(Fields, 0.0, fun cel_expr_value:is_double/1));
new_wkt(<<"Int32Value">>, Fields) ->
    Value = wrapper(Fields, 0, fun is_integer/1),
    Value >= ?INT32_MIN andalso Value =< ?INT32_MAX orelse range_error(<<"Int32Value">>),
    Value;
new_wkt(<<"Int64Value">>, Fields) ->
    wrapper(Fields, 0, fun is_integer/1);
new_wkt(<<"StringValue">>, Fields) ->
    wrapper(Fields, <<>>, fun is_binary/1);
new_wkt(<<"UInt32Value">>, Fields) ->
    {uint, N} = Value = wrapper(Fields, {uint, 0}, fun is_uint/1),
    N =< ?UINT32_MAX orelse range_error(<<"UInt32Value">>),
    Value;
new_wkt(<<"UInt64Value">>, Fields) ->
    wrapper(Fields, {uint, 0}, fun is_uint/1);
new_wkt(<<"Timestamp">>, Fields) ->
    {Seconds, Nanos} = seconds_and_nanos(Fields),
    Nanos >= 0 andalso Nanos < 1000000000 orelse range_error(<<"Timestamp">>),
    cel_expr_time:timestamp(Seconds * 1000000000 + Nanos);
new_wkt(<<"Duration">>, Fields) ->
    {Seconds, Nanos} = seconds_and_nanos(Fields),
    %% The nanos are within a second, with the seconds' sign.
    abs(Nanos) < 1000000000 andalso (Seconds * Nanos >= 0) orelse range_error(<<"Duration">>),
    cel_expr_time:duration(Seconds * 1000000000 + Nanos);
new_wkt(<<"Struct">>, Fields) ->
    case Fields of
        [] ->
            #{};
        [{<<"fields">>, Map}] when is_map(Map) ->
            lists:all(fun is_binary/1, maps:keys(Map)) orelse
                cel_expr_value:error(<<"google.protobuf.Struct keys must be strings">>),
            Map;
        _ ->
            bad_fields(<<"Struct">>, Fields)
    end;
new_wkt(<<"ListValue">>, Fields) ->
    case Fields of
        [] -> [];
        [{<<"values">>, List}] when is_list(List) -> List;
        _ -> bad_fields(<<"ListValue">>, Fields)
    end;
new_wkt(<<"Value">>, Fields) ->
    case Fields of
        [] -> null;
        [{<<"null_value">>, _}] -> null;
        [{<<"number_value">>, N}] -> number(N);
        [{<<"string_value">>, S}] when is_binary(S) -> S;
        [{<<"bool_value">>, B}] when is_boolean(B) -> B;
        [{<<"struct_value">>, M}] when is_map(M) -> M;
        [{<<"list_value">>, L}] when is_list(L) -> L;
        _ -> bad_fields(<<"Value">>, Fields)
    end.

wrapper([], Default, _IsType) ->
    Default;
wrapper([{<<"value">>, Value}], _Default, IsType) ->
    case IsType(Value) of
        true -> Value;
        false -> cel_expr_value:error(<<"wrapper value of the wrong type">>)
    end;
wrapper([{Field, _} | _], _Default, _IsType) ->
    cel_expr_value:error(<<"no such field: ", Field/binary>>).

is_uint({uint, _}) -> true;
is_uint(_) -> false.

seconds_and_nanos(Fields) ->
    lists:foldl(
        fun
            ({<<"seconds">>, S}, {_, N}) when is_integer(S) -> {S, N};
            ({<<"nanos">>, N}, {S, _}) when is_integer(N) -> {S, N};
            ({Field, _}, _) -> cel_expr_value:error(<<"no such field: ", Field/binary>>)
        end,
        {0, 0},
        Fields
    ).

number(N) ->
    case cel_expr_value:is_double(N) of
        true -> N;
        false -> cel_expr_value:error(<<"google.protobuf.Value number_value must be a double">>)
    end.

%% A double rounded to the nearest float, as a `FloatValue' holds it.
to_float32(Value) when is_float(Value) ->
    try <<Value:32/float>> of
        <<F:32/float>> -> F
    catch
        error:badarg when Value > 0 -> infinity;
        error:badarg -> '-infinity'
    end;
to_float32(Value) ->
    Value.

-spec range_error(binary()) -> no_return().
range_error(Type) ->
    cel_expr_value:error(<<"google.protobuf.", Type/binary, " value out of range">>).

-spec bad_fields(binary(), [{binary(), term()}]) -> no_return().
bad_fields(Type, _Fields) ->
    cel_expr_value:error(<<"invalid fields for google.protobuf.", Type/binary>>).
