%% @doc Compiles the `buf.validate' rules of a message type, and of the
%% types it contains, into plans that {@link protovalidate} evaluates, as
%% protovalidate-go's builder does.
%%
%% A plan per message type holds its message rules (CEL expressions, oneof
%% rules), its oneofs that are required, and a plan per field: whether it
%% is required, how it is ignored, and the evaluations of its value: CEL
%% programs (custom rules, and the standard rules' predefined expressions
%% with `rules' and `rule' bound as constants), nested messages, defined
%% enum values, Any type URLs, and the items of repeated and map fields.
%%
%% Rules that cannot be compiled are kept as errors in the plan of their
%% message or field, which validation reports when it reaches them. Types
%% that have nothing to check, however deep, are left out.
-module(protovalidate_compiler).

-export([compile/3]).

-export_type([plans/0, message_plan/0, value_plan/0, program/0]).

-type plans() :: #{binary() => message_plan()}.

-type message_plan() :: #{
    error := binary() | undefined,
    cel := [program()],
    oneofs := [{message_oneof, [binary()], boolean()} | {oneof, binary(), [binary()]}],
    fields := [field_plan()]
}.

-type field_plan() :: #{
    name := binary(),
    descriptor := cel_expr_pb_descriptor:field(),
    element := protovalidate_violations:element(),
    any := boolean(),
    required := boolean(),
    required_path := [protovalidate_violations:element()],
    ignore := 0 | 1 | 3,
    has_presence := boolean(),
    error := binary() | undefined,
    value := value_plan()
}.

-type value_plan() :: #{
    rules := [eval()],
    nested := [eval()],
    ignore_empty := boolean(),
    zero := cel_expr_value:value()
}.

-type element() :: protovalidate_violations:element() | undefined.

-type path() :: [protovalidate_violations:element()].

-type eval() ::
    {programs, element(), [protovalidate_violations:element()], [program()]}
    | {embedded, element(), binary()}
    | {defined_enum, element(), [protovalidate_violations:element()], [integer()]}
    | {any, element(), [protovalidate_violations:element()], {path(), [binary()]},
        {path(), [binary()]}}
    | {items, element(), [protovalidate_violations:element()], value_plan()}
    | {pairs, element(), [protovalidate_violations:element()],
        {protovalidate_violations:field_type(), protovalidate_violations:field_type()},
        value_plan(), value_plan()}.

%% `native' checks `this' natively (see {@link protovalidate_native}), so
%% that the program need not run.
-type program() :: #{
    program := cel_expr:program(),
    id := binary(),
    message := binary(),
    expression := binary(),
    path := [protovalidate_violations:element()],
    native := protovalidate_native:native() | undefined
}.

-record(c, {
    provider :: cel_expr_provider:provider(),
    pool :: cel_expr_pb_descriptor:pool(),
    env :: cel_expr:env(),
    asts = #{} :: #{binary() => term()},
    plans = #{} :: #{binary() => message_plan() | building}
}).

-define(FIELD_RULES, <<"buf.validate.FieldRules">>).
-define(IGNORE_IF_ZERO_VALUE, 1).
-define(IGNORE_ALWAYS, 3).

%% @doc The plans of the message type `Type' and the types it contains,
%% whose `matches' calls run on the `regex' backend.
-spec compile(cel_expr_provider:provider(), binary(), #{
    regex := cel_expr_stdlib:regex_backend()
}) -> {ok, plans()} | {error, binary()}.
compile(Provider, Type, #{regex := Regex}) ->
    Pool = cel_expr_pb:pool(Provider),
    case cel_expr_pb_descriptor:message(Pool, Type) of
        {ok, _} ->
            Env = #{
                provider => Provider,
                extensions => [strings],
                functions => protovalidate_lib:functions(Provider),
                regex => Regex
            },
            C = build(Type, #c{provider = Provider, pool = Pool, env = Env}),
            {ok, prune(C#c.plans)};
        error ->
            {error, <<"unknown message type: ", Type/binary>>}
    end.

%%% Messages

build(Type, #c{plans = Plans} = C) when is_map_key(Type, Plans) ->
    C;
build(Type, C0) ->
    C1 = C0#c{plans = (C0#c.plans)#{Type => building}},
    {ok, Desc} = cel_expr_pb_descriptor:message(C1#c.pool, Type),
    {Plan, C2} =
        try
            build_message(Desc, C1)
        catch
            throw:{?MODULE, Error} ->
                {#{error => Error, cel => [], oneofs => [], fields => []}, C1}
        end,
    C2#c{plans = (C2#c.plans)#{Type => Plan}}.

build_message(#{options := Options, fields := Fields, oneofs := Oneofs} = Desc, C0) ->
    MessageRules = extension(C0, Options, <<"buf.validate.MessageRules">>),
    Expressions = rules_of(C0, MessageRules),
    {Cel, C1} = compile_programs(
        Expressions, #{}, #{<<"this">> => {message, maps:get(name, Desc)}}, [], C0
    ),
    MessageOneofs = message_oneofs(C1, Desc, MessageRules),
    InMessageOneof = lists:append([Names || {message_oneof, Names, _} <- MessageOneofs]),
    RequiredOneofs = [
        {oneof, Name, [maps:get(name, F) || #{oneof := O} = F <- Fields, O =:= Name]}
     || {Name, OneofOptions} <- Oneofs,
        get(C1, extension(C1, OneofOptions, <<"buf.validate.OneofRules">>), <<"required">>, false) =:=
            true
    ],
    {FieldPlans, C2} = lists:mapfoldl(
        fun(Field, C) ->
            build_field(Field, lists:member(maps:get(name, Field), InMessageOneof), C)
        end,
        C1,
        Fields
    ),
    {
        #{
            error => undefined,
            cel => Cel,
            oneofs => MessageOneofs ++ RequiredOneofs,
            fields => FieldPlans
        },
        C2
    }.

%% A message's oneof rules: fields it names, which must exist, at most once
%% each.
message_oneofs(C, #{name := Type, by_name := ByName}, MessageRules) ->
    [
        begin
            Names = get(C, Rule, <<"fields">>, []),
            Names =/= [] orelse
                compile_error([
                    "at least one field must be specified in oneof rule for the message ", Type
                ]),
            length(lists:usort(Names)) =:= length(Names) orelse
                compile_error(["duplicate field in oneof rule for the message ", Type]),
            [
                is_map_key(N, ByName) orelse
                    compile_error(["field ", N, " not found in message ", Type])
             || N <- Names
            ],
            {message_oneof, Names, get(C, Rule, <<"required">>, false)}
        end
     || Rule <- get(C, MessageRules, <<"oneof">>, [])
    ].

%%% Fields

build_field(#{name := Name} = Field, InMessageOneof, C0) ->
    Rules0 = extension(C0, maps:get(options, Field), ?FIELD_RULES),
    %% A field in a message oneof rule is ignored when unset, unless its
    %% rules say otherwise.
    Ignore =
        case get(C0, Rules0, <<"ignore">>, 0) of
            0 when InMessageOneof, Rules0 =/= undefined ->
                case has(C0, Rules0, <<"ignore">>) of
                    true -> 0;
                    false -> ?IGNORE_IF_ZERO_VALUE
                end;
            I ->
                I
        end,
    Required = get(C0, Rules0, <<"required">>, false),
    Plan0 = #{
        name => Name,
        descriptor => Field,
        element => element(Field),
        any => is_any(Field),
        required => Required,
        required_path =>
            case Required of
                true -> [rules_element(C0, ?FIELD_RULES, <<"required">>)];
                false -> []
            end,
        ignore => Ignore,
        has_presence => maps:get(cardinality, Field) =:= singular andalso
            maps:get(presence, Field) =:= explicit,
        error => undefined,
        value => empty_value(Field, false, C0)
    },
    try build_value(Field, Rules0, Ignore, [], element(Field), C0) of
        {Value, C1} -> {Plan0#{value => Value}, C1}
    catch
        throw:{?MODULE, Error} -> {Plan0#{error => Error}, C0}
    end.

is_any(#{type := {message, <<"google.protobuf.Any">>}}) -> true;
is_any(_) -> false.

empty_value(Field, ForItems, C) ->
    #{rules => [], nested => [], ignore_empty => false, zero => zero(Field, ForItems, C)}.

%% The plan of a field's value, or of an item, key or value of it when
%% `Prefix' (the rule path to their rules) is not empty.
build_value(Field, Rules, Ignore, Prefix, Element, C0) ->
    ForItems = Prefix =/= [],
    Empty = empty_value(Field, ForItems, C0),
    case Ignore of
        ?IGNORE_ALWAYS ->
            {Empty, C0};
        _ ->
            Value0 = Empty#{ignore_empty => ForItems andalso Ignore =:= ?IGNORE_IF_ZERO_VALUE},
            This = this_type(Field, ForItems),
            {Value1, C1} = field_expressions(Rules, This, Prefix, Element, Value0, C0),
            {Value2, C2} = embedded(Field, ForItems, Element, Value1, C1),
            {Value3, C3} = standard_rules(
                Field, Rules, ForItems, This, Prefix, Element, Value2, C2
            ),
            {Value4, C4} = map_rules(Field, Rules, ForItems, Prefix, Element, Value3, C3),
            repeated_rules(Field, Rules, ForItems, Prefix, Element, Value4, C4)
    end.

%% The type of `this' in a field's rules: the field's, an item's, or a
%% wrapper's value's.
this_type(Field, ForItems) ->
    Items =
        case ForItems of
            true -> items;
            false -> field
        end,
    case cel_expr_pb:cel_type(Field, Items) of
        {wrapper, Primitive} -> Primitive;
        Type -> Type
    end.

%% The field's own CEL rules: `cel_expression' and `cel'.
field_expressions(undefined, _This, _Prefix, _Element, Value, C) ->
    {Value, C};
field_expressions(Rules, This, Prefix, Element, Value, C0) ->
    Shorthand = [
        #{id => E, message => <<>>, expression => E}
     || E <- get(C0, Rules, <<"cel_expression">>, [])
    ],
    Full = [rule(C0, R) || R <- get(C0, Rules, <<"cel">>, [])],
    {ShorthandPrograms, C1} = indexed_programs(Shorthand, <<"cel_expression">>, This, C0),
    {FullPrograms, C2} = indexed_programs(Full, <<"cel">>, This, C1),
    {add_rule({programs, Element, Prefix, ShorthandPrograms ++ FullPrograms}, Value), C2}.

%% Programs whose rule path is the FieldRules field and their index in it.
indexed_programs(Rules, FieldName, This, C0) ->
    Base = rules_element(C0, ?FIELD_RULES, FieldName),
    {Programs, C1} = compile_programs(Rules, #{}, #{<<"this">> => This}, [], C0),
    {[P#{path => [Base#{subscript => {index, I}}]} || {I, P} <- lists:enumerate(0, Programs)], C1}.

%% A nested message's own rules.
embedded(#{type := {message, Type}} = Field, ForItems, Element, Value, C) when
    ForItems orelse map_get(cardinality, Field) =:= singular
->
    case cel_expr_wkt:is_wkt(Type) orelse Type =:= <<"google.protobuf.Any">> of
        true -> {Value, C};
        false -> {add_nested({embedded, Element, Type}, Value), build(Type, C)}
    end;
embedded(_Field, _ForItems, _Element, Value, C) ->
    {Value, C}.

%% The rules of the type-specific rules message that FieldRules sets.
standard_rules(_Field, undefined, _ForItems, _This, _Prefix, _Element, Value, C) ->
    {Value, C};
standard_rules(Field, Rules, ForItems, This, Prefix, Element, Value, C0) ->
    case set_type_rules(C0, Rules) of
        none ->
            {Value, C0};
        Set ->
            Expected = expected_rules(Field, ForItems),
            check_expected(Field, Expected, Set),
            TypeRules = get(C0, Rules, Set, undefined),
            SetElement = rules_element(C0, ?FIELD_RULES, Set),
            Value1 = native_rules(Field, Set, TypeRules, Prefix, Element, SetElement, Value, C0),
            {Programs, C1} = predefined_programs(Set, TypeRules, SetElement, This, C0),
            {add_rule({programs, Element, Prefix, Programs}, Value1), C1}
    end.

%% The member of FieldRules' `type' oneof that is set, if one is.
set_type_rules(C, {message, Type, Raw}) ->
    {ok, #{fields := Fields}} = cel_expr_pb_descriptor:message(C#c.pool, Type),
    Index = cel_expr_pb:wire_index({message, Type, Raw}),
    case
        [Name || #{name := Name, number := N, oneof := <<"type">>} <- Fields, is_map_key(N, Index)]
    of
        [] -> none;
        Names -> lists:last(Names)
    end.

%% The FieldRules member a field's type takes, or `none' for a message
%% type that takes none.
expected_rules(#{type := {map, _, _}}, false) ->
    <<"map">>;
expected_rules(#{cardinality := repeated}, false) ->
    <<"repeated">>;
expected_rules(#{type := {message, Type}}, _ForItems) ->
    case Type of
        <<"google.protobuf.Any">> -> <<"any">>;
        <<"google.protobuf.Duration">> -> <<"duration">>;
        <<"google.protobuf.Timestamp">> -> <<"timestamp">>;
        <<"google.protobuf.FieldMask">> -> <<"field_mask">>;
        <<"google.protobuf.", Wrapper/binary>> -> wrapper_rules(Wrapper);
        _ -> none
    end;
expected_rules(#{type := {enum, _}}, _ForItems) ->
    <<"enum">>;
expected_rules(#{type := Scalar}, _ForItems) ->
    atom_to_binary(Scalar).

wrapper_rules(<<"BoolValue">>) -> <<"bool">>;
wrapper_rules(<<"BytesValue">>) -> <<"bytes">>;
wrapper_rules(<<"DoubleValue">>) -> <<"double">>;
wrapper_rules(<<"FloatValue">>) -> <<"float">>;
wrapper_rules(<<"Int32Value">>) -> <<"int32">>;
wrapper_rules(<<"Int64Value">>) -> <<"int64">>;
wrapper_rules(<<"StringValue">>) -> <<"string">>;
wrapper_rules(<<"UInt32Value">>) -> <<"uint32">>;
wrapper_rules(<<"UInt64Value">>) -> <<"uint64">>;
wrapper_rules(_) -> none.

check_expected(Field, none, Set) ->
    compile_error([
        "mismatched message rules, \"buf.validate.FieldRules.",
        Set,
        "\" is not a valid rule for field \"",
        field_name(Field),
        "\""
    ]);
check_expected(_Field, Set, Set) ->
    ok;
check_expected(Field, Expected, Set) ->
    compile_error([
        "expected rule \"buf.validate.FieldRules.",
        Expected,
        "\", got \"buf.validate.FieldRules.",
        Set,
        "\" on field \"",
        field_name(Field),
        "\""
    ]).

field_name(#{name := Name}) -> Name.

%% The rules implemented natively, as they have no expressions: enums'
%% `defined_only', and Any's `in' and `not_in'.
native_rules(#{type := {enum, Enum}}, <<"enum">>, TypeRules, Prefix, Element, SetElement, Value, C) ->
    case get(C, TypeRules, <<"defined_only">>, false) of
        true ->
            {ok, #{values := Values}} = cel_expr_pb_descriptor:enum(C#c.pool, Enum),
            Path = [SetElement, rules_element(C, <<"buf.validate.EnumRules">>, <<"defined_only">>)],
            add_rule({defined_enum, Element, Prefix ++ Path, [N || {_, N} <- Values]}, Value);
        false ->
            Value
    end;
native_rules(_Field, <<"any">>, TypeRules, Prefix, Element, SetElement, Value, C) ->
    In = get(C, TypeRules, <<"in">>, []),
    NotIn = get(C, TypeRules, <<"not_in">>, []),
    case In =:= [] andalso NotIn =:= [] of
        true ->
            Value;
        false ->
            InPath = [SetElement, rules_element(C, <<"buf.validate.AnyRules">>, <<"in">>)],
            NotInPath = [SetElement, rules_element(C, <<"buf.validate.AnyRules">>, <<"not_in">>)],
            add_rule({any, Element, Prefix, {InPath, In}, {NotInPath, NotIn}}, Value)
    end;
native_rules(_Field, _Set, _TypeRules, _Prefix, _Element, _SetElement, Value, _C) ->
    Value.

%% The programs of the predefined expressions of each rule set in a
%% type-specific rules message, in field order, then extensions in number
%% order, with the message as `rules' and the rule's value as `rule', and
%% their native predicates.
predefined_programs(SetName, {message, Type, Raw} = TypeRules, SetElement, This, C0) ->
    {ok, #{fields := Fields, by_number := ByNumber}} = cel_expr_pb_descriptor:message(
        C0#c.pool, Type
    ),
    Index = cel_expr_pb:wire_index(TypeRules),
    Extensions = lists:sort(
        fun(#{number := A}, #{number := B}) -> A =< B end,
        [
            X
         || #{number := N} = X <- cel_expr_pb_descriptor:extensions(C0#c.pool, Type),
            is_map_key(N, Index)
        ]
    ),
    Known = maps:merge(ByNumber, maps:from_list([{N, X} || #{number := N} = X <- Extensions])),
    case [N || N := _ <- Index, not is_map_key(N, Known)] of
        [] -> ok;
        _ -> compile_error(["unknown rules in ", Type])
    end,
    Set = [F || #{name := Name} = F <- Fields, has(C0, TypeRules, Name)] ++ Extensions,
    lists:foldl(
        fun(RuleField, {Acc, C}) ->
            case predefined(C, RuleField) of
                [] ->
                    {Acc, C};
                Predefined ->
                    Name = maps:get(full_name, RuleField, maps:get(name, RuleField)),
                    RuleValue = cel_expr_provider:field(C#c.provider, Type, Raw, Name),
                    Constants = #{<<"rules">> => TypeRules, <<"rule">> => RuleValue},
                    {ok, RuleType} = cel_expr_provider:field_type(C#c.provider, Type, Name),
                    Vars = #{
                        <<"this">> => This, <<"rules">> => {message, Type}, <<"rule">> => RuleType
                    },
                    Path = [SetElement, element(RuleField)],
                    {Programs, C1} = compile_programs(Predefined, Constants, Vars, Path, C),
                    Get = fun(Other) ->
                        case has(C, TypeRules, Other) of
                            true -> get(C, TypeRules, Other, undefined);
                            false -> undefined
                        end
                    end,
                    Regex = maps:get(regex, C#c.env, re),
                    Native = fun(Id) ->
                        protovalidate_native:native(SetName, Name, RuleValue, Get, Regex, Id)
                    end,
                    {Acc ++ [P#{native := Native(Id)} || #{id := Id} = P <- Programs], C1}
            end
        end,
        {[], C0},
        Set
    ).

%% The expressions a rule field defines (its `buf.validate.predefined'
%% option).
predefined(C, #{options := Options}) ->
    [
        rule(C, R)
     || R <- get(C, extension(C, Options, <<"buf.validate.PredefinedRules">>), <<"cel">>, [])
    ].

%% A map's keys' and values' rules.
map_rules(#{type := {map, Key, Val}}, Rules, false, Prefix, Element, Value, C0) ->
    MapRules = get(C0, Rules, <<"map">>, undefined),
    MapElement = rules_element(C0, ?FIELD_RULES, <<"map">>),
    {KeyPlan, C1} = nested_value(
        Key, MapRules, <<"keys">>, MapElement, <<"buf.validate.MapRules">>, C0
    ),
    {ValuePlan, C2} = nested_value(
        Val, MapRules, <<"values">>, MapElement, <<"buf.validate.MapRules">>, C1
    ),
    Types = {field_type(Key), field_type(Val)},
    {add_rule({pairs, Element, Prefix, Types, KeyPlan, ValuePlan}, Value), C2};
map_rules(_Field, _Rules, _ForItems, _Prefix, _Element, Value, C) ->
    {Value, C}.

%% A repeated field's items' rules.
repeated_rules(#{type := {map, _, _}}, _Rules, _ForItems, _Prefix, _Element, Value, C) ->
    {Value, C};
repeated_rules(#{cardinality := repeated} = Field, Rules, false, Prefix, Element, Value, C0) ->
    RepeatedRules = get(C0, Rules, <<"repeated">>, undefined),
    RepeatedElement = rules_element(C0, ?FIELD_RULES, <<"repeated">>),
    {ItemPlan, C1} = nested_value(
        Field, RepeatedRules, <<"items">>, RepeatedElement, <<"buf.validate.RepeatedRules">>, C0
    ),
    {add_rule({items, Element, Prefix, ItemPlan}, Value), C1};
repeated_rules(_Field, _Rules, _ForItems, _Prefix, _Element, Value, C) ->
    {Value, C}.

%% The plan of a map's keys or values, or a list's items, whose rules are
%% the FieldRules in `Member' of `Parent'.
nested_value(Field, Parent, Member, ParentElement, ParentType, C) ->
    Rules = get(C, Parent, Member, undefined),
    Prefix = [ParentElement, rules_element(C, ParentType, Member)],
    build_value(Field, Rules, get(C, Rules, <<"ignore">>, 0), Prefix, undefined, C).

add_rule({programs, _, _, []}, Value) -> Value;
add_rule(Eval, #{rules := Rules} = Value) -> Value#{rules := Rules ++ [Eval]}.

add_nested(Eval, #{nested := Nested} = Value) -> Value#{nested := Nested ++ [Eval]}.

%% The value an item, key or value is compared with to ignore it when it
%% is the zero value.
zero(#{type := {map, _, _}}, false, _C) ->
    #{};
zero(#{cardinality := repeated}, false, _C) ->
    [];
zero(#{type := {message, <<"google.protobuf.Any">>}}, _ForItems, _C) ->
    null;
zero(#{type := {message, Type}}, _ForItems, C) ->
    case cel_expr_wkt:is_wkt(Type) of
        true ->
            wkt_zero(Type);
        false ->
            {ok, Empty} = cel_expr_pb:message(C#c.provider, Type, <<>>),
            Empty
    end;
zero(#{type := {enum, _}}, _ForItems, _C) ->
    0;
zero(#{type := Type}, _ForItems, _C) ->
    scalar_zero(Type).

wkt_zero(<<"google.protobuf.Timestamp">>) ->
    {timestamp, 0};
wkt_zero(<<"google.protobuf.Duration">>) ->
    {duration, 0};
wkt_zero(<<"google.protobuf.Struct">>) ->
    #{};
wkt_zero(<<"google.protobuf.ListValue">>) ->
    [];
wkt_zero(<<"google.protobuf.Value">>) ->
    null;
wkt_zero(<<"google.protobuf.", Wrapper/binary>>) ->
    scalar_zero(binary_to_atom(wrapper_rules(Wrapper))).

scalar_zero(T) when T =:= double; T =:= float -> 0.0;
scalar_zero(T) when T =:= uint32; T =:= uint64; T =:= fixed32; T =:= fixed64 -> {uint, 0};
scalar_zero(bool) -> false;
scalar_zero(string) -> <<>>;
scalar_zero(bytes) -> {bytes, <<>>};
scalar_zero(_) -> 0.

%%% Programs

%% Compiles rules' expressions: type-checked with `Vars', and `now', and
%% planned with `Constants' bound, with each program's rule path `Path'.
%% Programs that planning finds always pass, as the standard rules' do
%% when other rules decide them, are left out.
compile_programs(Rules, Constants, Vars, Path, C0) ->
    {Programs, C} = lists:foldl(
        fun(#{id := Id, expression := Expression} = Rule, {Acc, C}) ->
            {Ast, C1} = parse(Expression, Id, C),
            check(Ast, Expression, Id, Vars, C1),
            Program = cel_expr_eval:plan(Ast, (C1#c.env)#{constants => Constants}),
            case cel_expr_eval:folded(Program) of
                {ok, Pass} when Pass =:= true; Pass =:= <<>> ->
                    {Acc, C1};
                _ ->
                    {[Rule#{program => Program, path => Path, native => undefined} | Acc], C1}
            end
        end,
        {[], C0},
        Rules
    ),
    {lists:reverse(Programs), C}.

%% Checks that an expression's types are right, and that it gives a bool
%% or a string.
check(Ast, Expression, Id, Vars, #c{env = Env}) ->
    CheckEnv = Env#{
        variables => Vars#{<<"now">> => timestamp},
        function_types => protovalidate_lib:function_types()
    },
    case cel_expr:check(Ast, CheckEnv) of
        {ok, #{output := Output}} ->
            lists:member(Output, [bool, string, dyn, any, {wrapper, bool}, {wrapper, string}]) orelse
                compile_error([
                    "expression ",
                    Id,
                    " outputs ",
                    cel_expr_types:format(Output),
                    ", wanted either bool or string"
                ]);
        {error, [Error | _]} ->
            compile_error([
                "failed to compile expression ", Id, ": ", cel_expr:format_error(Expression, Error)
            ])
    end.

%% An expression's parse, which each rule field's expressions share.
parse(Expression, Id, #c{asts = Asts} = C) ->
    case maps:find(Expression, Asts) of
        {ok, Ast} ->
            {Ast, C};
        error ->
            case cel_expr:parse(Expression) of
                {ok, Ast} ->
                    {Ast, C#c{asts = Asts#{Expression => Ast}}};
                {error, [Error | _]} ->
                    compile_error([
                        "failed to compile expression ",
                        Id,
                        ": ",
                        cel_expr:format_error(Expression, Error)
                    ])
            end
    end.

%% A buf.validate.Rule as a map.
rule(C, Rule) ->
    #{
        id => get(C, Rule, <<"id">>, <<>>),
        message => get(C, Rule, <<"message">>, <<>>),
        expression => get(C, Rule, <<"expression">>, <<>>)
    }.

%% A message's or field's CEL rules: shorthand expressions, then full ones.
rules_of(_C, undefined) ->
    [];
rules_of(C, Rules) ->
    [#{id => E, message => <<>>, expression => E} || E <- get(C, Rules, <<"cel_expression">>, [])] ++
        [rule(C, R) || R <- get(C, Rules, <<"cel">>, [])].

%%% Reading rules

%% The `buf.validate' rules message of the type `Type' in encoded options,
%% the extension 1159 (1160 for predefined rules), or `undefined'.
extension(_C, <<>>, _Type) ->
    undefined;
extension(C, Options, Type) ->
    Number =
        case Type of
            <<"buf.validate.PredefinedRules">> -> 1160;
            _ -> 1159
        end,
    {ok, Index} = cel_expr_pb_wire:index(Options),
    case maps:get(Number, Index, []) of
        [] ->
            undefined;
        Raws ->
            Bytes = iolist_to_binary([B || {bytes, B} <- Raws]),
            case cel_expr_pb:message(C#c.provider, Type, Bytes) of
                {ok, Message} -> Message;
                {error, Error} -> compile_error(["cannot read ", Type, ": ", Error])
            end
    end.

%% A field of a rules message, or `Default' for a missing message.
get(_C, undefined, _Name, Default) ->
    Default;
get(C, {message, Type, Raw}, Name, _Default) ->
    cel_expr_provider:field(C#c.provider, Type, Raw, Name).

has(_C, undefined, _Name) ->
    false;
has(C, {message, Type, Raw}, Name) ->
    cel_expr_provider:has_field(C#c.provider, Type, Raw, Name).

%% The path element of a field of a `buf.validate' message.
rules_element(C, Type, Name) ->
    {ok, Desc} = cel_expr_pb_descriptor:message(C#c.pool, Type),
    {ok, Field} = cel_expr_pb_descriptor:field(Desc, Name),
    element(Field).

%% A field's path element: its number, name (an extension's in brackets)
%% and type.
element(#{number := Number, name := Name} = Field) ->
    FieldName =
        case Field of
            #{full_name := Full} -> <<"[", Full/binary, "]">>;
            _ -> Name
        end,
    #{field_number => Number, field_name => FieldName, field_type => field_type(Field)}.

field_type(#{type := {map, _, _}}) -> 'TYPE_MESSAGE';
field_type(#{type := {message, _}, delimited := true}) -> 'TYPE_GROUP';
field_type(#{type := {message, _}}) -> 'TYPE_MESSAGE';
field_type(#{type := {enum, _}}) -> 'TYPE_ENUM';
field_type(#{type := Scalar}) -> list_to_atom("TYPE_" ++ string:uppercase(atom_to_list(Scalar))).

-spec compile_error(iodata()) -> no_return().
compile_error(Message) ->
    throw({?MODULE, unicode:characters_to_binary(Message)}).

%%% Pruning

%% Leaves out what has nothing to check: nested messages of types with no
%% rules, however deep, then fields and items left with nothing.
prune(Plans) ->
    Live = live(Plans, maps:keys(maps:filter(fun(_, P) -> direct(P) end, Plans))),
    maps:map(fun(_, Plan) -> prune_message(Plan, Live) end, Plans).

%% The types whose plans check something, given those known to.
live(Plans, Known) ->
    Set = sets:from_list(Known, [{version, 2}]),
    More = [
        T
     || T := P <- Plans,
        not sets:is_element(T, Set),
        lists:any(fun(E) -> sets:is_element(E, Set) end, embedded_types(P))
    ],
    case More of
        [] -> Set;
        _ -> live(Plans, Known ++ More)
    end.

direct(#{error := E, cel := Cel, oneofs := Oneofs, fields := Fields}) ->
    E =/= undefined orelse Cel =/= [] orelse Oneofs =/= [] orelse
        lists:any(fun direct_field/1, Fields).

direct_field(#{error := E, required := R, value := V}) ->
    E =/= undefined orelse R orelse direct_value(V).

direct_value(#{rules := Rules, nested := Nested}) ->
    lists:any(fun direct_eval/1, Rules ++ Nested).

direct_eval({embedded, _, _}) -> false;
direct_eval({items, _, _, V}) -> direct_value(V);
direct_eval({pairs, _, _, _, K, V}) -> direct_value(K) orelse direct_value(V);
direct_eval(_) -> true.

embedded_types(#{fields := Fields}) ->
    lists:append([value_types(V) || #{value := V} <- Fields]).

value_types(#{rules := Rules, nested := Nested}) ->
    lists:append([eval_types(E) || E <- Rules ++ Nested]).

eval_types({embedded, _, T}) -> [T];
eval_types({items, _, _, V}) -> value_types(V);
eval_types({pairs, _, _, _, K, V}) -> value_types(K) ++ value_types(V);
eval_types(_) -> [].

prune_message(#{fields := Fields} = Plan, Live) ->
    Pruned = [F#{value := prune_value(V, Live)} || #{value := V} = F <- Fields],
    Plan#{fields := [F || F <- Pruned, live_field(F)]}.

live_field(#{ignore := ?IGNORE_ALWAYS}) ->
    false;
live_field(#{error := E, required := R, value := #{rules := Rules, nested := Nested}}) ->
    E =/= undefined orelse R orelse Rules =/= [] orelse Nested =/= [].

prune_value(#{rules := Rules, nested := Nested} = Value, Live) ->
    Value#{rules := prune_evals(Rules, Live), nested := prune_evals(Nested, Live)}.

prune_evals(Evals, Live) ->
    lists:filtermap(
        fun
            ({embedded, _, T} = E) ->
                sets:is_element(T, Live) andalso {true, E};
            ({items, El, Prefix, V}) ->
                P = prune_value(V, Live),
                live_value(P) andalso {true, {items, El, Prefix, P}};
            ({pairs, El, Prefix, Types, K, V}) ->
                PK = prune_value(K, Live),
                PV = prune_value(V, Live),
                (live_value(PK) orelse live_value(PV)) andalso
                    {true, {pairs, El, Prefix, Types, PK, PV}};
            (E) ->
                {true, E}
        end,
        Evals
    ).

live_value(#{rules := Rules, nested := Nested}) -> Rules =/= [] orelse Nested =/= [].
