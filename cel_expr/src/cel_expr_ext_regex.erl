%% @doc The regex extension, as cel-go's `ext.Regex' has it:
%% `regex.extract', `regex.extractAll' and `regex.replace', whose patterns
%% have RE2's syntax and run on what runs `matches' (see {@link cel_expr}).
%%
%% `regex.extract' gives an optional of the first match, and
%% `regex.extractAll' a list of all of them. A pattern with a capturing
%% group gives the group's text instead, leaving out matches where it is
%% empty, and one with more groups is an error. `regex.replace' replaces
%% every match, or the first `count' if that is not negative, with a
%% string where `\1' to `\9' stand for the groups' text, `\0' for the
%% whole match's, and `\\' for a backslash.
%%
%% Matches are those Go's `regexp' finds: they do not overlap, and an empty
%% one does not follow another match immediately. The `re' backend finds the
%% same ones, but the text it has for a group that repeats and can match
%% the empty string, as in `(b*)+', may be the empty string of a last
%% repetition, where RE2 has the text of the one before.
-module(cel_expr_ext_regex).

-export([functions/1, function/3]).

%% How a function compiles its pattern.
-type compile() :: fun((binary()) -> cel_expr_stdlib:regex_search()).

%% @doc The extension's functions, running patterns on `Backend'.
-spec functions(cel_expr_stdlib:regex_backend()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions(Backend) ->
    functions_with(fun(Pattern) -> cel_expr_stdlib:regex_search(Pattern, Backend) end).

%% @doc The function called `Name' for calls with the pattern `Pattern',
%% which is compiled now, once. One that does not compile fails the calls
%% that use it.
-spec function(binary(), binary(), cel_expr_stdlib:regex_backend()) ->
    cel_expr_eval:function_impl().
function(Name, Pattern, Backend) ->
    Functions =
        try cel_expr_stdlib:regex_search(Pattern, Backend) of
            Search -> functions_with(fun(_) -> Search end)
        catch
            throw:{cel_expr_error, _} -> functions(Backend)
        end,
    map_get({Name, global}, Functions).

-spec functions_with(compile()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions_with(Compile) ->
    #{
        {<<"regex.extract">>, global} => fun([S, Pattern]) when is_binary(S), is_binary(Pattern) ->
            extract(S, single_group(Pattern, Compile))
        end,
        {<<"regex.extractAll">>, global} => fun([S, Pattern]) when
            is_binary(S), is_binary(Pattern)
        ->
            extract_all(S, single_group(Pattern, Compile))
        end,
        {<<"regex.replace">>, global} => fun
            ([S, Pattern, Replacement]) when
                is_binary(S), is_binary(Pattern), is_binary(Replacement)
            ->
                replace(S, Compile(Pattern), Replacement, -1);
            ([S, Pattern, Replacement, 0]) when
                is_binary(S), is_binary(Pattern), is_binary(Replacement)
            ->
                %% As in cel-go, without looking at the pattern.
                S;
            ([S, Pattern, Replacement, Count]) when
                is_binary(S), is_binary(Pattern), is_binary(Replacement), is_integer(Count)
            ->
                replace(S, Compile(Pattern), Replacement, Count)
        end
    }.

%%% Extracting

single_group(Pattern, Compile) ->
    Search = Compile(Pattern),
    case cel_expr_stdlib:regex_groups(Search) of
        Groups when Groups > 1 ->
            cel_expr:error([
                <<"regular expression has more than one capturing group: '">>, Pattern, <<"'">>
            ]);
        _ ->
            Search
    end.

extract(S, Search) ->
    case cel_expr_stdlib:regex_find(S, Search, 0) of
        nomatch ->
            optional_none;
        Match ->
            case extracted(S, Match) of
                {true, Text} -> {optional, Text};
                false -> optional_none
            end
    end.

extract_all(S, Search) ->
    lists:filtermap(fun(Match) -> extracted(S, Match) end, find_all(S, Search, -1)).

extracted(S, {Start, End, []}) -> {true, binary:part(S, Start, End - Start)};
extracted(_S, {_, _, [<<>>]}) -> false;
extracted(_S, {_, _, [Group]}) -> {true, Group}.

%%% Replacing

replace(S, Search, Replacement, Count) ->
    case find_all(S, Search, Count) of
        [] ->
            %% As in cel-go, the replacement is only read for a match.
            S;
        Matches ->
            Template = template(Replacement, Replacement, cel_expr_stdlib:regex_groups(Search)),
            replace_matches(S, 0, Matches, Template, [])
    end.

replace_matches(S, Last, [{Start, End, Groups} | Matches], Template, Acc) ->
    Texts = list_to_tuple([binary:part(S, Start, End - Start) | Groups]),
    Replaced = [
        case Part of
            {group, N} -> element(N + 1, Texts);
            _ -> Part
        end
     || Part <- Template
    ],
    Acc1 = [Acc, binary:part(S, Last, Start - Last), Replaced],
    replace_matches(S, End, Matches, Template, Acc1);
replace_matches(S, Last, [], _Template, Acc) ->
    iolist_to_binary([Acc, binary:part(S, Last, byte_size(S) - Last)]).

%% A replacement as text and groups, of which the pattern has `Groups'.
template(Rest, Replacement, Groups) ->
    case binary:split(Rest, <<"\\">>) of
        [Text] ->
            [Text];
        [Text, <<$\\, After/binary>>] ->
            [Text, <<"\\">> | template(After, Replacement, Groups)];
        [Text, <<D, After/binary>>] when D >= $0, D =< $9, D - $0 =< Groups ->
            [Text, {group, D - $0} | template(After, Replacement, Groups)];
        [_, <<D, _/binary>>] when D >= $0, D =< $9 ->
            invalid_replacement(Replacement, [
                <<"references group ">>,
                D,
                <<" but regex has only ">>,
                integer_to_binary(Groups),
                <<" group(s)">>
            ]);
        [_, <<>>] ->
            invalid_replacement(Replacement, <<"\\ not allowed at end">>);
        [_, _] ->
            invalid_replacement(Replacement, <<"\\ must be followed by a digit or \\">>)
    end.

-spec invalid_replacement(binary(), unicode:chardata()) -> no_return().
invalid_replacement(Replacement, Reason) ->
    cel_expr:error([<<"invalid replacement string: '">>, Replacement, <<"' ">>, Reason]).

%%% Finding matches

%% The first `Count' matches, or all of them if it is negative.
find_all(S, Search, Count) ->
    find_all(S, Search, Count, 0, none).

%% `Previous' is where the last match ended.
find_all(_S, _Search, 0, _Offset, _Previous) ->
    [];
find_all(S, Search, Count, Offset, Previous) ->
    case cel_expr_stdlib:regex_find(S, Search, Offset) of
        nomatch ->
            [];
        {_, End, _} = Match when End > Offset ->
            [Match | find_all(S, Search, Count - 1, End, End)];
        {Previous, Previous, _} ->
            next(S, Search, Count, Offset, Previous);
        {_, End, _} = Match ->
            [Match | next(S, Search, Count - 1, Offset, End)]
    end.

%% Goes on after the character at `Offset', where a match was empty.
next(S, Search, Count, Offset, Previous) ->
    case S of
        <<_:Offset/binary, C/utf8, _/binary>> ->
            find_all(S, Search, Count, Offset + byte_size(<<C/utf8>>), Previous);
        _ ->
            []
    end.
