%% @doc The Common Expression Language (CEL, https://cel.dev) for Erlang,
%% Elixir and Gleam: parsing, type checking and evaluation of CEL
%% expressions, with the standard library and the extensions protovalidate
%% uses.
%%
%% Only parsing is implemented so far:
%%
%% ```
%% {ok, Ast} = cel_expr:parse(<<"size(name) > 0 && name.startsWith('a')">>),
%% {error, [Error]} = cel_expr:parse(<<"a +">>),
%% io:format("~ts~n", [cel_expr:format_error(<<"a +">>, Error)]).
%% '''
-module(cel_expr).

-export([parse/1, parse/2, format_error/2]).

-export_type([parse_options/0, parse_error/0]).

-type parse_options() :: cel_expr_parser:options().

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
