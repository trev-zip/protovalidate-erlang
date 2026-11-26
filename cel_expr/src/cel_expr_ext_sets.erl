%% @doc The sets extension, as cel-go's `ext.Sets' has it: `sets.contains',
%% `sets.equivalent' and `sets.intersects', on lists whose elements compare
%% with CEL's equality, so that `1', `1u' and `1.0' are the same element.
-module(cel_expr_ext_sets).

-export([functions/1, contains/3, intersects/3]).

%% @doc The extension's functions, comparing values with `Provider'.
-spec functions(cel_expr_provider:provider()) ->
    #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions(Provider) ->
    #{
        {<<"sets.contains">>, global} => fun([A, B]) when is_list(A), is_list(B) ->
            contains(A, B, Provider)
        end,
        {<<"sets.equivalent">>, global} => fun([A, B]) when is_list(A), is_list(B) ->
            contains(A, B, Provider) andalso contains(B, A, Provider)
        end,
        {<<"sets.intersects">>, global} => fun([A, B]) when is_list(A), is_list(B) ->
            intersects(A, B, Provider)
        end
    }.

%% @doc Whether every element of `B' is in `A'.
-spec contains([cel_expr_value:value()], [cel_expr_value:value()], cel_expr_provider:provider()) ->
    boolean().
contains(A, B, Provider) ->
    lists:all(fun(X) -> member(X, A, Provider) end, B).

%% @doc Whether `A' and `B' have an element in common.
-spec intersects([cel_expr_value:value()], [cel_expr_value:value()], cel_expr_provider:provider()) ->
    boolean().
intersects(A, B, Provider) ->
    lists:any(fun(X) -> member(X, B, Provider) end, A).

member(X, List, Provider) ->
    lists:any(fun(Y) -> cel_expr_value:equal(X, Y, Provider) end, List).
