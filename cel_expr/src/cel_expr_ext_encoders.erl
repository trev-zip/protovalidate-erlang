%% @doc The encoders extension, as cel-go's `ext.Encoders' has it:
%% `base64.encode' and `base64.decode', with the standard alphabet, which
%% decoding accepts with or without padding.
-module(cel_expr_ext_encoders).

-export([functions/0]).

%% @doc The extension's functions.
-spec functions() -> #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions() ->
    #{
        {<<"base64.encode">>, global} => fun encode/1,
        {<<"base64.decode">>, global} => fun decode/1
    }.

encode([{bytes, Bytes}]) -> base64:encode(Bytes).

decode([String]) when is_binary(String) ->
    case binary:match(String, [<<" ">>, <<"\t">>]) of
        nomatch ->
            try
                {bytes, base64:decode(String, #{padding => false})}
            catch
                error:_ -> cel_expr:error(<<"illegal base64 data">>)
            end;
        _ ->
            cel_expr:error(<<"illegal base64 data">>)
    end.
