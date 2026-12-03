%% @doc The CEL parser: a recursive descent parser for the grammar of the
%% CEL language definition, producing {@link cel_expr_ast} trees.
%%
%% It follows cel-go's parser where the language definition leaves room:
%% `&&' and `||' chains become balanced trees, an even number of `!' or `-'
%% cancels out, a `-' directly before an int or double literal is part of
%% the literal, reserved words may name receiver functions, and macros are
%% expanded as cel-go expands them. Two limits bound the work an expression
%% can cause: how deeply expressions nest, and how deeply the operators and
%% member accesses that nest in cel-go's parse tree do (each
%% `max_recursion_depth').
%%
%% A syntax error stops the parse; other errors, such as a reserved
%% identifier, are collected, so that the errors before the first syntax
%% error are all reported.
-module(cel_expr_parser).

-export([parse/2]).

-export_type([options/0, error/0, location/0]).

%% `max_recursion_depth' (250) limits nesting; `max_code_points' (100000)
%% the source's length. `optional_syntax' (false) allows `.?', `[?' and
%% `?' entries, `ident_escape_syntax' (true) backquoted field names,
%% `macros' (true) expands macros, `hidden_accumulator_name' (true)
%% names comprehension accumulators `@result' instead of `__result__', and
%% `extensions' ([]) adds the macros of extension libraries (see
%% {@link cel_expr}): `cel.bind' (`bindings'), the two-variable
%% comprehensions (`comprehensions'), `sortBy' (`lists'), `math.greatest'
%% and `math.least' (`math'), `proto.getExt' and `proto.hasExt'
%% (`protos'), and cel-go's test-only macros for `cel.@block'
%% (`block'): `cel.block', `cel.index', `cel.iterVar' and `cel.accuVar'.
-type options() :: #{
    max_recursion_depth => pos_integer(),
    max_code_points => pos_integer(),
    optional_syntax => boolean(),
    ident_escape_syntax => boolean(),
    macros => boolean(),
    hidden_accumulator_name => boolean(),
    extensions => [atom()]
}.

%% A line from 1 and a column from 0, counted in code points, or `none' for
%% an error about the whole expression.
-type location() :: {pos_integer(), non_neg_integer()} | none.

-type error() :: #{message := binary(), location := location()}.

-record(st, {
    toks :: [cel_expr_lexer:token()],
    next_id = 1 :: pos_integer(),
    positions = #{} :: #{cel_expr_ast:id() => non_neg_integer()},
    %% How many `expr' rules enclose the current one.
    depth = 0 :: non_neg_integer(),
    %% Errors that do not stop the parse, most recent first, by offset.
    errors = [] :: [{non_neg_integer() | none, binary()}],
    max_depth :: pos_integer(),
    optional_syntax :: boolean(),
    ident_escape_syntax :: boolean(),
    macros :: boolean(),
    extensions :: [atom()],
    accu :: binary()
}).

-define(ACCUMULATOR, <<"__result__">>).
-define(HIDDEN_ACCUMULATOR, <<"@result">>).
-define(INT64_MAX, 16#7FFFFFFFFFFFFFFF).
-define(UINT64_MAX, 16#FFFFFFFFFFFFFFFF).

%% @doc Parses `Source', CEL source as UTF-8.
-spec parse(binary(), options()) ->
    {ok, cel_expr_ast:ast()} | {error, [error()]}.
parse(Source, Options) ->
    case unicode:characters_to_list(Source) of
        Chars when is_list(Chars) ->
            LineOffsets =
                case binary:match(Source, <<"\n">>) of
                    nomatch -> [0];
                    _ -> line_offsets(Chars)
                end,
            Size = length(Chars),
            Limit = maps:get(max_code_points, Options, 100000),
            case Size > Limit of
                true ->
                    Message = io_lib:format(
                        "expression code point size exceeds limit: size: ~b, limit ~b", [
                            Size, Limit
                        ]
                    ),
                    {error, [#{message => iolist_to_binary(Message), location => none}]};
                false ->
                    parse(Source, LineOffsets, Options)
            end;
        _ ->
            {error, [#{message => <<"invalid UTF-8">>, location => none}]}
    end.

parse(Source, LineOffsets, Options) ->
    case cel_expr_lexer:tokens(Source) of
        {ok, Toks} ->
            S0 = #st{
                toks = Toks,
                max_depth = maps:get(max_recursion_depth, Options, 250),
                optional_syntax = maps:get(optional_syntax, Options, false),
                ident_escape_syntax = maps:get(ident_escape_syntax, Options, true),
                macros = maps:get(macros, Options, true),
                extensions = maps:get(extensions, Options, []),
                accu =
                    case maps:get(hidden_accumulator_name, Options, true) of
                        true -> ?HIDDEN_ACCUMULATOR;
                        false -> ?ACCUMULATOR
                    end
            },
            try
                {Expr, _Depth, S1} = expr(S0),
                S2 =
                    case peek(S1) of
                        {eof, _} -> S1;
                        Tok -> syntax_error(Tok, <<"<EOF>">>, S1)
                    end,
                case S2#st.errors of
                    [] ->
                        SourceInfo = #{positions => S2#st.positions, line_offsets => LineOffsets},
                        {ok, #{expr => Expr, source_info => SourceInfo}};
                    Errors ->
                        {error, errors(Errors, LineOffsets)}
                end
            catch
                throw:{?MODULE, Errors1} -> {error, errors(Errors1, LineOffsets)}
            end;
        {error, {Off, Message}} ->
            {error, errors([{Off, Message}], LineOffsets)}
    end.

%% The offsets at which each line starts, in code points.
line_offsets(Chars) ->
    [0 | [I + 1 || {I, $\n} <- lists:enumerate(0, Chars)]].

errors(Errors, LineOffsets) ->
    Located = [
        #{message => Message, location => location(Off, LineOffsets)}
     || {Off, Message} <- lists:reverse(Errors)
    ],
    lists:sort(fun(#{location := A}, #{location := B}) -> before(A, B) end, Located).

before(none, _) -> true;
before(_, none) -> false;
before(A, B) -> A =< B.

location(none, _LineOffsets) ->
    none;
location(Off, LineOffsets) ->
    {Line, Start} = lists:last([
        {N, O}
     || {N, O} <- lists:enumerate(1, LineOffsets), O =< Off
    ]),
    {Line, Off - Start}.

%%% Rules

expr(#st{depth = Depth0, max_depth = Max} = S0) ->
    Depth = Depth0 + 1,
    Depth > Max andalso
        throw(
            {?MODULE, [
                {none,
                    iolist_to_binary(
                        io_lib:format("expression recursion limit exceeded: ~b", [Max])
                    )}
                | S0#st.errors
            ]}
        ),
    {Cond, DCond, S1} = cond_or(S0#st{depth = Depth}),
    case peek(S1) of
        {'?', Off} ->
            {Id, S2} = new_id(Off, advance(S1)),
            {Then, DThen, S3} = cond_or(S2),
            {_, S4} = expect(':', S3),
            {Else, DElse, S5} = expr(S4),
            {D, S6} = visit_depth(1 + max(DCond, max(DThen, DElse)), S5),
            {{call, Id, undefined, <<"_?_:_">>, [Cond, Then, Else]}, D, S6#st{depth = Depth0}};
        _ ->
            {Cond, DCond, S1#st{depth = Depth0}}
    end.

cond_or(S) ->
    logic('||', <<"_||_">>, fun cond_and/1, S).

cond_and(S) ->
    logic('&&', <<"_&&_">>, fun relation/1, S).

%% A chain of `&&' or `||', as a balanced tree so that long chains stay
%% shallow. cel-go gives each operator its ID after the term it precedes.
logic(Op, Function, Next, S0) ->
    {First, D0, S1} = Next(S0),
    {Terms, Ops, D, S2} = logic_terms(Op, Next, [First], [], D0, S1),
    case Ops of
        [] ->
            {First, D, S2};
        _ ->
            T = list_to_tuple(lists:reverse(Terms)),
            O = list_to_tuple(lists:reverse(Ops)),
            {balanced(Function, T, O, 0, tuple_size(O) - 1), D, S2}
    end.

logic_terms(Op, Next, Terms, Ops, D, S0) ->
    case peek(S0) of
        {Op, Off} ->
            {Term, DTerm, S1} = Next(advance(S0)),
            {Id, S2} = new_id(Off, S1),
            logic_terms(Op, Next, [Term | Terms], [Id | Ops], max(D, DTerm), S2);
        _ ->
            {Terms, Ops, D, S0}
    end.

balanced(Function, Terms, Ops, Lo, Hi) ->
    Mid = (Lo + Hi + 1) div 2,
    Left =
        case Mid =:= Lo of
            true -> element(Mid + 1, Terms);
            false -> balanced(Function, Terms, Ops, Lo, Mid - 1)
        end,
    Right =
        case Mid =:= Hi of
            true -> element(Mid + 2, Terms);
            false -> balanced(Function, Terms, Ops, Mid + 1, Hi)
        end,
    {call, element(Mid + 1, Ops), undefined, Function, [Left, Right]}.

relation(S) ->
    binary(fun relation_op/1, fun addition/1, S).

addition(S) ->
    binary(fun addition_op/1, fun multiplication/1, S).

multiplication(S) ->
    binary(fun multiplication_op/1, fun unary/1, S).

relation_op('<') -> <<"_<_">>;
relation_op('<=') -> <<"_<=_">>;
relation_op('>=') -> <<"_>=_">>;
relation_op('>') -> <<"_>_">>;
relation_op('==') -> <<"_==_">>;
relation_op('!=') -> <<"_!=_">>;
relation_op(in) -> <<"@in">>;
relation_op(_) -> undefined.

addition_op('+') -> <<"_+_">>;
addition_op('-') -> <<"_-_">>;
addition_op(_) -> undefined.

multiplication_op('*') -> <<"_*_">>;
multiplication_op('/') -> <<"_/_">>;
multiplication_op('%') -> <<"_%_">>;
multiplication_op(_) -> undefined.

%% A left-associative chain of binary operators.
binary(OpFunction, Next, S0) ->
    {Lhs, D, S1} = Next(S0),
    binary_rest(OpFunction, Next, Lhs, D, S1).

binary_rest(OpFunction, Next, Lhs, DLhs, S0) ->
    Tok = peek(S0),
    case OpFunction(element(1, Tok)) of
        undefined ->
            {Lhs, DLhs, S0};
        Function ->
            {Id, S1} = new_id(element(2, Tok), advance(S0)),
            {Rhs, DRhs, S2} = Next(S1),
            {D, S3} = visit_depth(1 + max(DLhs, DRhs), S2),
            binary_rest(OpFunction, Next, {call, Id, undefined, Function, [Lhs, Rhs]}, D, S3)
    end.

unary(S) ->
    case peek(S) of
        {'!', Off} ->
            prefix('!', <<"!_">>, Off, S);
        {'-', Off} ->
            case peek2(S) of
                {Kind, _, _} when Kind =:= int; Kind =:= double -> member(S);
                _ -> prefix('-', <<"-_">>, Off, S)
            end;
        _ ->
            member(S)
    end.

%% A run of `!' or `-' before a member: an even number cancels out.
prefix(Op, Function, Off, S0) ->
    {Count, S1} = count(Op, S0, 0),
    case Count rem 2 of
        0 ->
            member(S1);
        1 ->
            {Id, S2} = new_id(Off, S1),
            {Operand, D, S3} = member(S2),
            {{call, Id, undefined, Function, [Operand]}, D, S3}
    end.

count(Op, S, N) ->
    case peek(S) of
        {Op, _} -> count(Op, advance(S), N + 1);
        _ -> {N, S}
    end.

member(S0) ->
    {Primary, D, S1} = primary(S0),
    member_rest(Primary, D, S1).

member_rest(Operand, DOperand, S0) ->
    case peek(S0) of
        {'.', DotOff} ->
            S1 = advance(S0),
            {Opt, S2} = optional_mark(S1),
            case {peek(S2), peek2(S2)} of
                {{ident, _, Name}, {'(', ParenOff}} when Opt =:= false ->
                    {Id, S3} = new_id(ParenOff, advance(advance(S2))),
                    {Args, DArgs, S4} = args(S3),
                    {D, S5} = visit_depth(1 + max(DOperand, DArgs), S4),
                    {Call, S6} = receiver_call(Id, Name, Operand, Args, S5),
                    member_rest(Call, D, S6);
                {Tok, _} ->
                    {Name, IdOff, S3} = field_name(Tok, <<"{IDENTIFIER, ESC_IDENTIFIER}">>, S2),
                    {D, S4} = visit_depth(1 + DOperand, S3),
                    case Opt of
                        false ->
                            {Id, S5} = new_id(DotOff, S4),
                            member_rest({select, Id, Operand, Name, false}, D, S5);
                        true ->
                            S5 = require_optional_syntax(DotOff, <<"'.?'">>, S4),
                            {LitId, S6} = new_id(IdOff, S5),
                            {Id, S7} = new_id(DotOff, S6),
                            Field = {const, LitId, {string, Name}},
                            Call = {call, Id, undefined, <<"_?._">>, [Operand, Field]},
                            member_rest(Call, D, S7)
                    end
            end;
        {'[', Off} ->
            {Opt, S1} = optional_mark(advance(S0)),
            {Id, S2} = new_id(Off, S1),
            {Index, DIndex, S3} = expr(S2),
            {_, S4} = expect(']', S3),
            {D, S5} = visit_depth(1 + max(DOperand, DIndex), S4),
            {Function, S6} =
                case Opt of
                    false -> {<<"_[_]">>, S5};
                    true -> {<<"_[?_]">>, require_optional_syntax(Off, <<"'[?'">>, S5)}
                end,
            member_rest({call, Id, undefined, Function, [Operand, Index]}, D, S6);
        _ ->
            {Operand, DOperand, S0}
    end.

optional_mark(S) ->
    case peek(S) of
        {'?', _} -> {true, advance(S)};
        _ -> {false, S}
    end.

require_optional_syntax(_Off, _Syntax, #st{optional_syntax = true} = S) ->
    S;
require_optional_syntax(Off, Syntax, S) ->
    report(Off, <<"unsupported syntax ", Syntax/binary>>, S).

%% A field name: an identifier, or a backquoted one.
field_name({ident, Off, Name}, _Expected, S) ->
    {Name, Off, advance(S)};
field_name({esc_ident, Off, Name}, _Expected, #st{ident_escape_syntax = true} = S) ->
    {Name, Off, advance(S)};
field_name({esc_ident, Off, Name}, _Expected, S) ->
    {Name, Off, report(Off, <<"unsupported syntax: '`'">>, advance(S))};
field_name(Tok, Expected, S) ->
    syntax_error(Tok, Expected, S).

primary(S0) ->
    case peek(S0) of
        {'.', DotOff} ->
            case peek2(S0) of
                {ident, Off, Name} ->
                    ident(<<".">>, DotOff, Off, Name, advance(advance(S0)));
                Tok ->
                    syntax_error(Tok, <<"IDENTIFIER">>, S0)
            end;
        {ident, Off, Name} ->
            ident(<<>>, Off, Off, Name, advance(S0));
        {'(', _} ->
            {Expr, D, S1} = expr(advance(S0)),
            {_, S2} = expect(')', S1),
            {Expr, D, S2};
        {'[', Off} ->
            list(Off, S0);
        {'{', Off} ->
            map(Off, S0);
        {'-', Off} ->
            case peek2(S0) of
                {int, _, Value} -> int(Off, -Value, advance(advance(S0)));
                {double, _, Text} -> double(Off, <<"-", Text/binary>>, advance(advance(S0)));
                Tok -> syntax_error(Tok, <<"{NUM_FLOAT, NUM_INT}">>, advance(S0))
            end;
        {int, Off, Value} ->
            int(Off, Value, advance(S0));
        {uint, Off, Value} when Value > ?UINT64_MAX ->
            literal(Off, null, report(Off, <<"invalid uint literal">>, advance(S0)));
        {uint, Off, Value} ->
            literal(Off, {uint, Value}, advance(S0));
        {double, Off, Text} ->
            double(Off, Text, advance(S0));
        {string, Off, Value} ->
            literal(Off, {string, Value}, advance(S0));
        {bytes, Off, Value} ->
            literal(Off, {bytes, Value}, advance(S0));
        {Bool, Off} when Bool =:= true; Bool =:= false; Bool =:= null ->
            literal(Off, Bool, advance(S0));
        Tok ->
            syntax_error(Tok, <<"an expression">>, S0)
    end.

int(Off, Value, S) when Value > ?INT64_MAX; Value < -?INT64_MAX - 1 ->
    literal(Off, null, report(Off, <<"invalid int literal">>, S));
int(Off, Value, S) ->
    literal(Off, {int, Value}, S).

double(Off, Text, S) ->
    case to_float(Text) of
        {ok, Value} -> literal(Off, {double, Value}, S);
        error -> literal(Off, null, report(Off, <<"invalid double literal">>, S))
    end.

%% The double a literal's text denotes, which Erlang reads only with digits
%% on both sides of a point.
to_float(Text) ->
    {Sign, Unsigned} =
        case Text of
            <<"-", Rest/binary>> -> {<<"-">>, Rest};
            _ -> {<<>>, Text}
        end,
    {Mantissa, Exponent} =
        case binary:split(Unsigned, [<<"e">>, <<"E">>]) of
            [M, E] -> {M, <<"e", E/binary>>};
            [M] -> {M, <<>>}
        end,
    Point =
        case binary:split(Mantissa, <<".">>) of
            [<<>>, Frac] -> <<"0.", Frac/binary>>;
            [Int, Frac] -> <<Int/binary, ".", Frac/binary>>;
            [Int] -> <<Int/binary, ".0">>
        end,
    try
        {ok, binary_to_float(<<Sign/binary, Point/binary, Exponent/binary>>)}
    catch
        error:badarg -> error
    end.

literal(Off, Value, S0) ->
    {Id, S1} = new_id(Off, S0),
    {{const, Id, Value}, 0, S1}.

%% An identifier, a global call, or the creation of a message, whose name
%% starts with `Name', at `Off' (`Start' with a leading dot).
ident(Dot, Start, Off, Name, S0) ->
    case message_name(S0#st.toks, [Name]) of
        {ok, Names} ->
            %% A `.' and an identifier for each part after the first.
            S1 = advance(2 * (length(Names) - 1), S0),
            MessageName = iolist_to_binary([Dot | lists:join(<<".">>, Names)]),
            {'{', BraceOff} = peek(S1),
            message(BraceOff, MessageName, advance(S1));
        error ->
            S1 = check_reserved(Start, Name, S0),
            case peek(S1) of
                {'(', ParenOff} ->
                    {Id, S2} = new_id(ParenOff, advance(S1)),
                    {Args, D, S3} = args(S2),
                    {Call, S4} = global_call(Id, <<Dot/binary, Name/binary>>, Args, S3),
                    {Call, D, S4};
                _ ->
                    {Id, S2} = new_id(Off, S1),
                    {{ident, Id, <<Dot/binary, Name/binary>>}, 0, S2}
            end
    end.

%% The parts of a message name that the tokens after its first continue,
%% if they end in `{'.
message_name([{'.', _}, {ident, _, Name} | Toks], Names) ->
    message_name(Toks, [Name | Names]);
message_name([{'{', _} | _], Names) ->
    {ok, lists:reverse(Names)};
message_name(_Toks, _Names) ->
    error.

check_reserved(Off, Name, S) ->
    case reserved(Name) of
        true -> report(Off, <<"reserved identifier: ", Name/binary>>, S);
        false -> S
    end.

reserved(Name) ->
    lists:member(Name, [
        <<"as">>,
        <<"break">>,
        <<"const">>,
        <<"continue">>,
        <<"else">>,
        <<"false">>,
        <<"for">>,
        <<"function">>,
        <<"if">>,
        <<"import">>,
        <<"in">>,
        <<"let">>,
        <<"loop">>,
        <<"package">>,
        <<"namespace">>,
        <<"null">>,
        <<"return">>,
        <<"true">>,
        <<"var">>,
        <<"void">>,
        <<"while">>
    ]).

%% Call arguments, after the `('.
args(S0) ->
    case peek(S0) of
        {')', _} ->
            {[], 0, advance(S0)};
        _ ->
            args(S0, [], 0)
    end.

args(S0, Acc, D0) ->
    {Arg, D, S1} = expr(S0),
    case peek(S1) of
        {',', _} -> args(advance(S1), [Arg | Acc], max(D0, D));
        {')', _} -> {lists:reverse(Acc, [Arg]), max(D0, D), advance(S1)};
        Tok -> syntax_error(Tok, <<"{')', ','}">>, S1)
    end.

list(Off, S0) ->
    {Id, S1} = new_id(Off, advance(S0)),
    {Elements, D, S2} = entries(']', fun list_element/1, S1),
    Optional = [I || {I, {true, _}} <- lists:enumerate(0, Elements)],
    {{list, Id, [E || {_, E} <- Elements], Optional}, D, S2}.

list_element(S0) ->
    {Opt, S1} = optional_entry(S0),
    {Element, D, S2} = expr(S1),
    {{Opt, Element}, D, S2}.

map(Off, S0) ->
    {Id, S1} = new_id(Off, advance(S0)),
    {Entries, D, S2} = entries('}', fun map_entry/1, S1),
    {{map, Id, Entries}, D, S2}.

map_entry(S0) ->
    {Opt, S1} = optional_entry(S0),
    {Key, DKey, S2} = expr(S1),
    {ColonOff, S3a} = expect(':', S2),
    {Id, S3} = new_id(ColonOff, S3a),
    {Value, DValue, S4} = expr(S3),
    {{Id, Key, Value, Opt}, max(DKey, DValue), S4}.

message(Off, Name, S0) ->
    {Id, S1} = new_id(Off, S0),
    {Fields, D, S2} = entries('}', fun message_field/1, S1),
    {{struct, Id, Name, Fields}, D, S2}.

message_field(S0) ->
    {Opt, S1} = optional_entry(S0),
    {Name, _Off, S2} = field_name(peek(S1), <<"{'}', ',', '?', IDENTIFIER, ESC_IDENTIFIER}">>, S1),
    {ColonOff, S3a} = expect(':', S2),
    {Id, S3} = new_id(ColonOff, S3a),
    {Value, D, S4} = expr(S3),
    {{Id, Name, Value, Opt}, D, S4}.

%% A `?' before an optional entry.
optional_entry(S) ->
    case peek(S) of
        {'?', Off} -> {true, require_optional_syntax(Off, <<"'?'">>, advance(S))};
        _ -> {false, S}
    end.

%% The entries of a list, map or message up to `Close', separated by commas
%% and with an optional trailing comma: even a lone comma.
entries(Close, Entry, S0) ->
    case {peek(S0), peek2(S0)} of
        {{Close, _}, _} -> {[], 0, advance(S0)};
        {{',', _}, {Close, _}} -> {[], 0, advance(advance(S0))};
        _ -> entries(Close, Entry, S0, [], 0)
    end.

entries(Close, Entry, S0, Acc, D0) ->
    {Value, D, S1} = Entry(S0),
    Acc1 = [Value | Acc],
    D1 = max(D0, D),
    case {peek(S1), peek2(S1)} of
        {{Close, _}, _} -> {lists:reverse(Acc1), D1, advance(S1)};
        {{',', _}, {Close, _}} -> {lists:reverse(Acc1), D1, advance(advance(S1))};
        {{',', _}, _} -> entries(Close, Entry, advance(S1), Acc1, D1);
        {Tok, _} -> syntax_error(Tok, <<"{'", (atom_to_binary(Close))/binary, "', ','}">>, S1)
    end.

%%% Macros

global_call(Id, <<"has">>, [Arg], #st{macros = true} = S) ->
    case Arg of
        {select, ArgId, Operand, Field, false} ->
            {{select, Id, Operand, Field, true}, forget(ArgId, S)};
        _ ->
            {
                {call, Id, undefined, <<"has">>, [Arg]},
                report(position(Arg, S), <<"invalid argument to has() macro">>, S)
            }
    end;
global_call(Id, Function, Args, S) ->
    {{call, Id, undefined, Function, Args}, S}.

receiver_call(Id, Function, Target, Args, #st{macros = true} = S) ->
    case extension_macro(Function, Target, length(Args), S) of
        undefined ->
            case comprehension_macro(Function, length(Args)) of
                undefined -> {{call, Id, Target, Function, Args}, S};
                Kind -> expand(Kind, Id, Target, Args, S)
            end;
        Macro ->
            Macro(Id, Target, Args, S)
    end;
receiver_call(Id, Function, Target, Args, S) ->
    {{call, Id, Target, Function, Args}, S}.

%% The macro of an enabled extension that a receiver call is, if any: some
%% take a namespace (`cel', `math' or `proto') as their target.
extension_macro(Function, Target, Arity, #st{extensions = Extensions} = S) ->
    Namespace =
        case Target of
            {ident, _, Name} -> Name;
            _ -> undefined
        end,
    Enabled = fun(Extension) -> lists:member(Extension, Extensions) end,
    case {Namespace, Function, Arity} of
        _ when
            (Function =:= <<"optMap">> orelse Function =:= <<"optFlatMap">>),
            Arity =:= 2,
            S#st.optional_syntax
        ->
            fun(Id, T, Args, St) -> optional_map(Function, Id, T, Args, St) end;
        {<<"cel">>, <<"bind">>, 3} ->
            enabled(Enabled(bindings), fun cel_bind/4);
        {<<"cel">>, <<"block">>, 2} ->
            enabled(Enabled(block), fun cel_block/4);
        {<<"cel">>, <<"index">>, 1} ->
            enabled(Enabled(block), fun cel_index/4);
        {<<"cel">>, <<"iterVar">>, 2} ->
            enabled(Enabled(block), fun(Id, T, Args, St) ->
                comprehension_var(<<"cel.iterVar">>, <<"@it">>, Id, T, Args, St)
            end);
        {<<"cel">>, <<"accuVar">>, 2} ->
            enabled(Enabled(block), fun(Id, T, Args, St) ->
                comprehension_var(<<"cel.accuVar">>, <<"@ac">>, Id, T, Args, St)
            end);
        {<<"math">>, <<"greatest">>, _} ->
            enabled(Enabled(math), fun(Id, T, Args, St) ->
                math_extremum(<<"greatest">>, <<"math.@max">>, Id, T, Args, St)
            end);
        {<<"math">>, <<"least">>, _} ->
            enabled(Enabled(math), fun(Id, T, Args, St) ->
                math_extremum(<<"least">>, <<"math.@min">>, Id, T, Args, St)
            end);
        {<<"proto">>, <<"getExt">>, 2} ->
            enabled(Enabled(protos), fun(Id, T, Args, St) -> proto_ext(false, Id, T, Args, St) end);
        {<<"proto">>, <<"hasExt">>, 2} ->
            enabled(Enabled(protos), fun(Id, T, Args, St) -> proto_ext(true, Id, T, Args, St) end);
        {_, <<"sortBy">>, 2} ->
            enabled(Enabled(lists), fun sort_by/4);
        {_, _, N} when N =:= 3; N =:= 4 ->
            case two_var_macro(Function, N) of
                undefined ->
                    undefined;
                Kind ->
                    enabled(Enabled(comprehensions), fun(Id, T, Args, St) ->
                        expand_two_var(Kind, Id, T, Args, St)
                    end)
            end;
        _ ->
            undefined
    end.

enabled(true, Macro) -> Macro;
enabled(false, _Macro) -> undefined.

%% `cel.bind(v, init, e)': `e' with `v' bound to `init'.
cel_bind(Id, Target, [VarExpr, Init, Expr] = Args, S0) ->
    case VarExpr of
        {ident, VarId, Var} ->
            Off = maps:get(Id, S0#st.positions),
            S1 = forget(cel_expr_ast:id(Target), forget(VarId, S0)),
            bind(Var, Init, Expr, Off, S1);
        _ ->
            Message = <<"cel.bind() variable names must be simple identifiers">>,
            {{call, Id, Target, <<"bind">>, Args}, report(position(VarExpr, S0), Message, S0)}
    end.

%% `cel.block([s0, s1, ...], e)': `cel.@block', which evaluates `e' with
%% `@index0', `@index1', ... bound to the slots.
cel_block(Id, Target, [Slots, _] = Args, S) ->
    case Slots of
        {list, _, _, _} ->
            {{call, Id, undefined, <<"cel.@block">>, Args}, forget(cel_expr_ast:id(Target), S)};
        _ ->
            Message = <<"cel.block requires the first arg to be a list literal">>,
            {{call, Id, Target, <<"block">>, Args}, report(position(Slots, S), Message, S)}
    end.

%% `cel.index(N)': `@indexN'.
cel_index(Id, Target, [Index] = Args, S) ->
    case Index of
        {const, _, {int, N}} when N >= 0 ->
            Name = <<"@index", (integer_to_binary(N))/binary>>,
            {{ident, Id, Name}, forget(cel_expr_ast:id(Index), forget(cel_expr_ast:id(Target), S))};
        _ ->
            Message = <<"cel.index requires a single non-negative int constant arg">>,
            {{call, Id, Target, <<"index">>, Args}, report(position(Index, S), Message, S)}
    end.

%% `cel.iterVar(D, U)' and `cel.accuVar(D, U)': `@it:D:U' and `@ac:D:U'.
comprehension_var(Function, Prefix, Id, Target, [Depth, Unique] = Args, S) ->
    case [N || {const, _, {int, N}} <- Args, N >= 0] of
        [D, U] ->
            Name = iolist_to_binary([Prefix, $:, integer_to_binary(D), $:, integer_to_binary(U)]),
            Discarded = [Target, Depth, Unique],
            {
                {ident, Id, Name},
                lists:foldl(fun(E, St) -> forget(cel_expr_ast:id(E), St) end, S, Discarded)
            };
        _ ->
            Bad = hd([A || A <- Args, not is_non_negative_int(A)]),
            Message = <<Function/binary, " requires two non-negative int constant args">>,
            {
                {call, Id, Target, lists:last(binary:split(Function, <<".">>)), Args},
                report(position(Bad, S), Message, S)
            }
    end.

is_non_negative_int({const, _, {int, N}}) -> N >= 0;
is_non_negative_int(_) -> false.

%% `math.greatest(...)' and `math.least(...)': `math.@max' and `math.@min'
%% of one argument, two, or a list of more.
math_extremum(Name, Function, Id, Target, Args, S0) ->
    Macro = <<"math.", Name/binary, "()">>,
    Call = fun(CallArgs, S) ->
        {{call, Id, undefined, Function, CallArgs}, forget(cel_expr_ast:id(Target), S)}
    end,
    Fail = fun(Expr, Message) ->
        {{call, Id, Target, Name, Args}, report(position(Expr, S0), Message, S0)}
    end,
    case Args of
        [] ->
            Fail(Target, <<Macro/binary, " requires at least one argument">>);
        [Arg] ->
            case numeric_list_literal(Arg) orelse numeric_arg(Arg) of
                true -> Call(Args, S0);
                false -> Fail(Arg, <<Macro/binary, " invalid single argument value">>)
            end;
        _ ->
            case [A || A <- Args, not numeric_arg(A)] of
                [Bad | _] ->
                    Fail(Bad, <<Macro/binary, " simple literal arguments must be numeric">>);
                [] when length(Args) =:= 2 ->
                    Call(Args, S0);
                [] ->
                    Off = maps:get(Id, S0#st.positions),
                    {List, S1} = node(Off, fun(I) -> {list, I, Args, []} end, S0),
                    Call([List], S1)
            end
    end.

%% Whether an argument may be a number: a numeric literal, or an
%% expression that is not a literal of another type.
numeric_arg({const, _, {Kind, _}}) -> Kind =:= int orelse Kind =:= uint orelse Kind =:= double;
numeric_arg({const, _, _}) -> false;
numeric_arg({list, _, _, _}) -> false;
numeric_arg({map, _, _}) -> false;
numeric_arg({struct, _, _, _}) -> false;
numeric_arg(_) -> true.

numeric_list_literal({list, _, [_ | _] = Elements, _}) -> lists:all(fun numeric_arg/1, Elements);
numeric_list_literal(_) -> false.

%% `proto.getExt(m, ext.name)' and `proto.hasExt(m, ext.name)': selecting
%% the extension field `ext.name' of `m', or testing its presence.
proto_ext(TestOnly, Id, Target, [Message, Name] = Args, S) ->
    case Name of
        {select, _, _, _, false} ->
            case qualified_ident(Name) of
                {ok, Field} ->
                    Discarded = forget_all(Name, forget(cel_expr_ast:id(Target), S)),
                    {{select, Id, Message, Field, TestOnly}, Discarded};
                error ->
                    invalid_extension(Id, Target, TestOnly, Args, S)
            end;
        _ ->
            invalid_extension(Id, Target, TestOnly, Args, S)
    end.

invalid_extension(Id, Target, TestOnly, [_, Name] = Args, S) ->
    Function =
        case TestOnly of
            true -> <<"hasExt">>;
            false -> <<"getExt">>
        end,
    {
        {call, Id, Target, Function, Args},
        report(position(Name, S), <<"invalid extension field">>, S)
    }.

qualified_ident({ident, _, Name}) ->
    {ok, Name};
qualified_ident({select, _, Operand, Field, false}) ->
    case qualified_ident(Operand) of
        {ok, Prefix} -> {ok, <<Prefix/binary, ".", Field/binary>>};
        error -> error
    end;
qualified_ident(_) ->
    error.

forget_all({select, Id, Operand, _, _}, S) -> forget_all(Operand, forget(Id, S));
forget_all({ident, Id, _}, S) -> forget(Id, S).

%% `l.sortBy(v, key)': `l' sorted by `key' for each element `v', as
%% `@sortByAssociatedKeys' of `l' and the keys, with `l' bound once.
sort_by(Id, Target, [VarExpr, _] = Args, S0) ->
    Sortable =
        case Target of
            {list, _, _, _} -> true;
            {select, _, _, _, _} -> true;
            {ident, _, _} -> true;
            {comprehension, _, _} -> true;
            {call, _, _, _, _} -> true;
            _ -> false
        end,
    case {Sortable, VarExpr} of
        {false, _} ->
            Message =
                <<"sortBy can only be applied to a list, identifier, comprehension, call or select expression">>,
            {{call, Id, Target, <<"sortBy">>, Args}, report(position(Target, S0), Message, S0)};
        {true, {ident, _, _}} ->
            Off = maps:get(Id, S0#st.positions),
            Input = <<"@__sortBy_input__">>,
            {MapTarget, S1} = node(Off, fun(I) -> {ident, I, Input} end, S0),
            {MapId, S2} = new_id(Off, S1),
            {Keys, S3} = expand(map, MapId, MapTarget, Args, S2),
            {Receiver, S4} = node(Off, fun(I) -> {ident, I, Input} end, S3),
            {Sorted, S5} = node(
                Off, fun(I) -> {call, I, Receiver, <<"@sortByAssociatedKeys">>, [Keys]} end, S4
            ),
            bind(Input, Target, Sorted, Off, S5);
        {true, _} ->
            Message = <<"argument is not an identifier">>,
            {{call, Id, Target, <<"sortBy">>, Args}, report(position(VarExpr, S0), Message, S0)}
    end.

two_var_macro(<<"all">>, 3) -> all;
two_var_macro(<<"exists">>, 3) -> exists;
two_var_macro(<<"existsOne">>, 3) -> exists_one;
two_var_macro(<<"exists_one">>, 3) -> exists_one;
two_var_macro(<<"transformList">>, _) -> transform_list;
two_var_macro(<<"transformMap">>, _) -> transform_map;
two_var_macro(<<"transformMapEntry">>, _) -> transform_map_entry;
two_var_macro(_, _) -> undefined.

%% The two-variable comprehensions, as cel-go's extension expands them.
expand_two_var(Kind, Id, Target, [Var1Expr, Var2Expr | Rest] = Args, #st{accu = Accu} = S0) ->
    Function =
        case Kind of
            all -> <<"all">>;
            exists -> <<"exists">>;
            exists_one -> <<"existsOne">>;
            transform_list -> <<"transformList">>;
            transform_map -> <<"transformMap">>;
            transform_map_entry -> <<"transformMapEntry">>
        end,
    Call = {call, Id, Target, Function, Args},
    Overwrites = fun(V) -> V =:= Accu orelse V =:= ?ACCUMULATOR end,
    case {Var1Expr, Var2Expr} of
        {{ident, _, _}, {ident, _, _}} ->
            {ident, Var1Id, Var1} = Var1Expr,
            {ident, Var2Id, Var2} = Var2Expr,
            Message = <<"iteration variable overwrites accumulator variable">>,
            if
                Var1 =:= Var2 ->
                    Duplicate = <<"duplicate variable name: ", Var1/binary>>,
                    {Call, report(position(Var2Expr, S0), Duplicate, S0)};
                true ->
                    case {Overwrites(Var1), Overwrites(Var2)} of
                        {true, _} ->
                            {Call, report(position(Var1Expr, S0), Message, S0)};
                        {_, true} ->
                            {Call, report(position(Var2Expr, S0), Message, S0)};
                        _ ->
                            Off = maps:get(Id, S0#st.positions),
                            S1 = forget(Var2Id, forget(Var1Id, S0)),
                            {Parts, S2} = two_var_comprehension(Kind, Var1, Rest, Off, S1),
                            Comprehension = Parts#{
                                iter_var => Var1,
                                iter_var2 => Var2,
                                iter_range => Target,
                                accu_var => Accu
                            },
                            {{comprehension, Id, Comprehension}, S2}
                    end
            end;
        {{ident, _, _}, _} ->
            {Call, report(position(Var2Expr, S0), <<"argument must be a simple name">>, S0)};
        _ ->
            {Call, report(position(Var1Expr, S0), <<"argument must be a simple name">>, S0)}
    end.

two_var_comprehension(Kind, _Var1, [Pred], Off, S) when
    Kind =:= all; Kind =:= exists; Kind =:= exists_one
->
    comprehension(Kind, [undefined, Pred], Off, S);
two_var_comprehension(transform_list, _Var1, Rest, Off, S) ->
    {Pred, Transform} = filter_transform(Rest),
    append_step(Off, Transform, Pred, S);
two_var_comprehension(Kind, Var1, Rest, Off, S0) ->
    {Pred, Transform} = filter_transform(Rest),
    {Init, S1} = node(Off, fun(I) -> {map, I, []} end, S0),
    {Cond, S2} = node(Off, fun(I) -> {const, I, true} end, S1),
    {Insert, S3} =
        case Kind of
            transform_map ->
                {Key, S2a} = node(Off, fun(I) -> {ident, I, Var1} end, S2),
                call(Off, <<"cel.@mapInsert">>, [accu, Key, Transform], S2a);
            transform_map_entry ->
                call(Off, <<"cel.@mapInsert">>, [accu, Transform], S2)
        end,
    {Step, S4} =
        case Pred of
            undefined -> {Insert, S3};
            _ -> call(Off, <<"_?_:_">>, [Pred, Insert, accu], S3)
        end,
    {Result, S5} = accu(Off, S4),
    {parts(Init, Cond, Step, Result), S5}.

filter_transform([Transform]) -> {undefined, Transform};
filter_transform([Pred, Transform]) -> {Pred, Transform}.

comprehension_macro(<<"all">>, 2) -> all;
comprehension_macro(<<"exists">>, 2) -> exists;
comprehension_macro(<<"exists_one">>, 2) -> exists_one;
comprehension_macro(<<"existsOne">>, 2) -> exists_one;
comprehension_macro(<<"map">>, 2) -> map;
comprehension_macro(<<"map">>, 3) -> map_filter;
comprehension_macro(<<"filter">>, 2) -> filter;
comprehension_macro(_, _) -> undefined.

expand(Kind, Id, Target, [VarExpr | _] = Args, #st{accu = Accu} = S0) ->
    Call = {call, Id, Target, macro_name(Kind), Args},
    case VarExpr of
        {ident, _, Var} when Var =:= Accu; Var =:= ?ACCUMULATOR ->
            Message = <<"iteration variable overwrites accumulator variable">>,
            {Call, report(position(VarExpr, S0), Message, S0)};
        {ident, VarId, Var} ->
            Off = maps:get(Id, S0#st.positions),
            S1 =
                case Kind of
                    filter -> S0;
                    _ -> forget(VarId, S0)
                end,
            {Parts, S2} = comprehension(Kind, Args, Off, S1),
            Comprehension = Parts#{iter_var => Var, iter_range => Target, accu_var => Accu},
            {{comprehension, Id, Comprehension}, S2};
        _ ->
            Message =
                case Kind of
                    _ when Kind =:= map; Kind =:= map_filter; Kind =:= filter ->
                        <<"argument is not an identifier">>;
                    _ ->
                        <<"argument must be a simple name">>
                end,
            {Call, report(position(VarExpr, S0), Message, S0)}
    end.

%% `o.optMap(v, e)' and `o.optFlatMap(v, e)', with optional syntax, as
%% cel-go's optional library (version 4) expands them: if `o' has a value,
%% `e' with `v' bound to it, as an optional (`optMap') or as it is
%% (`optFlatMap'), else `optional.none()'. A comprehension that never loops
%% binds `v', and `@target' when `o' is not an identifier, so that it is
%% evaluated once.
optional_map(Function, Id, Target, [VarExpr, Expr] = Args, S0) ->
    case VarExpr of
        {ident, VarId, Var} ->
            Off = maps:get(Id, S0#st.positions),
            S1 = forget(VarId, S0),
            {TargetIdent, S2} =
                case Target of
                    {ident, _, _} -> {Target, S1};
                    _ -> node(Off, fun(I) -> {ident, I, <<"@target">>} end, S1)
                end,
            {HasValue, S3} = node(
                Off, fun(I) -> {call, I, TargetIdent, <<"hasValue">>, []} end, S2
            ),
            {Copy, S4} = copy_ident(TargetIdent, Off, S3),
            {Value, S5} = node(Off, fun(I) -> {call, I, Copy, <<"value">>, []} end, S4),
            {Bound, S6} = bind(Var, Value, Expr, Off, S5),
            {Present, S7} =
                case Function of
                    <<"optMap">> ->
                        node(
                            Off, fun(I) -> {call, I, undefined, <<"optional.of">>, [Bound]} end, S6
                        );
                    <<"optFlatMap">> ->
                        {Bound, S6}
                end,
            {None, S8} = node(Off, fun(I) -> {call, I, undefined, <<"optional.none">>, []} end, S7),
            {Result, S9} = node(
                Off, fun(I) -> {call, I, undefined, <<"_?_:_">>, [HasValue, Present, None]} end, S8
            ),
            case Target of
                {ident, _, _} -> {Result, S9};
                _ -> bind(<<"@target">>, Target, Result, Off, S9)
            end;
        _ ->
            Message = <<Function/binary, "() variable name must be a simple identifier">>,
            {{call, Id, Target, Function, Args}, report(position(VarExpr, S0), Message, S0)}
    end.

copy_ident({ident, _, Name}, Off, S) ->
    node(Off, fun(I) -> {ident, I, Name} end, S).

%% `Body' with `Var' bound to `Value': a comprehension over an empty list
%% whose accumulator is `Var'.
bind(Var, Value, Body, Off, S0) ->
    {Range, S1} = node(Off, fun(I) -> {list, I, [], []} end, S0),
    {Cond, S2} = node(Off, fun(I) -> {const, I, false} end, S1),
    {Step, S3} = node(Off, fun(I) -> {ident, I, Var} end, S2),
    Comprehension = #{
        iter_var => <<"#unused">>,
        iter_range => Range,
        accu_var => Var,
        accu_init => Value,
        loop_condition => Cond,
        loop_step => Step,
        result => Body
    },
    node(Off, fun(I) -> {comprehension, I, Comprehension} end, S3).

macro_name(all) -> <<"all">>;
macro_name(exists) -> <<"exists">>;
macro_name(exists_one) -> <<"exists_one">>;
macro_name(map) -> <<"map">>;
macro_name(map_filter) -> <<"map">>;
macro_name(filter) -> <<"filter">>.

%% The accumulator's start, loop condition, step and result for each kind
%% of macro, whose new nodes are placed at `Off', the macro call's position.
comprehension(all, [_, Pred], Off, S0) ->
    {Init, S1} = node(Off, fun(Id) -> {const, Id, true} end, S0),
    {Cond, S2} = call(Off, <<"@not_strictly_false">>, [accu], S1),
    {Step, S3} = call(Off, <<"_&&_">>, [accu, Pred], S2),
    {Result, S4} = accu(Off, S3),
    {parts(Init, Cond, Step, Result), S4};
comprehension(exists, [_, Pred], Off, S0) ->
    {Init, S1} = node(Off, fun(Id) -> {const, Id, false} end, S0),
    {Not, S2} = call(Off, <<"!_">>, [accu], S1),
    {Cond, S3} = call(Off, <<"@not_strictly_false">>, [Not], S2),
    {Step, S4} = call(Off, <<"_||_">>, [accu, Pred], S3),
    {Result, S5} = accu(Off, S4),
    {parts(Init, Cond, Step, Result), S5};
comprehension(exists_one, [_, Pred], Off, S0) ->
    {Init, S1} = node(Off, fun(Id) -> {const, Id, {int, 0}} end, S0),
    {Cond, S2} = node(Off, fun(Id) -> {const, Id, true} end, S1),
    {One, S3} = node(Off, fun(Id) -> {const, Id, {int, 1}} end, S2),
    {Add, S4} = call(Off, <<"_+_">>, [accu, One], S3),
    {Step, S5} = call(Off, <<"_?_:_">>, [Pred, Add, accu], S4),
    {One2, S6} = node(Off, fun(Id) -> {const, Id, {int, 1}} end, S5),
    {Result, S7} = call(Off, <<"_==_">>, [accu, One2], S6),
    {parts(Init, Cond, Step, Result), S7};
comprehension(map, [_, Transform], Off, S) ->
    append_step(Off, Transform, undefined, S);
comprehension(map_filter, [_, Pred, Transform], Off, S) ->
    append_step(Off, Transform, Pred, S);
comprehension(filter, [Var, Pred], Off, S) ->
    append_step(Off, Var, Pred, S).

%% A comprehension that appends `Value' to a list, for the elements that
%% satisfy `Pred' if there is one.
append_step(Off, Value, Pred, S0) ->
    {Init, S1} = node(Off, fun(Id) -> {list, Id, [], []} end, S0),
    {Cond, S2} = node(Off, fun(Id) -> {const, Id, true} end, S1),
    {Single, S3} = node(Off, fun(Id) -> {list, Id, [Value], []} end, S2),
    {Append, S4} = call(Off, <<"_+_">>, [accu, Single], S3),
    {Step, S5} =
        case Pred of
            undefined -> {Append, S4};
            _ -> call(Off, <<"_?_:_">>, [Pred, Append, accu], S4)
        end,
    {Result, S6} = accu(Off, S5),
    {parts(Init, Cond, Step, Result), S6}.

parts(Init, Cond, Step, Result) ->
    #{accu_init => Init, loop_condition => Cond, loop_step => Step, result => Result}.

%% A call whose arguments are expressions, or `accu' for a new reference to
%% the accumulator.
call(Off, Function, Args, S0) ->
    {Exprs, S1} = lists:mapfoldl(
        fun
            (accu, S) -> accu(Off, S);
            (Expr, S) -> {Expr, S}
        end,
        S0,
        Args
    ),
    node(Off, fun(Id) -> {call, Id, undefined, Function, Exprs} end, S1).

accu(Off, #st{accu = Accu} = S) ->
    node(Off, fun(Id) -> {ident, Id, Accu} end, S).

node(Off, Make, S0) ->
    {Id, S1} = new_id(Off, S0),
    {Make(Id), S1}.

%%% State

peek(#st{toks = [Tok | _]}) -> Tok.

peek2(#st{toks = [_, Tok | _]}) -> Tok;
peek2(#st{toks = [Tok]}) -> Tok.

advance(0, S) -> S;
advance(N, S) -> advance(N - 1, advance(S)).

advance(#st{toks = [{eof, _}]} = S) -> S;
advance(#st{toks = [_ | Toks]} = S) -> S#st{toks = Toks}.

%% Consumes a token of `Kind', and gives its offset.
expect(Kind, S) ->
    case peek(S) of
        Tok when element(1, Tok) =:= Kind -> {element(2, Tok), advance(S)};
        Tok -> syntax_error(Tok, <<"'", (atom_to_binary(Kind))/binary, "'">>, S)
    end.

new_id(Off, #st{next_id = Id, positions = Positions} = S) ->
    {Id, S#st{next_id = Id + 1, positions = Positions#{Id => Off}}}.

position(Expr, S) ->
    maps:get(cel_expr_ast:id(Expr), S#st.positions).

%% Drops the position of a node that macro expansion discarded.
forget(Id, #st{positions = Positions} = S) ->
    S#st{positions = maps:remove(Id, Positions)}.

%% The depth of a node that cel-go's visitor counts, which fails the parse
%% past the limit once the rest of it is parsed.
visit_depth(D, #st{max_depth = Max} = S) when D > Max ->
    case lists:keymember(none, 1, S#st.errors) of
        true -> {D, S};
        false -> {D, report(none, <<"max recursion depth exceeded">>, S)}
    end;
visit_depth(D, S) ->
    {D, S}.

report(Off, Message, #st{errors = Errors} = S) ->
    S#st{errors = [{Off, Message} | Errors]}.

-spec syntax_error(cel_expr_lexer:token(), binary(), #st{}) -> no_return().
syntax_error(Tok, Expected, S) ->
    Message =
        <<"Syntax error: mismatched input '", (token_text(Tok))/binary, "' expecting ",
            Expected/binary>>,
    throw({?MODULE, [{element(2, Tok), Message} | S#st.errors]}).

token_text({eof, _}) -> <<"<EOF>">>;
token_text({ident, _, Name}) -> Name;
token_text({esc_ident, _, Name}) -> <<"`", Name/binary, "`">>;
token_text({int, _, Value}) -> integer_to_binary(Value);
token_text({uint, _, Value}) -> <<(integer_to_binary(Value))/binary, "u">>;
token_text({double, _, Text}) -> Text;
token_text({string, _, _}) -> <<"<string>">>;
token_text({bytes, _, _}) -> <<"<bytes>">>;
token_text({Punct, _}) -> atom_to_binary(Punct).
