%% @doc A reader of the protobuf text format, without schemas, for the
%% conformance tests' data files.
%%
%% A message is a list of `{Field, Value}' in order, a repeated field
%% appearing once per element. A value is `{message, Fields}', `{string,
%% Binary}' (adjacent strings joined, escapes interpreted), or `{word,
%% Binary}' for numbers, enum names, `true', `inf' and the like. Extension
%% and `Any' type URLs in brackets are field names as written inside them.
-module(cel_expr_textproto).

-export([parse/1, get/2, get/3, all/2]).

-spec parse(binary()) -> [{binary(), term()}].
parse(Text) ->
    {Fields, []} = fields(tokens(Text, [])),
    Fields.

%% @doc The value of a field, or `undefined'.
get(Field, Message) ->
    get(Field, Message, undefined).

get(Field, Message, Default) ->
    case lists:keyfind(Field, 1, Message) of
        {_, Value} -> Value;
        false -> Default
    end.

%% @doc Every value of a repeated field.
all(Field, Message) ->
    [V || {F, V} <- Message, F =:= Field].

%%% Parsing

fields([Close | _] = Toks) when Close =:= '}'; Close =:= '>' ->
    {[], Toks};
fields([]) ->
    {[], []};
fields(Toks0) ->
    {Name, Toks1} = field_name(Toks0),
    Toks2 =
        case Toks1 of
            [':' | T] -> T;
            T -> T
        end,
    {Values, Toks3} = values(Toks2),
    Toks4 =
        case Toks3 of
            [Sep | T4] when Sep =:= ','; Sep =:= ';' -> T4;
            T4 -> T4
        end,
    {Rest, Toks5} = fields(Toks4),
    {[{Name, V} || V <- Values] ++ Rest, Toks5}.

field_name([{word, Name} | Toks]) ->
    {Name, Toks};
field_name(['[' | Toks]) ->
    {Parts, [']' | Rest]} = lists:splitwith(fun(T) -> T =/= ']' end, Toks),
    {iolist_to_binary([word_text(P) || P <- Parts]), Rest}.

word_text({word, W}) -> W;
word_text('/') -> <<"/">>;
word_text('.') -> <<".">>.

values(['[' | Toks]) ->
    list_values(Toks, []);
values(Toks) ->
    {Value, Rest} = value(Toks),
    {[Value], Rest}.

list_values([']' | Toks], Acc) ->
    {lists:reverse(Acc), Toks};
list_values([',' | Toks], Acc) ->
    list_values(Toks, Acc);
list_values(Toks, Acc) ->
    {Value, Rest} = value(Toks),
    list_values(Rest, [Value | Acc]).

value([Open | Toks]) when Open =:= '{'; Open =:= '<' ->
    {Fields, [_Close | Rest]} = fields(Toks),
    {{message, Fields}, Rest};
value([{string, _} | _] = Toks) ->
    {Strings, Rest} = lists:splitwith(
        fun(T) -> is_tuple(T) andalso element(1, T) =:= string end, Toks
    ),
    {{string, iolist_to_binary([S || {string, S} <- Strings])}, Rest};
value(['-', {word, W} | Rest]) ->
    {{word, <<"-", W/binary>>}, Rest};
value([{word, W} | Rest]) ->
    {{word, W}, Rest}.

%%% Tokens

tokens(<<>>, Acc) ->
    lists:reverse(Acc);
tokens(<<C, Rest/binary>>, Acc) when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r ->
    tokens(Rest, Acc);
tokens(<<$#, Rest/binary>>, Acc) ->
    case binary:split(Rest, <<"\n">>) of
        [_, After] -> tokens(After, Acc);
        [_] -> lists:reverse(Acc)
    end;
tokens(<<Q, Rest/binary>>, Acc) when Q =:= $"; Q =:= $' ->
    {String, After} = string(Rest, Q, []),
    tokens(After, [{string, String} | Acc]);
tokens(<<C, Rest/binary>>, Acc) when
    C =:= ${;
    C =:= $};
    C =:= $[;
    C =:= $];
    C =:= $:;
    C =:= $,;
    C =:= $;;
    C =:= $<;
    C =:= $>;
    C =:= $-;
    C =:= $/
->
    tokens(Rest, [list_to_atom([C]) | Acc]);
tokens(Bin, Acc) ->
    {Word, Rest} = word(Bin, 0),
    tokens(Rest, [{word, Word} | Acc]).

word(Bin, N) ->
    case Bin of
        <<_:N/binary, C, _/binary>> when
            (C >= $a andalso C =< $z) orelse
                (C >= $A andalso C =< $Z) orelse
                (C >= $0 andalso C =< $9) orelse
                C =:= $_ orelse C =:= $. orelse C =:= $+ orelse C =:= $-
        ->
            word(Bin, N + 1);
        _ when N > 0 ->
            split_binary(Bin, N)
    end.

string(<<Q, Rest/binary>>, Q, Acc) ->
    {iolist_to_binary(lists:reverse(Acc)), Rest};
string(<<$\\, Rest/binary>>, Q, Acc) ->
    {Value, After} = escape(Rest),
    string(After, Q, [Value | Acc]);
string(<<C, Rest/binary>>, Q, Acc) ->
    string(Rest, Q, [C | Acc]).

escape(<<C, Rest/binary>>) when C >= $0, C =< $7 ->
    {Digits, After} = octal(<<C, Rest/binary>>, 0),
    {binary_to_integer(Digits, 8) band 255, After};
escape(<<X, Rest/binary>>) when X =:= $x; X =:= $X ->
    {Digits, After} = hex(Rest, 0, 2),
    {binary_to_integer(Digits, 16), After};
escape(<<$u, Hex:4/binary, Rest/binary>>) ->
    {<<(binary_to_integer(Hex, 16))/utf8>>, Rest};
escape(<<$U, Hex:8/binary, Rest/binary>>) ->
    {<<(binary_to_integer(Hex, 16))/utf8>>, Rest};
escape(<<C, Rest/binary>>) ->
    Value =
        case C of
            $n -> $\n;
            $t -> $\t;
            $r -> $\r;
            $a -> 7;
            $b -> 8;
            $f -> 12;
            $v -> 11;
            _ -> C
        end,
    {Value, Rest}.

octal(Bin, N) when N < 3 ->
    case Bin of
        <<_:N/binary, C, _/binary>> when C >= $0, C =< $7 -> octal(Bin, N + 1);
        _ -> split_binary(Bin, N)
    end;
octal(Bin, N) ->
    split_binary(Bin, N).

hex(Bin, N, Max) when N < Max ->
    case Bin of
        <<_:N/binary, C, _/binary>> when
            (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse
                (C >= $A andalso C =< $F)
        ->
            hex(Bin, N + 1, Max);
        _ ->
            split_binary(Bin, N)
    end;
hex(Bin, N, _Max) ->
    split_binary(Bin, N).
