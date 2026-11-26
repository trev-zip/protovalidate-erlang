%% @doc The CEL lexer: turns an expression's source into tokens.
%%
%% Offsets count code points from the start of the source, as CEL's source
%% positions do. Escape sequences in string and bytes literals are
%% interpreted here, so the parser sees their values.
%%
%% The rules follow the grammar of cel-go (`CEL.g4'), which the language
%% definition's lexis summarizes: the longest match wins, so `1.' is the int
%% `1' followed by `.', and `br"..."' is a raw bytes literal while `rb' is an
%% identifier.
-module(cel_expr_lexer).

-export([tokens/1]).

-export_type([token/0, offset/0, error/0]).

-define(IS_HEX(C),
    ((C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F))
).

-type offset() :: non_neg_integer().

-type punct() ::
    '=='
    | '!='
    | '<'
    | '<='
    | '>='
    | '>'
    | '&&'
    | '||'
    | '['
    | ']'
    | '{'
    | '}'
    | '('
    | ')'
    | '.'
    | ','
    | '-'
    | '!'
    | '?'
    | ':'
    | '+'
    | '*'
    | '/'
    | '%'
    | in
    | true
    | false
    | null.

%% Number literals carry their unsigned values, as the parser applies the
%% sign of a negative literal; a double carries its text.
-type token() ::
    {punct(), offset()}
    | {ident, offset(), binary()}
    | {esc_ident, offset(), binary()}
    | {int, offset(), non_neg_integer()}
    | {uint, offset(), non_neg_integer()}
    | {double, offset(), binary()}
    | {string, offset(), binary()}
    | {bytes, offset(), binary()}
    | {eof, offset()}.

%% Where the source stops being valid and why.
-type error() :: {offset(), binary()}.

%% @doc The tokens of `Source', ending with `eof'.
-spec tokens(binary()) -> {ok, [token()]} | {error, error()}.
tokens(Source) ->
    try
        {ok, scan(Source, 0, [])}
    catch
        throw:{?MODULE, Error} -> {error, Error}
    end.

scan(<<>>, Off, Acc) ->
    lists:reverse(Acc, [{eof, Off}]);
scan(<<C, Rest/binary>>, Off, Acc) when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r; C =:= $\f ->
    scan(Rest, Off + 1, Acc);
scan(<<"//", Rest/binary>>, Off, Acc) ->
    {Rest1, Off1} = comment(Rest, Off + 2),
    scan(Rest1, Off1, Acc);
scan(<<Two:2/binary, Rest/binary>>, Off, Acc) when
    Two =:= <<"==">>;
    Two =:= <<"!=">>;
    Two =:= <<"<=">>;
    Two =:= <<">=">>;
    Two =:= <<"&&">>;
    Two =:= <<"||">>
->
    scan(Rest, Off + 2, [{binary_to_atom(Two), Off} | Acc]);
scan(<<$., D, _/binary>> = Bin, Off, Acc) when D >= $0, D =< $9 ->
    {Token, Rest, Off1} = number(Bin, Off),
    scan(Rest, Off1, [Token | Acc]);
scan(<<C, Rest/binary>>, Off, Acc) when
    C =:= $<;
    C =:= $>;
    C =:= $[;
    C =:= $];
    C =:= ${;
    C =:= $};
    C =:= $(;
    C =:= $);
    C =:= $.;
    C =:= $,;
    C =:= $-;
    C =:= $!;
    C =:= $?;
    C =:= $:;
    C =:= $+;
    C =:= $*;
    C =:= $/;
    C =:= $%
->
    scan(Rest, Off + 1, [{list_to_atom([C]), Off} | Acc]);
scan(<<C, _/binary>> = Bin, Off, Acc) when C >= $0, C =< $9 ->
    {Token, Rest, Off1} = number(Bin, Off),
    scan(Rest, Off1, [Token | Acc]);
scan(<<Q, _/binary>> = Bin, Off, Acc) when Q =:= $"; Q =:= $' ->
    {Token, Rest, Off1} = string(Bin, Off, Off, string, false),
    scan(Rest, Off1, [Token | Acc]);
scan(<<$`, Rest/binary>>, Off, Acc) ->
    {Token, Rest1, Off1} = escaped_ident(Rest, Off),
    scan(Rest1, Off1, [Token | Acc]);
scan(<<C, _/binary>> = Bin, Off, Acc) when
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse C =:= $_
->
    {Name, Rest} = ident(Bin, 0),
    Off1 = Off + byte_size(Name),
    case {Name, Rest} of
        {_, <<Q, _/binary>>} when Q =:= $"; Q =:= $' ->
            case literal_prefix(Name) of
                {Kind, Raw} ->
                    {Token, Rest1, Off2} = string(Rest, Off, Off1, Kind, Raw),
                    scan(Rest1, Off2, [Token | Acc]);
                ident ->
                    scan(Rest, Off1, [word(Name, Off) | Acc])
            end;
        _ ->
            scan(Rest, Off1, [word(Name, Off) | Acc])
    end;
scan(Bin, Off, _Acc) ->
    [C | _] = characters(Bin),
    recognition_error(Off, [C]).

comment(<<$\n, _/binary>> = Bin, Off) ->
    {Bin, Off};
comment(<<>>, Off) ->
    {<<>>, Off};
comment(Bin, Off) ->
    {_, Rest} = next_char(Bin, Off),
    comment(Rest, Off + 1).

word(<<"in">>, Off) -> {in, Off};
word(<<"true">>, Off) -> {true, Off};
word(<<"false">>, Off) -> {false, Off};
word(<<"null">>, Off) -> {null, Off};
word(Name, Off) -> {ident, Off, Name}.

%% The identifiers that, directly followed by a quote, start a string or
%% bytes literal instead, and whether it is raw.
literal_prefix(<<R>>) when R =:= $r; R =:= $R -> {string, true};
literal_prefix(<<B>>) when B =:= $b; B =:= $B -> {bytes, false};
literal_prefix(<<B, R>>) when (B =:= $b orelse B =:= $B), (R =:= $r orelse R =:= $R) ->
    {bytes, true};
literal_prefix(_) ->
    ident.

ident(Bin, N) ->
    case Bin of
        <<_:N/binary, C, _/binary>> when
            (C >= $a andalso C =< $z) orelse
                (C >= $A andalso C =< $Z) orelse
                (C >= $0 andalso C =< $9) orelse
                C =:= $_
        ->
            ident(Bin, N + 1);
        <<Name:N/binary, Rest/binary>> ->
            {Name, Rest}
    end.

escaped_ident(Bin, Off) ->
    case escaped_ident_chars(Bin, 0) of
        0 ->
            recognition_error(Off, "`" ++ prefix_chars(Bin, 1));
        N ->
            case Bin of
                <<Name:N/binary, $`, Rest/binary>> ->
                    {{esc_ident, Off, Name}, Rest, Off + N + 2};
                _ ->
                    recognition_error(Off, "`" ++ prefix_chars(Bin, N + 1))
            end
    end.

escaped_ident_chars(Bin, N) ->
    case Bin of
        <<_:N/binary, C, _/binary>> when
            (C >= $a andalso C =< $z) orelse
                (C >= $A andalso C =< $Z) orelse
                (C >= $0 andalso C =< $9) orelse
                C =:= $_ orelse
                C =:= $. orelse
                C =:= $- orelse
                C =:= $/ orelse
                C =:= $\s
        ->
            escaped_ident_chars(Bin, N + 1);
        _ ->
            N
    end.

%%% Numbers

number(<<"0x", H, _/binary>> = Bin, Off) when ?IS_HEX(H) ->
    {Digits, Rest} = digits(binary_part(Bin, 2, byte_size(Bin) - 2), fun is_hex/1),
    Value = binary_to_integer(Digits, 16),
    Len = 2 + byte_size(Digits),
    unsigned_suffix(Value, Rest, Off, Len);
number(Bin, Off) ->
    {Int, Rest} = digits(Bin, fun is_digit/1),
    case Rest of
        <<$., D, _/binary>> when D >= $0, D =< $9 ->
            {Frac, Rest1} = digits(binary_part(Rest, 1, byte_size(Rest) - 1), fun is_digit/1),
            {Exp, Rest2} = exponent(Rest1),
            Text = <<Int/binary, $., Frac/binary, Exp/binary>>,
            {{double, Off, Text}, Rest2, Off + byte_size(Text)};
        _ ->
            case exponent(Rest) of
                {<<>>, _} ->
                    unsigned_suffix(binary_to_integer(Int), Rest, Off, byte_size(Int));
                {Exp, Rest1} ->
                    Text = <<Int/binary, Exp/binary>>,
                    {{double, Off, Text}, Rest1, Off + byte_size(Text)}
            end
    end.

unsigned_suffix(Value, <<U, Rest/binary>>, Off, Len) when U =:= $u; U =:= $U ->
    {{uint, Off, Value}, Rest, Off + Len + 1};
unsigned_suffix(Value, Rest, Off, Len) ->
    {{int, Off, Value}, Rest, Off + Len}.

%% An exponent, if one follows: an `e' not followed by digits is the start
%% of an identifier instead.
exponent(<<E, Rest/binary>> = Bin) when E =:= $e; E =:= $E ->
    {Sign, Rest1} =
        case Rest of
            <<S, R/binary>> when S =:= $+; S =:= $- -> {<<S>>, R};
            _ -> {<<>>, Rest}
        end,
    case digits(Rest1, fun is_digit/1) of
        {<<>>, _} -> {<<>>, Bin};
        {Digits, Rest2} -> {<<E, Sign/binary, Digits/binary>>, Rest2}
    end;
exponent(Bin) ->
    {<<>>, Bin}.

digits(Bin, Pred) ->
    digits(Bin, Pred, 0).

digits(Bin, Pred, N) ->
    case Bin of
        <<_:N/binary, C, _/binary>> ->
            case Pred(C) of
                true -> digits(Bin, Pred, N + 1);
                false -> split_binary(Bin, N)
            end;
        _ ->
            split_binary(Bin, N)
    end.

is_digit(C) -> C >= $0 andalso C =< $9.

is_hex(C) -> ?IS_HEX(C).

%%% Strings

%% A string or bytes literal whose quotes start `Bin', at `QuoteOff', its
%% prefix at `Start'.
string(Bin, Start, QuoteOff, Kind, Raw) ->
    {Quote, Len} =
        case Bin of
            <<"\"\"\"", _/binary>> -> {<<"\"\"\"">>, 3};
            <<"'''", _/binary>> -> {<<"'''">>, 3};
            <<Q, _/binary>> -> {<<Q>>, 1}
        end,
    <<_:Len/binary, Body/binary>> = Bin,
    Ctx = #{start => Start, kind => Kind, raw => Raw, quote => Quote},
    {Value, Rest, Off} = body(Body, QuoteOff + Len, Ctx, []),
    Token =
        case Kind of
            string -> {string, Start, Value};
            bytes -> {bytes, Start, Value}
        end,
    {Token, Rest, Off}.

body(Bin, Off, #{quote := Quote} = Ctx, Acc) ->
    QLen = byte_size(Quote),
    case Bin of
        <<Quote:QLen/binary, Rest/binary>> ->
            {iolist_to_binary(lists:reverse(Acc)), Rest, Off + QLen};
        <<>> ->
            unterminated(Ctx);
        <<C, _/binary>> when QLen =:= 1, (C =:= $\n orelse C =:= $\r) ->
            unterminated(Ctx);
        <<"\r\n", Rest/binary>> ->
            body(Rest, Off + 2, Ctx, [$\n | Acc]);
        <<$\r, Rest/binary>> ->
            body(Rest, Off + 1, Ctx, [$\n | Acc]);
        <<$\\, Rest/binary>> when not map_get(raw, Ctx) ->
            {Value, Rest1, Len} = escape(Rest, Ctx),
            body(Rest1, Off + 1 + Len, Ctx, [Value | Acc]);
        _ ->
            {Char, Rest} = next_char(Bin, Off),
            body(Rest, Off + 1, Ctx, [Char | Acc])
    end.

%% The value of the escape sequence after a backslash, what follows it,
%% and its length in characters.
escape(<<C, Rest/binary>>, _Ctx) when
    C =:= $a;
    C =:= $b;
    C =:= $f;
    C =:= $n;
    C =:= $r;
    C =:= $t;
    C =:= $v;
    C =:= $\\;
    C =:= $?;
    C =:= $";
    C =:= $';
    C =:= $`
->
    {simple_escape(C), Rest, 1};
escape(<<X, H1, H2, Rest/binary>>, Ctx) when (X =:= $x orelse X =:= $X), ?IS_HEX(H1), ?IS_HEX(H2) ->
    {code_unit(binary_to_integer(<<H1, H2>>, 16), Ctx), Rest, 3};
escape(<<O1, O2, O3, Rest/binary>>, Ctx) when
    O1 >= $0, O1 =< $3, O2 >= $0, O2 =< $7, O3 >= $0, O3 =< $7
->
    {code_unit(binary_to_integer(<<O1, O2, O3>>, 8), Ctx), Rest, 3};
escape(<<$u, Hex:4/binary, Rest/binary>> = Bin, Ctx) ->
    unicode_escape(Hex, Rest, Bin, Ctx);
escape(<<$U, Hex:8/binary, Rest/binary>> = Bin, Ctx) ->
    unicode_escape(Hex, Rest, Bin, Ctx);
escape(Bin, Ctx) ->
    bad_escape(Bin, 1, Ctx).

unicode_escape(Hex, Rest, Bin, #{kind := Kind, start := Start} = Ctx) ->
    case lists:all(fun is_hex/1, binary_to_list(Hex)) of
        false ->
            bad_escape(Bin, 1 + byte_size(Hex), Ctx);
        true when Kind =:= bytes ->
            throw({?MODULE, {Start, <<"unable to unescape string">>}});
        true ->
            case binary_to_integer(Hex, 16) of
                Code when Code > 16#10FFFF; Code >= 16#D800 andalso Code =< 16#DFFF ->
                    throw({?MODULE, {Start, <<"invalid unicode code point">>}});
                Code ->
                    {<<Code/utf8>>, Rest, 1 + byte_size(Hex)}
            end
    end.

simple_escape($a) -> 7;
simple_escape($b) -> 8;
simple_escape($f) -> 12;
simple_escape($n) -> 10;
simple_escape($r) -> 13;
simple_escape($t) -> 9;
simple_escape($v) -> 11;
simple_escape(C) -> C.

%% A byte in a bytes literal, and the code point in a string.
code_unit(Value, #{kind := bytes}) -> Value;
code_unit(Value, #{kind := string}) -> <<Value/utf8>>.

-spec bad_escape(binary(), pos_integer(), map()) -> no_return().
bad_escape(Bin, Len, #{start := Start}) ->
    recognition_error(Start, "\\" ++ prefix_chars(Bin, Len)).

-spec unterminated(map()) -> no_return().
unterminated(#{start := Start, quote := Quote}) ->
    recognition_error(Start, binary_to_list(Quote)).

%%% Characters

%% The character at the start of `Bin', which must be valid UTF-8, as its
%% encoding.
next_char(<<C, Rest/binary>>, _Off) when C < 16#80 ->
    {C, Rest};
next_char(<<C/utf8, Rest/binary>>, _Off) ->
    {<<C/utf8>>, Rest};
next_char(_Bin, Off) ->
    throw({?MODULE, {Off, <<"Syntax error: invalid UTF-8">>}}).

characters(Bin) ->
    case unicode:characters_to_list(Bin) of
        List when is_list(List) -> List;
        {_, Valid, _} -> Valid ++ [16#FFFD]
    end.

prefix_chars(Bin, N) ->
    lists:sublist(characters(Bin), N).

-spec recognition_error(offset(), unicode:chardata()) -> no_return().
recognition_error(Off, Text) ->
    Message = unicode:characters_to_binary([
        "Syntax error: token recognition error at: '", Text, "'"
    ]),
    throw({?MODULE, {Off, Message}}).
