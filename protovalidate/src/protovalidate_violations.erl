%% @doc Violations: the rules a message broke, as the maps gpb decodes
%% `buf.validate.Violation' into (strings as binaries, enums as atoms,
%% unset fields left out), so that a gpb module generated from
%% `buf/validate/validate.proto', or TrevRPC's `trevrpc_violations', reads
%% and writes the same terms.
-module(protovalidate_violations).

-export([encode/1]).

-export_type([violation/0, field_path/0, element/0, field_type/0, subscript/0]).

%% A broken rule: the field it applies to (none for a rule on the message
%% itself), the path of the rule within `buf.validate''s rules, its ID, a
%% message saying what broke it, and, for a rule on a map field, whether it
%% applies to the key rather than the value.
-type violation() :: #{
    field => field_path(),
    rule => field_path(),
    rule_id => binary(),
    message => binary(),
    for_key => boolean()
}.

-type field_path() :: #{elements => [element()]}.

%% One step of a field path: a field, with the index or key of a repeated
%% or map field's item.
-type element() :: #{
    field_number => integer(),
    field_name => binary(),
    field_type => field_type(),
    key_type => field_type(),
    value_type => field_type(),
    subscript => subscript()
}.

-type field_type() ::
    'TYPE_DOUBLE'
    | 'TYPE_FLOAT'
    | 'TYPE_INT64'
    | 'TYPE_UINT64'
    | 'TYPE_INT32'
    | 'TYPE_FIXED64'
    | 'TYPE_FIXED32'
    | 'TYPE_BOOL'
    | 'TYPE_STRING'
    | 'TYPE_GROUP'
    | 'TYPE_MESSAGE'
    | 'TYPE_BYTES'
    | 'TYPE_UINT32'
    | 'TYPE_ENUM'
    | 'TYPE_SFIXED32'
    | 'TYPE_SFIXED64'
    | 'TYPE_SINT32'
    | 'TYPE_SINT64'.

-type subscript() ::
    {index, non_neg_integer()}
    | {bool_key, boolean()}
    | {int_key, integer()}
    | {uint_key, non_neg_integer()}
    | {string_key, binary()}.

%% @doc Violations encoded as a `buf.validate.Violations' message.
-spec encode([violation()]) -> binary().
encode(Violations) ->
    iolist_to_binary([length_delimited(1, violation(V)) || V <- Violations]).

%% Violation: rule_id 2, message 3, for_key 4, field 5, rule 6.
violation(V) ->
    [
        optional(V, field, fun(P) -> length_delimited(5, path(P)) end),
        optional(V, rule, fun(P) -> length_delimited(6, path(P)) end),
        optional(V, rule_id, fun(S) -> cel_expr_pb_wire:encode(2, string, S) end),
        optional(V, message, fun(S) -> cel_expr_pb_wire:encode(3, string, S) end),
        optional(V, for_key, fun(B) -> cel_expr_pb_wire:encode(4, bool, B) end)
    ].

%% FieldPath: elements 1.
path(#{elements := Elements}) ->
    [length_delimited(1, element(E)) || E <- Elements];
path(_) ->
    [].

%% FieldPathElement: field_number 1, field_name 2, field_type 3, key_type
%% 4, value_type 5, and the subscript: index 6, bool_key 7, int_key 8,
%% uint_key 9, string_key 10.
element(E) ->
    [
        optional(E, field_number, fun(N) -> cel_expr_pb_wire:encode(1, int32, N) end),
        optional(E, field_name, fun(S) -> cel_expr_pb_wire:encode(2, string, S) end),
        optional(E, field_type, fun(T) -> cel_expr_pb_wire:encode(3, enum, type_number(T)) end),
        optional(E, key_type, fun(T) -> cel_expr_pb_wire:encode(4, enum, type_number(T)) end),
        optional(E, value_type, fun(T) -> cel_expr_pb_wire:encode(5, enum, type_number(T)) end),
        optional(E, subscript, fun subscript/1)
    ].

subscript({index, I}) -> cel_expr_pb_wire:encode(6, uint64, I);
subscript({bool_key, B}) -> cel_expr_pb_wire:encode(7, bool, B);
subscript({int_key, I}) -> cel_expr_pb_wire:encode(8, int64, I);
subscript({uint_key, U}) -> cel_expr_pb_wire:encode(9, uint64, U);
subscript({string_key, S}) -> cel_expr_pb_wire:encode(10, string, S).

optional(Map, Key, Encode) ->
    case maps:find(Key, Map) of
        {ok, Value} -> Encode(Value);
        error -> []
    end.

length_delimited(Number, Payload) ->
    cel_expr_pb_wire:length_delimited(Number, Payload).

type_number('TYPE_DOUBLE') -> 1;
type_number('TYPE_FLOAT') -> 2;
type_number('TYPE_INT64') -> 3;
type_number('TYPE_UINT64') -> 4;
type_number('TYPE_INT32') -> 5;
type_number('TYPE_FIXED64') -> 6;
type_number('TYPE_FIXED32') -> 7;
type_number('TYPE_BOOL') -> 8;
type_number('TYPE_STRING') -> 9;
type_number('TYPE_GROUP') -> 10;
type_number('TYPE_MESSAGE') -> 11;
type_number('TYPE_BYTES') -> 12;
type_number('TYPE_UINT32') -> 13;
type_number('TYPE_ENUM') -> 14;
type_number('TYPE_SFIXED32') -> 15;
type_number('TYPE_SFIXED64') -> 16;
type_number('TYPE_SINT32') -> 17;
type_number('TYPE_SINT64') -> 18;
type_number(N) when is_integer(N) -> N.
