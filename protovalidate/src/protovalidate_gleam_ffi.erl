%% @private The Gleam binding's calls into protovalidate: violations, the
%% maps gpb decodes `buf.validate.Violation' into, as Gleam records, which
%% are tuples tagged with their constructor's name in snake case (an
%% `Option' is `none' or `{some, X}', `Nil' is `nil').
-module(protovalidate_gleam_ffi).

-export([from_provider/1, new_with_regex/2, validate/2]).

-type option(T) :: none | {some, T}.

%% `protovalidate/violation.FieldType'.
-type field_type() :: atom() | {unknown_type, integer()}.

%% `protovalidate/violation.FieldPathElement'.
-type element() ::
    {field_path_element, integer(), binary(), option(field_type()), option(field_type()),
        option(field_type()), option(protovalidate_violations:subscript())}.

%% `protovalidate/violation.Violation'.
-type violation() :: {violation, [element()], [element()], binary(), binary(), boolean()}.

%% `protovalidate/validator.Error'.
-type error() :: {invalid, [violation()]} | {compilation, binary()} | {runtime, binary()}.

-spec from_provider(cel_expr_provider:provider()) -> protovalidate:validator().
from_provider(Provider) ->
    {ok, Validator} = protovalidate:new(Provider),
    Validator.

-spec new_with_regex(binary() | cel_expr_provider:provider(), cel_expr_stdlib:regex_backend()) ->
    {ok, protovalidate:validator()} | {error, binary()}.
new_with_regex(Source, Regex) ->
    protovalidate:new(Source, #{regex => Regex}).

-spec validate(protovalidate:compiled(), binary()) -> {ok, nil} | {error, error()}.
validate(Compiled, Encoded) ->
    case protovalidate:validate(Compiled, Encoded) of
        ok -> {ok, nil};
        {error, {validation, Violations}} -> {error, {invalid, [violation(V) || V <- Violations]}};
        {error, {compilation, _} = Error} -> {error, Error};
        {error, {runtime, _} = Error} -> {error, Error}
    end.

violation(V) ->
    {violation, path(maps:get(field, V, #{})), path(maps:get(rule, V, #{})),
        maps:get(rule_id, V, <<>>), maps:get(message, V, <<>>), maps:get(for_key, V, false)}.

path(Path) ->
    [
        {field_path_element, maps:get(field_number, E, 0), maps:get(field_name, E, <<>>),
            field_type(field_type, E), field_type(key_type, E), field_type(value_type, E),
            case E of
                #{subscript := Subscript} -> {some, Subscript};
                #{} -> none
            end}
     || E <- maps:get(elements, Path, [])
    ].

%% gpb's atom for an enum value, such as `TYPE_STRING', as Gleam's
%% `TypeString', which is `type_string'.
field_type(Key, Element) ->
    case Element of
        #{Key := Atom} -> {some, binary_to_atom(string:lowercase(atom_to_binary(Atom)))};
        #{} -> none
    end.
