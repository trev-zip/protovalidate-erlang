%% @doc The Common Expression Language (CEL, https://cel.dev) for Erlang,
%% Elixir and Gleam: parsing, type checking and evaluation of CEL
%% expressions, with the standard library and the extensions protovalidate
%% uses.
%%
%% An expression is compiled once and evaluated against activations, the
%% values of its variables (see {@link cel_expr_value} for how CEL values
%% are represented):
%%
%% ```
%% {ok, Program} = cel_expr:compile(<<"size(name) > 0 && name.startsWith('a')">>),
%% {ok, true} = cel_expr:eval(Program, #{<<"name">> => <<"abc">>}),
%% {error, <<"no such attribute: name">>} = cel_expr:eval(Program, #{}).
%% '''
%%
%% An environment that declares its variables' types is type-checked as it
%% compiles, as cel-go checks expressions, so that an expression that refers
%% to something undeclared or calls a function with the wrong types fails
%% to compile rather than to evaluate; custom functions then declare their
%% overloads too (see {@link cel_expr_types} for how types are written):
%%
%% ```
%% Env = #{variables => #{<<"name">> => string}},
%% {ok, Program} = cel_expr:compile(<<"size(name) > 0">>, Env),
%% {error, [#{message := <<"found no matching overload for '_>_' applied to '(int, string)'">>}]} =
%%     cel_expr:compile(<<"size(name) > 'a'">>, Env).
%% '''
%%
%% Without declarations, names and functions are resolved as the
%% expression is evaluated.
%%
%% Extension libraries are opt-in, as cel-go's are, at their latest
%% versions: `extensions => [strings, optional]' adds the strings extension
%% ({@link cel_expr_ext_strings}) and optional types
%% ({@link cel_expr_ext_optional}), which bring their syntax (`a.?b',
%% `a[?b]', `[?x]', `{?k: v}') with them. The others are `bindings'
%% (`cel.bind', and `cel.@block'), `comprehensions' (two-variable
%% comprehensions), `encoders' ({@link cel_expr_ext_encoders}), `lists'
%% ({@link cel_expr_ext_lists}), `math' ({@link cel_expr_ext_math}),
%% `network' ({@link cel_expr_ext_network}), `protos' (`proto.getExt' and
%% `proto.hasExt'), `regex' ({@link cel_expr_ext_regex}, which needs
%% `optional' too), `sets' ({@link cel_expr_ext_sets}), and `block', the
%% test-only macros cel-go's conformance tests write `cel.@block' with.
%%
%% `matches', as the regex extension, takes RE2's syntax, which OTP's `re' runs by default, refusing
%% patterns it would run with another meaning, such as lookarounds and
%% backreferences, and limiting how far it backtracks. `regex => re2' runs
%% patterns on RE2 itself, through the NIF of the re2 package
%% (https://hex.pm/packages/re2), with RE2's exact meaning and in time
%% linear in the subject; an application that wants it depends on re2,
%% which `cel_expr' does not.
-module(cel_expr).

-export([parse/1, parse/2, format_error/2, check/2, compile/1, compile/2, eval/2, error/1]).

-export_type([parse_options/0, parse_error/0, env/0, program/0, activation/0]).

-compile({no_auto_import, [error/1, error/2]}).

-type parse_options() :: cel_expr_parser:options().

%% How an expression is parsed (see {@link cel_expr_parser}), checked when
%% `variables' declares the variables' types (with `function_types'
%% declaring custom functions' overloads, as argument types, a receiver's
%% first, and a result type), and evaluated (see {@link cel_expr_eval}),
%% with `regex' choosing what runs `matches' and the regex extension.
-type env() :: #{
    parse => parse_options(),
    variables => #{binary() => cel_expr_types:type()},
    function_types => #{
        {binary(), global | receiver} => [{[cel_expr_types:type()], cel_expr_types:type()}]
    },
    container => binary(),
    constants => #{binary() => cel_expr_value:value()},
    provider => cel_expr_provider:provider(),
    extensions => [cel_expr_eval:extension()],
    functions => #{{binary(), global | receiver} => cel_expr_eval:function_impl()},
    regex => cel_expr_stdlib:regex_backend()
}.

-type program() :: cel_expr_eval:program().

-type activation() :: cel_expr_eval:activation().

-type parse_error() :: cel_expr_parser:error().

%% Snippets of longer lines are left out of formatted errors.
-define(MAX_SNIPPET_LENGTH, 16384).

%% @equiv parse(Source, #{})
-spec parse(unicode:chardata()) -> {ok, cel_expr_ast:ast()} | {error, [parse_error()]}.
parse(Source) ->
    parse(Source, #{}).

%% @doc Parses the CEL expression `Source' (see {@link cel_expr_parser} for
%% the options). The errors are in source order; those without a location
%% are about the whole expression and come first.
-spec parse(unicode:chardata(), parse_options()) ->
    {ok, cel_expr_ast:ast()} | {error, [parse_error()]}.
parse(Source, Options) when is_binary(Source) ->
    cel_expr_parser:parse(Source, Options);
parse(Source, Options) ->
    case unicode:characters_to_binary(Source) of
        Binary when is_binary(Binary) -> cel_expr_parser:parse(Binary, Options);
        _ -> {error, [#{message => <<"invalid UTF-8">>, location => none}]}
    end.

%% @equiv compile(Source, #{})
-spec compile(unicode:chardata()) -> {ok, program()} | {error, [parse_error()]}.
compile(Source) ->
    compile(Source, #{}).

%% @doc Compiles the CEL expression `Source' for evaluation in `Env'. An
%% environment whose `regex' backend cannot be used, such as `re2' without
%% the re2 package, fails to compile anything, as does one with the regex
%% extension but not the optional one, whose types `regex.extract' gives.
-spec compile(unicode:chardata(), env()) -> {ok, program()} | {error, [parse_error()]}.
compile(Source, Env) ->
    maybe
        ok ?= cel_expr_stdlib:regex_backend(maps:get(regex, Env, re)),
        ok ?= required_extensions(maps:get(extensions, Env, [])),
        compile_checked(Source, Env)
    else
        {error, Message} when is_binary(Message) ->
            {error, [#{message => Message, location => none}]}
    end.

required_extensions(Extensions) ->
    case lists:member(regex, Extensions) andalso not lists:member(optional, Extensions) of
        true -> {error, <<"the regex extension needs the optional extension">>};
        false -> ok
    end.

compile_checked(Source, Env) ->
    %% Extensions come with their macros, and the optional extension with
    %% its syntax.
    Extensions = maps:get(extensions, Env, []),
    ParseOptions = maps:merge(
        #{extensions => Extensions, optional_syntax => lists:member(optional, Extensions)},
        maps:get(parse, Env, #{})
    ),
    case parse(Source, ParseOptions) of
        {ok, Ast} when is_map_key(variables, Env) ->
            case check(Ast, Env) of
                {ok, _} -> {ok, cel_expr_eval:plan(Ast, Env)};
                {error, _} = Error -> Error
            end;
        {ok, Ast} ->
            {ok, cel_expr_eval:plan(Ast, Env)};
        {error, _} = Error ->
            Error
    end.

%% @doc Type-checks a parsed expression in an environment that declares its
%% variables: each node's type, by ID, and the expression's (`output').
-spec check(cel_expr_ast:ast(), env()) ->
    {ok, cel_expr_checker:checked()} | {error, [parse_error()]}.
check(Ast, Env) ->
    Overloads = [
        {Name, Style, Args, Result}
     || {Name, Style} := Signatures <- maps:get(function_types, Env, #{}),
        {Args, Result} <- Signatures
    ],
    CheckerEnv = maps:with([container, provider, extensions], Env),
    cel_expr_checker:check(Ast, CheckerEnv#{
        variables => maps:get(variables, Env, #{}), functions => Overloads
    }).

%% @doc Evaluates a compiled expression with the variables of
%% `Activation'.
-spec eval(program(), activation()) -> {ok, cel_expr_value:value()} | {error, binary()}.
eval(Program, Activation) ->
    cel_expr_eval:eval(Program, Activation).

%% @doc Fails the evaluation of an expression with `Message', from a custom
%% function.
-spec error(unicode:chardata()) -> no_return().
error(Message) ->
    cel_expr_value:error(unicode:characters_to_binary(Message)).

%% @doc An error of the expression `Source' as cel-go displays it: its
%% location and message, and the line it is on with a caret below the
%% column.
%%
%% ```
%% ERROR: <input>:1:4: Syntax error: mismatched input '<EOF>' expecting an expression
%%  | a +
%%  | ...^
%% '''
-spec format_error(unicode:chardata(), parse_error()) -> binary().
format_error(Source, #{message := Message, location := none}) when is_binary(Source) ->
    iolist_to_binary(["ERROR: <input>:-1:0: ", Message]);
format_error(Source, #{message := Message, location := {Line, Column}}) when is_binary(Source) ->
    Header = io_lib:format("ERROR: <input>:~b:~b: ", [Line, Column + 1]),
    Lines = binary:split(Source, <<"\n">>, [global]),
    Snippet =
        case Line =< length(Lines) of
            true ->
                case lists:nth(Line, Lines) of
                    Text when byte_size(Text) =< ?MAX_SNIPPET_LENGTH ->
                        Chars = unicode:characters_to_list(
                            binary:replace(Text, <<"\t">>, <<" ">>, [global])
                        ),
                        Before = [dot(C) || C <- lists:sublist(Chars, Column)],
                        Caret =
                            case lists:nthtail(min(Column, length(Chars)), Chars) of
                                [C | _] when C >= 16#80 -> <<"\x{FF3E}"/utf8>>;
                                _ -> <<"^">>
                            end,
                        ["\n | ", Chars, "\n | ", Before, Caret];
                    _ ->
                        []
                end;
            false ->
                []
        end,
    %% The source is valid UTF-8, or it would not have parsed.
    <<_/binary>> = Formatted = unicode:characters_to_binary([Header, Message, Snippet]),
    Formatted;
format_error(Source, Error) ->
    format_error(unicode:characters_to_binary(Source), Error).

dot(C) when C >= 16#80 -> <<"\x{FF0E}"/utf8>>;
dot(_) -> $..
