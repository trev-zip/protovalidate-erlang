%% @doc The network address checks of protovalidate's CEL functions
%% (`isHostname', `isEmail', `isIp', `isIpPrefix', `isHostAndPort'), as
%% protovalidate-go implements them.
%%
%% Ported from protovalidate-go (internal/rules), Copyright Buf
%% Technologies, Inc., licensed under the Apache License, Version 2.0:
%% https://www.apache.org/licenses/LICENSE-2.0
-module(protovalidate_net).

-export([is_hostname/1, is_email/1, is_ip/2, is_ip_prefix/3, is_host_and_port/2]).

%% @doc Whether `S' is a hostname: dot-separated labels of letters, digits
%% and hyphens, with an optional trailing dot, whose last label is not all
%% digits.
-spec is_hostname(binary()) -> boolean().
is_hostname(S) ->
    Name =
        case binary:last(<<0, S/binary>>) of
            $. -> binary:part(S, 0, byte_size(S) - 1);
            _ -> S
        end,
    byte_size(Name) =< 253 andalso labels(binary:split(Name, <<".">>, [global]), true).

labels([], AllDigits) ->
    not AllDigits;
labels([Label | Rest], _AllDigits) ->
    Len = byte_size(Label),
    case
        Len > 0 andalso Len =< 63 andalso
            binary:first(Label) =/= $- andalso binary:last(Label) =/= $- andalso
            label_chars(Label, digits)
    of
        false -> false;
        invalid -> false;
        Kind -> labels(Rest, Kind =:= digits)
    end.

%% Whether a label is letters, digits and hyphens (`invalid' if not), and
%% all digits (`digits') or not (`mixed').
label_chars(<<C, Rest/binary>>, Kind) when C >= $0, C =< $9 ->
    label_chars(Rest, Kind);
label_chars(<<C, Rest/binary>>, _Kind) when C >= $a, C =< $z; C >= $A, C =< $Z; C =:= $- ->
    label_chars(Rest, mixed);
label_chars(<<_, _/binary>>, _Kind) ->
    invalid;
label_chars(<<>>, Kind) ->
    Kind.

all_digits(<<C, Rest/binary>>) when C >= $0, C =< $9 -> all_digits(Rest);
all_digits(<<_, _/binary>>) -> false;
all_digits(<<>>) -> true.

%% The digits that start a binary, and what follows them.
take_digits(S) -> split_binary(S, digits_length(S, 0)).

digits_length(<<C, Rest/binary>>, N) when C >= $0, C =< $9 -> digits_length(Rest, N + 1);
digits_length(_, N) -> N.

is_digit(C) -> C >= $0 andalso C =< $9.

%% @doc Whether `S' is an email address, by the HTML living standard's
%% definition.
-spec is_email(binary()) -> boolean().
is_email(S) ->
    re:run(S, email_pattern(), [{capture, none}]) =:= match.

%% The email pattern, compiled once and kept.
email_pattern() ->
    case persistent_term:get({?MODULE, email}, undefined) of
        undefined ->
            {ok, Compiled} = re:compile(
                "^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?"
                "(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
                [dollar_endonly]
            ),
            persistent_term:put({?MODULE, email}, Compiled),
            Compiled;
        Compiled ->
            Compiled
    end.

%% @doc Whether `S' is an IP address of version `Version' (4 or 6, or 0
%% for either).
-spec is_ip(binary(), integer()) -> boolean().
is_ip(S, 4) -> ipv4_address(S);
is_ip(S, 6) -> ipv6_address(S);
is_ip(S, 0) -> ipv4_address(S) orelse ipv6_address(S);
is_ip(_S, _Version) -> false.

%% @doc Whether `S' is an IP prefix of version `Version' (4, 6, or 0 for
%% either), such as `192.168.0.0/16'; if `Strict', it must have no bits
%% set past the prefix.
-spec is_ip_prefix(binary(), integer(), boolean()) -> boolean().
is_ip_prefix(S, 4, Strict) ->
    case ipv4_prefix(S) of
        {ok, Bits, Len} -> not Strict orelse prefix_only(Bits, Len, 32);
        error -> false
    end;
is_ip_prefix(S, 6, Strict) ->
    case ipv6_prefix(S) of
        {ok, Bits, Len} -> not Strict orelse prefix_only(Bits, Len, 128);
        error -> false
    end;
is_ip_prefix(S, 0, Strict) ->
    is_ip_prefix(S, 6, Strict) orelse is_ip_prefix(S, 4, Strict);
is_ip_prefix(_S, _Version, _Strict) ->
    false.

prefix_only(Bits, Len, Width) ->
    Bits band ((1 bsl (Width - Len)) - 1) =:= 0.

%% @doc Whether `S' is a host (a hostname, an IPv4 address, or an IPv6
%% address in brackets) and an optional port, which `PortRequired' requires.
-spec is_host_and_port(binary(), boolean()) -> boolean().
is_host_and_port(<<>>, _PortRequired) ->
    false;
is_host_and_port(<<$[, _/binary>> = S, PortRequired) ->
    Size = byte_size(S),
    case {last_index(S, $]), last_index(S, $:)} of
        {End, _} when End + 1 =:= Size ->
            not PortRequired andalso is_ip(binary:part(S, 1, End - 1), 6);
        {End, Colon} when End >= 0, End + 1 =:= Colon ->
            is_ip(binary:part(S, 1, End - 1), 6) andalso
                is_port_number(binary:part(S, Colon + 1, Size - Colon - 1));
        _ ->
            false
    end;
is_host_and_port(S, PortRequired) ->
    case last_index(S, $:) of
        -1 ->
            not PortRequired andalso (is_hostname(S) orelse is_ip(S, 4));
        Colon ->
            Host = binary:part(S, 0, Colon),
            Port = binary:part(S, Colon + 1, byte_size(S) - Colon - 1),
            (is_hostname(Host) orelse is_ip(Host, 4)) andalso is_port_number(Port)
    end.

last_index(S, C) ->
    case binary:matches(S, <<C>>) of
        [] -> -1;
        Matches -> element(1, lists:last(Matches))
    end.

is_port_number(<<>>) ->
    false;
is_port_number(<<$0, _, _/binary>>) ->
    false;
is_port_number(S) ->
    all_digits(S) andalso byte_size(S) =< 5 andalso
        binary_to_integer(S) =< 65535.

%%% IPv4

ipv4_address(S) ->
    case ipv4_part(S) of
        {ok, _Bits, <<>>} -> true;
        _ -> false
    end.

ipv4_prefix(S) ->
    case ipv4_part(S) of
        {ok, Bits, <<$/, Len/binary>>} ->
            case prefix_length(Len, 2, 32) of
                {ok, N} -> {ok, Bits, N};
                error -> error
            end;
        _ ->
            error
    end.

%% Four decimal octets, without leading zeros, and what follows them.
ipv4_part(S) ->
    case octets(S, 4, []) of
        {ok, [A, B, C, D], Rest} -> {ok, (A bsl 24) bor (B bsl 16) bor (C bsl 8) bor D, Rest};
        error -> error
    end.

octets(S, N, Acc) ->
    {Digits, Rest} = take_digits(S),
    case decimal(Digits, 3, 255) of
        {ok, Octet} when N =:= 1 ->
            {ok, lists:reverse([Octet | Acc]), Rest};
        {ok, Octet} ->
            case Rest of
                <<$., Rest1/binary>> -> octets(Rest1, N - 1, [Octet | Acc]);
                _ -> error
            end;
        error ->
            error
    end.

%% A decimal number of up to `MaxDigits' digits, without leading zeros, up
%% to `Max'.
decimal(<<>>, _MaxDigits, _Max) ->
    error;
decimal(Digits, MaxDigits, _Max) when byte_size(Digits) > MaxDigits ->
    error;
decimal(<<$0, _, _/binary>>, _MaxDigits, _Max) ->
    error;
decimal(Digits, _MaxDigits, Max) ->
    case binary_to_integer(Digits) of
        N when N =< Max -> {ok, N};
        _ -> error
    end.

prefix_length(S, MaxDigits, Max) ->
    case all_digits(S) of
        true -> decimal(S, MaxDigits, Max);
        false -> error
    end.

take_while(Pred, S) ->
    take_while(Pred, S, 0).

take_while(Pred, S, N) ->
    case S of
        <<_:N/binary, C, _/binary>> ->
            case Pred(C) of
                true -> take_while(Pred, S, N + 1);
                false -> split_binary(S, N)
            end;
        _ ->
            split_binary(S, N)
    end.

%%% IPv6

ipv6_address(S) ->
    case ipv6_part(S) of
        {ok, _Bits, _Zone, <<>>} -> true;
        _ -> false
    end.

ipv6_prefix(S) ->
    case ipv6_part(S) of
        {ok, Bits, false, <<$/, Len/binary>>} ->
            case prefix_length(Len, 3, 128) of
                {ok, N} -> {ok, Bits, N};
                error -> error
            end;
        _ ->
            error
    end.

%% An IPv6 address: 16-bit pieces separated by colons, with at most one
%% `::', optionally ending in dotted IPv4 notation, and an optional zone
%% (`%' and anything) after it. Returns its bits, whether it had a zone, and
%% what follows. A port of protovalidate-go's parser, to accept exactly
%% what it does.
ipv6_part(S) ->
    ipv6_loop(#{
        s => S, i => 0, pieces => [], dc_at => undefined, dotted => undefined, zone => false
    }).

ipv6_loop(#{s := S, i := I} = St) when I < byte_size(S) ->
    DoubleColon = maps:get(dc_at, St) =/= undefined,
    case (DoubleColon orelse length(maps:get(pieces, St)) =:= 6) andalso dotted(S, I) of
        {ok, Raw, Next} ->
            case ipv4_part(Raw) of
                {ok, Bits32, <<>>} -> ipv6_done(St#{i => Next, dotted => Bits32}, true);
                _ -> error
            end;
        _ ->
            case h16(S, I) of
                error ->
                    error;
                {ok, Piece, Next} ->
                    ipv6_loop(St#{i => Next, pieces => maps:get(pieces, St) ++ [Piece]});
                none ->
                    ipv6_colon_or_end(St)
            end
    end;
ipv6_loop(St) ->
    ipv6_done(St, false).

ipv6_colon_or_end(#{s := S, i := I} = St) ->
    case S of
        <<_:I/binary, "::", _/binary>> ->
            case maps:get(dc_at, St) of
                undefined ->
                    case S of
                        <<_:I/binary, ":::", _/binary>> -> error;
                        _ -> ipv6_loop(St#{i => I + 2, dc_at => length(maps:get(pieces, St))})
                    end;
                _ ->
                    error
            end;
        <<_:I/binary, ":", _/binary>> ->
            %% A lone colon may not start or end the address.
            case I + 1 =:= 1 orelse I + 1 =:= byte_size(S) of
                true -> error;
                false -> ipv6_loop(St#{i => I + 1})
            end;
        <<_:I/binary, "%", Zone/binary>> when Zone =/= <<>> ->
            ipv6_done(St#{i => byte_size(S), zone => true}, false);
        <<_:I/binary, "%", _/binary>> ->
            error;
        _ ->
            ipv6_done(St, false)
    end.

%% With dotted notation, the address is complete whatever its pieces.
ipv6_done(#{s := S, i := I, zone := Zone} = St, DottedDone) ->
    Pieces = maps:get(pieces, St),
    Count = length(Pieces),
    Valid =
        DottedDone orelse
            case maps:get(dc_at, St) of
                undefined -> Count =:= 8;
                _ -> Count < 8
            end,
    case Valid of
        true -> {ok, ipv6_bits(St), Zone, binary:part(S, I, byte_size(S) - I)};
        false -> error
    end.

ipv6_bits(#{pieces := Pieces, dc_at := DcAt, dotted := Dotted}) ->
    All =
        case Dotted of
            undefined -> Pieces;
            Bits32 -> Pieces ++ [Bits32 bsr 16, Bits32 band 16#FFFF]
        end,
    Full =
        case DcAt of
            undefined ->
                All;
            _ ->
                {Before, After} = lists:split(min(DcAt, length(All)), All),
                Before ++ lists:duplicate(max(0, 8 - length(All)), 0) ++ After
        end,
    case length(Full) of
        8 -> lists:foldl(fun(P, Acc) -> (Acc bsl 16) bor P end, 0, Full);
        _ -> 0
    end.

%% A run of at least seven digits and dots, which may be dotted IPv4
%% notation.
dotted(S, I) ->
    {Run, _} = take_while(
        fun(C) -> is_digit(C) orelse C =:= $. end, binary:part(S, I, byte_size(S) - I)
    ),
    case byte_size(Run) >= 7 of
        true -> {ok, Run, I + byte_size(Run)};
        false -> error
    end.

%% A piece of one to four hex digits; five are an error.
h16(S, I) ->
    {Hex, _} = take_while(fun is_hex/1, binary:part(S, I, byte_size(S) - I)),
    case byte_size(Hex) of
        0 -> none;
        N when N > 4 -> error;
        N -> {ok, binary_to_integer(Hex, 16), I + N}
    end.

is_hex(C) -> is_digit(C) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F).
