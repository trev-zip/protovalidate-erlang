%% @doc The lists extension, as cel-go's `ext.Lists' has it at its latest
%% version: `slice', `flatten', `sort', `sortBy' (a macro, over
%% `@sortByAssociatedKeys'), `lists.range', `reverse', `distinct',
%% `hasOnly', `hasAny', `hasAll' and `hasExactly'. `lists.range' makes at
%% most a million elements.
-module(cel_expr_ext_lists).

-export([functions/1]).

%% The most elements `lists.range' makes, as cel-go's default limits it.
-define(MAX_RANGE, 1000000).

%% @doc The extension's functions, comparing values with `Provider'.
-spec functions(cel_expr_provider:provider()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions(Provider) ->
    #{
        {<<"slice">>, receiver} => fun slice/1,
        {<<"flatten">>, receiver} => fun flatten/1,
        {<<"sort">>, receiver} => fun([List]) when is_list(List) -> sort(List, List) end,
        {<<"@sortByAssociatedKeys">>, receiver} => fun([List, Keys]) when
            is_list(List), is_list(Keys)
        ->
            sort(List, Keys)
        end,
        {<<"lists.range">>, global} => fun range/1,
        {<<"reverse">>, receiver} => fun([List]) when is_list(List) -> lists:reverse(List) end,
        {<<"distinct">>, receiver} => fun([List]) when is_list(List) ->
            distinct(List, [], Provider)
        end,
        {<<"hasOnly">>, receiver} => fun([A, B]) when is_list(A), is_list(B) ->
            cel_expr_ext_sets:contains(B, A, Provider)
        end,
        {<<"hasAny">>, receiver} => fun([A, B]) when is_list(A), is_list(B) ->
            cel_expr_ext_sets:intersects(A, B, Provider)
        end,
        {<<"hasAll">>, receiver} => fun([A, B]) when is_list(A), is_list(B) ->
            cel_expr_ext_sets:contains(A, B, Provider)
        end,
        {<<"hasExactly">>, receiver} => fun([A, B]) when is_list(A), is_list(B) ->
            cel_expr_ext_sets:contains(A, B, Provider) andalso
                cel_expr_ext_sets:contains(B, A, Provider)
        end
    }.

slice([List, Start, End]) when is_list(List), is_integer(Start), is_integer(End) ->
    Bounds = [integer_to_binary(Start), <<", ">>, integer_to_binary(End)],
    if
        Start < 0; End < 0 ->
            fail([<<"cannot slice(">>, Bounds, <<"), negative indexes not supported">>]);
        Start > End ->
            fail([
                <<"cannot slice(">>,
                Bounds,
                <<"), start index must be less than or equal to end index">>
            ]);
        End > length(List) ->
            fail([
                <<"cannot slice(">>,
                Bounds,
                <<"), list is length ">>,
                integer_to_binary(length(List))
            ]);
        true ->
            lists:sublist(List, Start + 1, End - Start)
    end.

flatten([List]) when is_list(List) ->
    flatten(List, 1);
flatten([List, Depth]) when is_list(List), is_integer(Depth) ->
    case Depth < 0 of
        true -> fail(<<"level must be non-negative">>);
        false -> flatten(List, Depth)
    end.

flatten(List, 0) ->
    List;
flatten(List, Depth) ->
    lists:append([
        case is_list(E) of
            true -> flatten(E, Depth - 1);
            false -> [E]
        end
     || E <- List
    ]).

%% `List' in the order of its associated `Keys', which must all be of the
%% same comparable type.
sort(List, Keys) when length(List) =/= length(Keys) ->
    fail(
        io_lib:format(
            "@sortByAssociatedKeys() expected a list of the same size as the associated keys list, "
            "but got ~b and ~b elements respectively",
            [length(List), length(Keys)]
        )
    );
sort([], []) ->
    [];
sort(List, [First | _] = Keys) ->
    Type = cel_expr_value:type_name(First),
    lists:member(Type, [
        <<"int">>,
        <<"uint">>,
        <<"double">>,
        <<"bool">>,
        <<"google.protobuf.Duration">>,
        <<"google.protobuf.Timestamp">>,
        <<"string">>,
        <<"bytes">>
    ]) orelse fail(<<"list elements must be comparable">>),
    lists:all(fun(K) -> cel_expr_value:type_name(K) =:= Type end, Keys) orelse
        fail(<<"list elements must have the same type">>),
    Sorted = lists:sort(
        fun({A, _}, {B, _}) -> cel_expr_value:compare(A, B) =/= gt end,
        lists:zip(Keys, List)
    ),
    [V || {_, V} <- Sorted].

range([N]) when is_integer(N) ->
    case N < 0 of
        true ->
            fail([<<"lists.range: size must be non-negative, got ">>, integer_to_binary(N)]);
        false when N > ?MAX_RANGE ->
            fail(
                io_lib:format("lists.range: size ~b exceeds maximum allowed (~b)", [N, ?MAX_RANGE])
            );
        false ->
            lists:seq(0, N - 1)
    end.

distinct([], Seen, _Provider) ->
    lists:reverse(Seen);
distinct([X | Rest], Seen, Provider) ->
    case lists:any(fun(Y) -> cel_expr_value:equal(X, Y, Provider) end, Seen) of
        true -> distinct(Rest, Seen, Provider);
        false -> distinct(Rest, [X | Seen], Provider)
    end.

-spec fail(iodata()) -> no_return().
fail(Message) ->
    cel_expr:error(Message).
