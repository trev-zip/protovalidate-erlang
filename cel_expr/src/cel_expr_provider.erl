%% @doc Type providers: how expressions see protobuf messages.
%%
%% `cel_expr' knows no message representation of its own. A message is
%% `{message, TypeName, Raw}', where `Raw' is whatever the provider that
%% made it reads: a provider is a module implementing this behaviour and
%% its state, `{Module, State}'. It reads fields, tests their presence,
%% creates messages, names the message types and enum values that
%% expressions may refer to, and compares messages.
%%
%% A field's value must be a CEL value (see {@link cel_expr_value}): a
%% nested message is another `{message, TypeName, Raw}', a repeated field a
%% list, a map field a map, an enum an int, and the well-known types
%% (wrappers, `Timestamp', `Duration', `Struct', `Value', `ListValue', `Any')
%% the values they stand for.
-module(cel_expr_provider).

-export([field/4, has_field/4, new_message/3, find_type/2, find_enum_value/2, equal/4, field_type/3]).

-export_type([provider/0]).

-type provider() :: {module(), term()} | undefined.

%% The value of the field `Field' of a message, or `error' if its type has
%% no such field.
-callback field(State :: term(), TypeName :: binary(), Raw :: term(), Field :: binary()) ->
    {ok, cel_expr_value:value()} | error.

%% Whether a message has the field `Field' set, as `has()' tests it, or
%% `error' if its type has no such field.
-callback has_field(State :: term(), TypeName :: binary(), Raw :: term(), Field :: binary()) ->
    boolean() | error.

%% A new message of the type `TypeName' with the fields given.
-callback new_message(State :: term(), TypeName :: binary(), [{binary(), cel_expr_value:value()}]) ->
    {ok, cel_expr_value:value()} | {error, binary()}.

%% Whether `Name' is the full name of a message type.
-callback find_type(State :: term(), Name :: binary()) -> boolean().

%% The number of the enum value whose full name is `Name'.
-callback find_enum_value(State :: term(), Name :: binary()) -> {ok, integer()} | error.

%% Whether two messages of the type `TypeName' are equal.
-callback equal(State :: term(), TypeName :: binary(), A :: term(), B :: term()) -> boolean().

%% The CEL type of the field `Field' of messages of the type `TypeName', for
%% the type checker, or `error' if the type has no such field. Without it,
%% the checker takes every field as `dyn'.
-callback field_type(State :: term(), TypeName :: binary(), Field :: binary()) ->
    {ok, cel_expr_types:type()} | error.

-optional_callbacks([field_type/3]).

%% @doc The type of a field, or `error' if the type has no such field.
-spec field_type(provider(), binary(), binary()) -> {ok, cel_expr_types:type()} | error.
field_type({Module, State}, Type, Field) ->
    _ = code:ensure_loaded(Module),
    case erlang:function_exported(Module, field_type, 3) of
        true -> Module:field_type(State, Type, Field);
        false -> {ok, dyn}
    end;
field_type(undefined, _Type, _Field) ->
    {ok, dyn}.

%% @doc A field of a message, or an error if its type has no such field.
-spec field(provider(), binary(), term(), binary()) -> cel_expr_value:value().
field({Module, State}, Type, Raw, Field) ->
    case Module:field(State, Type, Raw, Field) of
        {ok, Value} -> Value;
        error -> no_such_field(Field)
    end;
field(undefined, Type, _Raw, _Field) ->
    no_provider(Type).

%% @doc Whether a message has a field set, or an error if its type has no
%% such field.
-spec has_field(provider(), binary(), term(), binary()) -> boolean().
has_field({Module, State}, Type, Raw, Field) ->
    case Module:has_field(State, Type, Raw, Field) of
        error -> no_such_field(Field);
        Has -> Has
    end;
has_field(undefined, Type, _Raw, _Field) ->
    no_provider(Type).

%% @doc A new message, or an error.
-spec new_message(provider(), binary(), [{binary(), cel_expr_value:value()}]) ->
    cel_expr_value:value().
new_message({Module, State}, Type, Fields) ->
    case Module:new_message(State, Type, Fields) of
        {ok, Message} -> Message;
        {error, Message} -> cel_expr_value:error(Message)
    end;
new_message(undefined, Type, _Fields) ->
    no_provider(Type).

%% @doc Whether `Name' is a message type.
-spec find_type(provider(), binary()) -> boolean().
find_type({Module, State}, Name) -> Module:find_type(State, Name);
find_type(undefined, _Name) -> false.

%% @doc The number of an enum value.
-spec find_enum_value(provider(), binary()) -> {ok, integer()} | error.
find_enum_value({Module, State}, Name) -> Module:find_enum_value(State, Name);
find_enum_value(undefined, _Name) -> error.

%% @doc Whether two messages of one type are equal.
-spec equal(provider(), binary(), term(), term()) -> boolean().
equal({Module, State}, Type, A, B) -> Module:equal(State, Type, A, B);
equal(undefined, _Type, A, B) -> A =:= B.

-spec no_such_field(binary()) -> no_return().
no_such_field(Field) ->
    cel_expr_value:error(<<"no such field: ", Field/binary>>).

-spec no_provider(binary()) -> no_return().
no_provider(Type) ->
    cel_expr_value:error(<<"no type provider for message ", Type/binary>>).
