%% @doc The network extension, as cel-go's `ext.Network' has it: the types
%% `net.IP' and `net.CIDR', made with `ip' and `cidr' from strings (and
%% checked with `isIP', `isCIDR' and `ip.isCanonical'), and their methods
%% (`family', `isUnspecified', `isLoopback', `isGlobalUnicast',
%% `isLinkLocalMulticast', `isLinkLocalUnicast'; `containsIP',
%% `containsCIDR', `ip', `masked', `prefixLength'). `string' converts
%% either back.
%%
%% An IP is `{ip, Address}' and a CIDR `{cidr, Address, PrefixLength}',
%% where an address is a tuple of 4 bytes or 8 16-bit groups, as
%% {@link inet} has them. Addresses are parsed as Go's `net/netip' parses
%% them, without zones or IPv4-mapped IPv6 addresses, and formatted as it
%% formats them.
-module(cel_expr_ext_network).

-export([functions/0, format/1]).

-export_type([address/0]).

-type address() :: inet:ip4_address() | inet:ip6_address().

%% @doc The extension's functions.
-spec functions() -> #{{binary(), cel_expr_stdlib:style()} => cel_expr_eval:function_impl()}.
functions() ->
    #{
        {<<"ip">>, global} => fun([S]) when is_binary(S) -> {ip, ip(S)} end,
        {<<"cidr">>, global} => fun([S]) when is_binary(S) -> cidr(S) end,
        {<<"isIP">>, global} => fun([S]) when is_binary(S) -> succeeds(fun() -> ip(S) end) end,
        {<<"isCIDR">>, global} => fun([S]) when is_binary(S) -> succeeds(fun() -> cidr(S) end) end,
        {<<"ip.isCanonical">>, global} => fun([S]) when is_binary(S) ->
            format_address(ip(S)) =:= S
        end,
        {<<"family">>, receiver} => fun
            ([{ip, A}]) when tuple_size(A) =:= 4 -> 4;
            ([{ip, _}]) -> 6
        end,
        {<<"isUnspecified">>, receiver} => fun([{ip, A}]) -> is_unspecified(A) end,
        {<<"isLoopback">>, receiver} => fun([{ip, A}]) -> is_loopback(A) end,
        {<<"isGlobalUnicast">>, receiver} => fun([{ip, A}]) -> is_global_unicast(A) end,
        {<<"isLinkLocalMulticast">>, receiver} => fun([{ip, A}]) -> is_link_local_multicast(A) end,
        {<<"isLinkLocalUnicast">>, receiver} => fun([{ip, A}]) -> is_link_local_unicast(A) end,
        {<<"containsIP">>, receiver} => fun
            ([{cidr, A, Bits}, {ip, B}]) -> contains(A, Bits, B);
            ([{cidr, A, Bits}, S]) when is_binary(S) -> contains(A, Bits, ip(S))
        end,
        {<<"containsCIDR">>, receiver} => fun
            ([{cidr, A, Bits}, {cidr, B, BBits}]) ->
                Bits =< BBits andalso contains(A, Bits, B);
            ([{cidr, A, Bits}, S]) when is_binary(S) ->
                {cidr, B, BBits} = cidr(S),
                Bits =< BBits andalso contains(A, Bits, B)
        end,
        {<<"ip">>, receiver} => fun([{cidr, A, _}]) -> {ip, A} end,
        {<<"masked">>, receiver} => fun([{cidr, A, Bits}]) -> {cidr, mask(A, Bits), Bits} end,
        {<<"prefixLength">>, receiver} => fun([{cidr, _, Bits}]) -> Bits end,
        {<<"isMask">>, receiver} => fun([{cidr, A, Bits}]) -> mask(A, Bits) =:= A end
    }.

%% @doc An IP or CIDR as a string.
-spec format({ip, address()} | {cidr, address(), non_neg_integer()}) -> binary().
format({ip, A}) -> format_address(A);
format({cidr, A, Bits}) -> <<(format_address(A))/binary, "/", (integer_to_binary(Bits))/binary>>.

succeeds(Fun) ->
    try
        _ = Fun(),
        true
    catch
        throw:{cel_expr_error, _} -> false
    end.

%%% Parsing

ip(S) ->
    case binary:match(S, <<"%">>) of
        nomatch -> ok;
        _ -> fail([<<"IP address '">>, S, <<"' with zone value is not allowed">>])
    end,
    case parse_address(S) of
        {ok, A} ->
            is_mapped(A) andalso
                fail([<<"IPv4-mapped IPv6 address '">>, S, <<"' is not allowed">>]),
            A;
        error ->
            fail([<<"IP Address '">>, S, <<"' parse error during conversion from string">>])
    end.

cidr(S) ->
    Error = [<<"CIDR '">>, S, <<"' parse error during conversion from string">>],
    case string:split(S, <<"/">>, trailing) of
        [Address, Bits] when Address =/= <<>> ->
            case binary:match(Address, <<"%">>) of
                nomatch -> ok;
                _ -> fail([<<"CIDR '">>, S, <<"' with zone value is not allowed">>])
            end,
            case {parse_address(Address), prefix_length(Bits)} of
                {{ok, A}, {ok, N}} ->
                    N =< width(A) orelse fail(Error),
                    is_mapped(A) andalso
                        fail([<<"IPv4-mapped IPv6 address '">>, S, <<"' is not allowed">>]),
                    {cidr, A, N};
                _ ->
                    fail(Error)
            end;
        _ ->
            fail(Error)
    end.

parse_address(S) ->
    case inet:parse_strict_address(binary_to_list(S)) of
        {ok, A} -> {ok, A};
        {error, _} -> error
    end.

%% A prefix length: decimal digits, without leading zeros.
prefix_length(<<"0">>) ->
    {ok, 0};
prefix_length(<<First, _/binary>> = Bits) when First >= $1, First =< $9, byte_size(Bits) =< 3 ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Bits)) of
        true -> {ok, binary_to_integer(Bits)};
        false -> error
    end;
prefix_length(_) ->
    error.

is_mapped({0, 0, 0, 0, 0, 16#FFFF, _, _}) -> true;
is_mapped(_) -> false.

%%% Properties

width(A) when tuple_size(A) =:= 4 -> 32;
width(_) -> 128.

to_integer(A) when tuple_size(A) =:= 4 ->
    <<N:32>> = <<<<B:8>> || B <- tuple_to_list(A)>>,
    N;
to_integer(A) ->
    <<N:128>> = <<<<G:16>> || G <- tuple_to_list(A)>>,
    N.

from_integer(N, 32) ->
    list_to_tuple([B || <<B:8>> <= <<N:32>>]);
from_integer(N, 128) ->
    list_to_tuple([G || <<G:16>> <= <<N:128>>]).

mask(A, Bits) ->
    Size = width(A),
    Mask = ((1 bsl Bits) - 1) bsl (Size - Bits),
    from_integer(to_integer(A) band Mask, Size).

%% Whether `B' is in the network of `A' with a prefix of `Bits'.
contains(A, Bits, B) ->
    width(A) =:= width(B) andalso mask(A, Bits) =:= mask(B, Bits).

in(A, Network, Bits) ->
    contains(Network, Bits, A).

is_unspecified(A) -> to_integer(A) =:= 0.

is_loopback(A) when tuple_size(A) =:= 4 -> in(A, {127, 0, 0, 0}, 8);
is_loopback(A) -> A =:= {0, 0, 0, 0, 0, 0, 0, 1}.

is_multicast(A) when tuple_size(A) =:= 4 -> in(A, {224, 0, 0, 0}, 4);
is_multicast(A) -> in(A, {16#FF00, 0, 0, 0, 0, 0, 0, 0}, 8).

is_link_local_multicast(A) when tuple_size(A) =:= 4 -> in(A, {224, 0, 0, 0}, 24);
is_link_local_multicast(A) -> in(A, {16#FF02, 0, 0, 0, 0, 0, 0, 0}, 16).

is_link_local_unicast(A) when tuple_size(A) =:= 4 -> in(A, {169, 254, 0, 0}, 16);
is_link_local_unicast(A) -> in(A, {16#FE80, 0, 0, 0, 0, 0, 0, 0}, 10).

is_global_unicast(A) ->
    not (is_unspecified(A) orelse A =:= {255, 255, 255, 255} orelse is_loopback(A) orelse
        is_multicast(A) orelse is_link_local_unicast(A)).

%%% Formatting

%% IPv4 in dotted decimal, IPv6 in RFC 5952's form: lowercase hex
%% without leading zeros, and the first longest run of two or more zero
%% groups as `::'.
format_address({A, B, C, D}) ->
    iolist_to_binary(lists:join($., [integer_to_binary(X) || X <- [A, B, C, D]]));
format_address(A) ->
    Groups = tuple_to_list(A),
    Hex = fun(Gs) -> lists:join($:, [string:lowercase(integer_to_binary(G, 16)) || G <- Gs]) end,
    case longest_zeros(Groups) of
        {Start, Length} when Length >= 2 ->
            {Before, Rest} = lists:split(Start, Groups),
            After = lists:nthtail(Length, Rest),
            iolist_to_binary([Hex(Before), "::", Hex(After)]);
        _ ->
            iolist_to_binary(Hex(Groups))
    end.

%% The start and length of the first longest run of zero groups.
longest_zeros(Groups) ->
    {Best, _} = lists:foldl(
        fun
            ({I, 0}, {Best, none}) -> {better({I, 1}, Best), {I, 1}};
            ({_, 0}, {Best, {S, L}}) -> {better({S, L + 1}, Best), {S, L + 1}};
            (_, {Best, _}) -> {Best, none}
        end,
        {{0, 0}, none},
        lists:enumerate(0, Groups)
    ),
    Best.

better({_, L} = Run, {_, BestL}) when L > BestL -> Run;
better(_, Best) -> Best.

-spec fail(iodata()) -> no_return().
fail(Message) ->
    cel_expr:error(Message).
