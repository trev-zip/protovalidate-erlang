%% @doc URIs and URI references (RFC 3986, with RFC 6874's zone IDs), for
%% protovalidate's `isUri' and `isUriRef'.
%%
%% A port of protovalidate-go's parser, rule for rule, to accept exactly
%% what it does: each rule takes the parser's state, the string and the
%% position in it, and gives whether it matched and the state after,
%% including where a rule that failed left the position.
%%
%% Ported from protovalidate-go (internal/rules), Copyright Buf
%% Technologies, Inc., licensed under the Apache License, Version 2.0:
%% https://www.apache.org/licenses/LICENSE-2.0
-module(protovalidate_uri).

-export([is_uri/1, is_uri_ref/1]).

-record(u, {s :: binary(), i = 0 :: non_neg_integer(), pct = false :: boolean()}).

%% @doc Whether `S' is a URI.
-spec is_uri(binary()) -> boolean().
is_uri(S) ->
    element(1, uri(#u{s = S})).

%% @doc Whether `S' is a URI reference: a URI or a relative reference.
-spec is_uri_ref(binary()) -> boolean().
is_uri_ref(S) ->
    case uri(#u{s = S}) of
        {true, _} -> true;
        {false, U} -> element(1, relative_ref(U))
    end.

%%% Rules

%% URI = scheme ":" hier-part [ "?" query ] [ "#" fragment ]
uri(#u{i = Start} = U0) ->
    case seq([fun scheme/1, take($:), fun hier_part/1], U0) of
        {false, U} ->
            {false, U#u{i = Start}};
        {true, U1} ->
            case optional_part($?, fun query/1, U1) of
                {false, U} ->
                    {false, U};
                {true, U2} ->
                    case optional_part($#, fun fragment/1, U2) of
                        {false, U} -> {false, U};
                        {true, U3} -> at_end(U3, Start)
                    end
            end
    end.

%% A part introduced by a character: absent, or present and matching.
optional_part(C, Rule, U0) ->
    case take(C, U0) of
        {true, U1} -> Rule(U1);
        {false, U} -> {true, U}
    end.

at_end(#u{s = S, i = I} = U, _Start) when I =:= byte_size(S) -> {true, U};
at_end(U, Start) -> {false, U#u{i = Start}}.

%% hier-part = "//" authority path-abempty / path-absolute / path-rootless
%%           / path-empty
hier_part(#u{i = Start} = U0) ->
    case seq([fun double_slash/1, fun authority/1, fun path_abempty/1], U0) of
        {true, U} ->
            {true, U};
        {false, U} ->
            alt([fun path_absolute/1, fun path_rootless/1, fun path_empty/1], U#u{i = Start})
    end.

%% relative-ref = relative-part [ "?" query ] [ "#" fragment ]
relative_ref(#u{i = Start} = U0) ->
    case relative_part(U0) of
        {false, U} ->
            {false, U};
        {true, U1} ->
            case optional_part($?, fun query/1, U1) of
                {false, U} ->
                    {false, U#u{i = Start}};
                {true, U2} ->
                    case optional_part($#, fun fragment/1, U2) of
                        {false, U} -> {false, U#u{i = Start}};
                        {true, U3} -> at_end(U3, Start)
                    end
            end
    end.

%% relative-part = "//" authority path-abempty / path-absolute
%%               / path-noscheme / path-empty
relative_part(#u{i = Start} = U0) ->
    case seq([fun double_slash/1, fun authority/1, fun path_abempty/1], U0) of
        {true, U} ->
            {true, U};
        {false, U} ->
            alt([fun path_absolute/1, fun path_noscheme/1, fun path_empty/1], U#u{i = Start})
    end.

%% scheme = ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ), before a ":".
scheme(#u{i = Start} = U0) ->
    case alpha(U0) of
        {true, U1} ->
            U2 = span(scheme, U1),
            case peek($:, U2) of
                true -> {true, U2};
                false -> {false, U2#u{i = Start}}
            end;
        {false, U} ->
            {false, U#u{i = Start}}
    end.

%% authority = [ userinfo "@" ] host [ ":" port ]
authority(#u{i = Start} = U0) ->
    Reset = fun(U) -> {false, U#u{i = Start}} end,
    case userinfo(U0) of
        {true, U1} ->
            case take($@, U1) of
                {true, U2} -> authority_host(U2, Reset);
                {false, U2} -> Reset(U2)
            end;
        {false, U1} ->
            authority_host(U1, Reset)
    end.

authority_host(U0, Reset) ->
    case host(U0) of
        {false, U} ->
            Reset(U);
        {true, U1} ->
            case take($:, U1) of
                {true, U2} ->
                    case port(U2) of
                        {true, U3} -> authority_end(U3, Reset);
                        {false, U3} -> Reset(U3)
                    end;
                {false, U2} ->
                    authority_end(U2, Reset)
            end
    end.

authority_end(U, Reset) ->
    case is_authority_end(U) of
        true -> {true, U};
        false -> Reset(U)
    end.

is_authority_end(#u{s = S, i = I}) ->
    case S of
        <<_:I/binary, C, _/binary>> -> C =:= $? orelse C =:= $# orelse C =:= $/;
        _ -> true
    end.

%% userinfo = *( unreserved / pct-encoded / sub-delims / ":" ), before "@".
userinfo(#u{i = Start} = U0) ->
    U1 = span(userinfo, U0),
    case peek($@, U1) of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% host = IP-literal / IPv4address / reg-name, percent-encoding only UTF-8.
host(#u{i = Start} = U0) ->
    U1 = U0#u{pct = false},
    Result =
        case peek($[, U1) of
            true ->
                case ip_literal(U1) of
                    {true, _} = Found -> Found;
                    {false, Failed} -> reg_name(Failed)
                end;
            false ->
                reg_name(U1)
        end,
    case Result of
        {true, #u{pct = true, s = S, i = I} = Matched} ->
            {valid_pct(binary:part(S, Start, I - Start)), Matched};
        _ ->
            Result
    end.

%% Whether percent-encoded text decodes to UTF-8.
valid_pct(Text) ->
    Decoded = pct_decode(Text, <<>>),
    unicode:characters_to_binary(Decoded) =:= Decoded.

pct_decode(<<$%, H1, H2, Rest/binary>>, Acc) ->
    pct_decode(Rest, <<Acc/binary, (binary_to_integer(<<H1, H2>>, 16))>>);
pct_decode(<<C, Rest/binary>>, Acc) ->
    pct_decode(Rest, <<Acc/binary, C>>);
pct_decode(<<>>, Acc) ->
    Acc.

%% port = *DIGIT, up to the end of the authority.
port(#u{i = Start} = U0) ->
    U1 = span(digit, U0),
    case is_authority_end(U1) of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% IP-literal = "[" ( IPv6address / IPv6addrz / IPvFuture ) "]"
ip_literal(#u{i = Start} = U0) ->
    case take($[, U0) of
        {true, #u{i = Inner} = U1} ->
            Try = fun(Rule, U) ->
                case Rule(U) of
                    {true, U2} -> take($], U2);
                    {false, U2} -> {false, U2}
                end
            end,
            case Try(fun ipv6_address/1, U1) of
                {true, _} = Found ->
                    Found;
                {false, U2} ->
                    case Try(fun ipv6addrz/1, U2#u{i = Inner}) of
                        {true, _} = Found ->
                            Found;
                        {false, U3} ->
                            case Try(fun ipv_future/1, U3#u{i = Inner}) of
                                {true, _} = Found -> Found;
                                {false, U4} -> {false, U4#u{i = Start}}
                            end
                    end
            end;
        {false, U} ->
            {false, U#u{i = Start}}
    end.

ipv6_address(#u{s = S, i = Start} = U0) ->
    #u{i = I} = U1 = span(ipv6, U0),
    case protovalidate_net:is_ip(binary:part(S, Start, I - Start), 6) of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% IPv6addrz = IPv6address "%25" ZoneID
ipv6addrz(#u{i = Start} = U0) ->
    case seq([fun ipv6_address/1, take($%), take($2), take($5), fun zone_id/1], U0) of
        {true, U} -> {true, U};
        {false, U} -> {false, U#u{i = Start}}
    end.

%% ZoneID = 1*( unreserved / pct-encoded )
zone_id(#u{i = Start} = U0) ->
    #u{i = I} = U1 = span(zone_id, U0),
    case I > Start of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% IPvFuture = "v" 1*HEXDIG "." 1*( unreserved / sub-delims / ":" )
ipv_future(#u{i = Start} = U0) ->
    case seq([take($v), fun hexdig/1], U0) of
        {true, U1} ->
            U2 = span(hexdig, U1),
            case take($., U2) of
                {true, #u{i = Before} = U3} ->
                    #u{i = After} = U4 = span(ipv_future, U3),
                    case After > Before of
                        true -> {true, U4};
                        false -> {false, U4#u{i = Start}}
                    end;
                {false, U3} ->
                    {false, U3#u{i = Start}}
            end;
        {false, U} ->
            {false, U#u{i = Start}}
    end.

%% reg-name = *( unreserved / pct-encoded / sub-delims ), up to a port or
%% the end of the authority.
reg_name(#u{s = S, i = Start} = U0) ->
    #u{i = I} = U1 = span(reg_name, U0),
    case is_authority_end(U1) orelse binary:at(S, I) =:= $: of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

is_path_end(#u{s = S, i = I}) ->
    case S of
        <<_:I/binary, C, _/binary>> -> C =:= $? orelse C =:= $#;
        _ -> true
    end.

%% path-abempty = *( "/" segment )
path_abempty(#u{i = Start} = U0) ->
    U1 = slash_segments(U0),
    case is_path_end(U1) of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% *( "/" segment ): as in protovalidate-go, a "/" taken before a segment
%% that fails stays taken.
slash_segments(U0) ->
    case take($/, U0) of
        {true, U1} ->
            {true, U2} = segment(U1),
            slash_segments(U2);
        {false, U} ->
            U
    end.

%% path-absolute = "/" [ segment-nz *( "/" segment ) ]
path_absolute(#u{i = Start} = U0) ->
    case take($/, U0) of
        {true, U1} ->
            U2 =
                case segment_nz(U1) of
                    {true, U} -> slash_segments(U);
                    {false, U} -> U
                end,
            case is_path_end(U2) of
                true -> {true, U2};
                false -> {false, U2#u{i = Start}}
            end;
        {false, U} ->
            {false, U#u{i = Start}}
    end.

%% path-noscheme = segment-nz-nc *( "/" segment )
path_noscheme(U) ->
    segments_after(fun segment_nz_nc/1, U).

%% path-rootless = segment-nz *( "/" segment )
path_rootless(U) ->
    segments_after(fun segment_nz/1, U).

segments_after(First, #u{i = Start} = U0) ->
    case First(U0) of
        {true, U1} ->
            U2 = slash_segments(U1),
            case is_path_end(U2) of
                true -> {true, U2};
                false -> {false, U2#u{i = Start}}
            end;
        {false, U} ->
            {false, U#u{i = Start}}
    end.

path_empty(U) ->
    {is_path_end(U), U}.

%% segment = *pchar
segment(U) ->
    {true, span(pchar, U)}.

%% segment-nz = 1*pchar
segment_nz(#u{i = Start} = U0) ->
    case pchar(U0) of
        {true, U1} -> segment(U1);
        {false, U} -> {false, U#u{i = Start}}
    end.

%% segment-nz-nc = 1*( unreserved / pct-encoded / sub-delims / "@" )
segment_nz_nc(#u{i = Start} = U0) ->
    #u{i = I} = U1 = span(segment_nz_nc, U0),
    case I > Start of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% pchar = unreserved / pct-encoded / sub-delims / ":" / "@"
pchar(U) ->
    one(pchar, U).

%% query = *( pchar / "/" / "?" ), up to "#" or the end.
query(#u{s = S, i = Start} = U0) ->
    #u{i = I} = U1 = span(query, U0),
    case I =:= byte_size(S) orelse binary:at(S, I) =:= $# of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% fragment = *( pchar / "/" / "?" ), up to the end.
fragment(#u{s = S, i = Start} = U0) ->
    #u{i = I} = U1 = span(query, U0),
    case I =:= byte_size(S) of
        true -> {true, U1};
        false -> {false, U1#u{i = Start}}
    end.

%% pct-encoded = "%" HEXDIG HEXDIG
pct_encoded(#u{i = Start} = U0) ->
    case seq([take($%), fun hexdig/1, fun hexdig/1], U0) of
        {true, U} -> {true, U#u{pct = true}};
        {false, U} -> {false, U#u{i = Start}}
    end.

alpha(U) -> one(alpha, U).

hexdig(U) -> one(hexdig, U).

%%% Character classes

-define(ALPHA(C), (C >= $a andalso C =< $z orelse C >= $A andalso C =< $Z)).
-define(DIGIT(C), (C >= $0 andalso C =< $9)).
-define(HEXDIG(C), (?DIGIT(C) orelse C >= $a andalso C =< $f orelse C >= $A andalso C =< $F)).
%% unreserved = ALPHA / DIGIT / "-" / "." / "_" / "~"
-define(UNRESERVED(C),
    (?ALPHA(C) orelse ?DIGIT(C) orelse C =:= $- orelse C =:= $. orelse C =:= $_ orelse C =:= $~)
).
%% sub-delims = "!" / "$" / "&" / "'" / "(" / ")" / "*" / "+" / "," / ";"
%%            / "="
-define(SUB_DELIM(C),
    (C =:= $! orelse C =:= $$ orelse C =:= $& orelse C =:= $' orelse C =:= $( orelse C =:= $) orelse
        C =:= $* orelse C =:= $+ orelse C =:= $, orelse C =:= $; orelse C =:= $=)
).

%% The characters the rules repeat, which the combinators would take one
%% alternative at a time: those a class has, and percent-encoded octets
%% (pct-encoded = "%" HEXDIG HEXDIG) where it has them.
in_class(alpha, C) ->
    ?ALPHA(C);
in_class(digit, C) ->
    ?DIGIT(C);
in_class(hexdig, C) ->
    ?HEXDIG(C);
%% ALPHA / DIGIT / "+" / "-" / "."
in_class(scheme, C) ->
    ?ALPHA(C) orelse ?DIGIT(C) orelse C =:= $+ orelse C =:= $- orelse C =:= $.;
%% unreserved / pct-encoded / sub-delims / ":"
in_class(userinfo, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C) orelse C =:= $:;
%% HEXDIG / ":"
in_class(ipv6, C) ->
    ?HEXDIG(C) orelse C =:= $:;
%% unreserved / pct-encoded
in_class(zone_id, C) ->
    ?UNRESERVED(C);
%% unreserved / sub-delims / ":"
in_class(ipv_future, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C) orelse C =:= $:;
%% unreserved / pct-encoded / sub-delims
in_class(reg_name, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C);
%% unreserved / pct-encoded / sub-delims / "@"
in_class(segment_nz_nc, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C) orelse C =:= $@;
%% unreserved / pct-encoded / sub-delims / ":" / "@"
in_class(pchar, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C) orelse C =:= $: orelse C =:= $@;
%% pchar / "/" / "?"
in_class(query, C) ->
    ?UNRESERVED(C) orelse ?SUB_DELIM(C) orelse C =:= $: orelse C =:= $@ orelse C =:= $/ orelse
        C =:= $?.

has_pct(userinfo) -> true;
has_pct(zone_id) -> true;
has_pct(reg_name) -> true;
has_pct(segment_nz_nc) -> true;
has_pct(pchar) -> true;
has_pct(query) -> true;
has_pct(_) -> false.

%% One character of a class.
one(Class, #u{s = S, i = I} = U) ->
    case S of
        <<_:I/binary, C, _/binary>> ->
            case in_class(Class, C) of
                true -> {true, U#u{i = I + 1}};
                false when C =:= $% -> pct(Class, U);
                false -> {false, U}
            end;
        _ ->
            {false, U}
    end.

%% As many characters of a class as follow.
span(Class, U0) ->
    case one(Class, U0) of
        {true, U} -> span(Class, U);
        {false, U} -> U
    end.

pct(Class, U) ->
    case has_pct(Class) of
        true -> pct_encoded(U);
        false -> {false, U}
    end.

double_slash(U0) ->
    case take($/, U0) of
        {true, U1} -> take($/, U1);
        False -> False
    end.

%%% Combinators

%% A character, which the parser takes if it is next.
take(C) ->
    fun(U) -> take(C, U) end.

take(C, #u{s = S, i = I} = U) ->
    case S of
        <<_:I/binary, C, _/binary>> -> {true, U#u{i = I + 1}};
        _ -> {false, U}
    end.

peek(C, #u{s = S, i = I}) ->
    case S of
        <<_:I/binary, C, _/binary>> -> true;
        _ -> false
    end.

%% Rules in order, stopping at the first that fails, where it left off.
seq([], U) ->
    {true, U};
seq([Rule | Rules], U0) ->
    case Rule(U0) of
        {true, U} -> seq(Rules, U);
        False -> False
    end.

%% The first of the rules that matches, each from where the last left off.
alt([], U) ->
    {false, U};
alt([Rule | Rules], U0) ->
    case Rule(U0) of
        {true, _} = Found -> Found;
        {false, U} -> alt(Rules, U)
    end.
