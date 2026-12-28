%% @doc CEL's standard functions and operators, as the language definition
%% lists them, other than those the evaluator implements itself because
%% they do not evaluate all their arguments (`&&', `||', `?:' and
%% `@not_strictly_false').
%%
%% Each function is called with its arguments' values, a receiver first,
%% and fails with a "no such overload" error for argument types it has no
%% overload for. Integer arithmetic fails on overflow; double arithmetic
%% follows IEEE 754, with NaN and the infinities as atoms because Erlang
%% floats cannot hold them.
-module(cel_expr_stdlib).

-export([call/4, defines/2, regex/2, matches/2, regex_backend/1]).
-export([regex_search/2, regex_groups/1, regex_find/3]).

-export_type([style/0, context/0, regex_backend/0, regex/0, regex_search/0]).

%% The re2 package is optional: its functions are called only on the re2
%% backend, which `regex_backend/1' checks is there.
-ignore_xref([{re2, compile, 1}, {re2, match, 3}]).
-dialyzer({no_unknown, [regex_compile/3, regex_run/4]}).

%% Whether a function is called as `f(x)' or as `x.f()'.
-type style() :: global | receiver.

%% What runs `matches' and the regex extension: OTP's `re', which refuses
%% patterns it would run with another meaning than RE2's and limits
%% backtracking, or the NIF of the re2 package
%% (https://hex.pm/packages/re2), which runs RE2 itself, in time linear in
%% the subject, for an application that depends on it.
-type regex_backend() :: re | re2.

%% A compiled regular expression.
-opaque regex() :: {regex, re, re:mp()} | {regex, re2, term()}.

%% A regular expression compiled to find where it matches: how many
%% capturing groups it has, and what `regex_find/3' runs.
-opaque regex_search() :: {regex_search, non_neg_integer(), regex()}.

%% What functions need from the evaluation: the type provider, for
%% comparing messages, and the regular expression backend.
-type context() :: #{provider := cel_expr_provider:provider(), regex := regex_backend()}.

-define(INT64_MIN, -16#8000000000000000).
-define(INT64_MAX, 16#7FFFFFFFFFFFFFFF).
-define(UINT64_MAX, 16#FFFFFFFFFFFFFFFF).
%% re's limits on backtracking, which stop a pattern from taking time
%% exponential in its subject.
-define(MATCH_LIMIT, 1000000).
-define(IS_HEX(C),
    ((C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse
        (C >= $A andalso C =< $F))
).
%% What would begin a POSIX class or collating element in a class.
-define(IS_POSIX_START(C), (C =:= $: orelse C =:= $. orelse C =:= $=)).

%% @doc Whether the standard library has a function called `Name' in
%% `Style'.
-spec defines(binary(), style()) -> boolean().
defines(Name, global) ->
    lists:member(Name, [
        <<"_+_">>,
        <<"_-_">>,
        <<"_*_">>,
        <<"_/_">>,
        <<"_%_">>,
        <<"-_">>,
        <<"!_">>,
        <<"_==_">>,
        <<"_!=_">>,
        <<"_<_">>,
        <<"_<=_">>,
        <<"_>_">>,
        <<"_>=_">>,
        <<"@in">>,
        <<"_[_]">>,
        <<"_[?_]">>,
        <<"size">>,
        <<"matches">>,
        <<"int">>,
        <<"uint">>,
        <<"double">>,
        <<"string">>,
        <<"bytes">>,
        <<"bool">>,
        <<"duration">>,
        <<"timestamp">>,
        <<"dyn">>,
        <<"type">>
    ]);
defines(Name, receiver) ->
    lists:member(Name, [
        <<"size">>,
        <<"contains">>,
        <<"startsWith">>,
        <<"endsWith">>,
        <<"matches">>,
        <<"getFullYear">>,
        <<"getMonth">>,
        <<"getDate">>,
        <<"getDayOfMonth">>,
        <<"getDayOfWeek">>,
        <<"getDayOfYear">>,
        <<"getHours">>,
        <<"getMinutes">>,
        <<"getSeconds">>,
        <<"getMilliseconds">>
    ]).

%% @doc Calls the function `Name' with `Args'.
-spec call(binary(), style(), [cel_expr_value:value()], context()) -> cel_expr_value:value().
%% Arithmetic
call(<<"_+_">>, global, [A, B], _Ctx) ->
    add(A, B);
call(<<"_-_">>, global, [A, B], _Ctx) ->
    sub(A, B);
call(<<"_*_">>, global, [A, B], _Ctx) ->
    mul(A, B);
call(<<"_/_">>, global, [A, B], _Ctx) ->
    divide(A, B);
call(<<"_%_">>, global, [A, B], _Ctx) ->
    modulo(A, B);
call(<<"-_">>, global, [A], _Ctx) when is_integer(A) -> cel_expr_value:int(-A);
call(<<"-_">>, global, [A], _Ctx) ->
    case cel_expr_value:is_double(A) of
        true -> dneg(A);
        false -> no_overload(<<"-_">>, [A])
    end;
%% Logic and comparison
call(<<"!_">>, global, [A], _Ctx) when is_boolean(A) -> not A;
call(<<"_==_">>, global, [A, B], #{provider := P}) ->
    cel_expr_value:equal(A, B, P);
call(<<"_!=_">>, global, [A, B], #{provider := P}) ->
    not cel_expr_value:equal(A, B, P);
call(<<"_<_">>, global, [A, B], _Ctx) ->
    cel_expr_value:compare(A, B) =:= lt;
call(<<"_<=_">>, global, [A, B], _Ctx) ->
    lists:member(cel_expr_value:compare(A, B), [lt, eq]);
call(<<"_>_">>, global, [A, B], _Ctx) ->
    cel_expr_value:compare(A, B) =:= gt;
call(<<"_>=_">>, global, [A, B], _Ctx) ->
    lists:member(cel_expr_value:compare(A, B), [gt, eq]);
%% Collections
call(<<"@in">>, global, [A, List], #{provider := P}) when is_list(List) ->
    lists:any(fun(E) -> cel_expr_value:equal(A, E, P) end, List);
call(<<"@in">>, global, [A, Map], _Ctx) when is_map(Map) ->
    map_find(A, Map) =/= error;
call(<<"_[_]">>, global, [{optional, _} = Optional, Index], _Ctx) ->
    optional_index(Optional, Index);
call(<<"_[_]">>, global, [optional_none, _Index], _Ctx) ->
    optional_none;
call(<<"_[?_]">>, global, [Target, Index], _Ctx) ->
    optional_index(Target, Index);
call(<<"_[_]">>, global, [List, Index], _Ctx) when is_list(List) ->
    list_index(List, Index);
call(<<"_[_]">>, global, [Map, Key], _Ctx) when is_map(Map) ->
    case map_find(Key, Map) of
        {ok, Value} -> Value;
        error -> cel_expr_value:error(<<"no such key: ", (key_text(Key))/binary>>)
    end;
call(<<"size">>, _Style, [A], _Ctx) ->
    size_of(A);
%% Strings
call(<<"contains">>, receiver, [S, Sub], _Ctx) when is_binary(S), is_binary(Sub) ->
    Sub =:= <<>> orelse binary:match(S, Sub) =/= nomatch;
call(<<"startsWith">>, receiver, [S, Prefix], _Ctx) when is_binary(S), is_binary(Prefix) ->
    binary:longest_common_prefix([S, Prefix]) =:= byte_size(Prefix);
call(<<"endsWith">>, receiver, [S, Suffix], _Ctx) when is_binary(S), is_binary(Suffix) ->
    binary:longest_common_suffix([S, Suffix]) =:= byte_size(Suffix);
call(<<"matches">>, _Style, [S, Pattern], #{regex := Backend}) when
    is_binary(S), is_binary(Pattern)
->
    match(S, regex(Pattern, Backend));
call(<<"matches">>, _Style, [S, {regex, _, _} = Regex], _Ctx) when is_binary(S) ->
    match(S, Regex);
%% Conversions
call(<<"int">>, global, [A], _Ctx) ->
    to_int(A);
call(<<"uint">>, global, [A], _Ctx) ->
    to_uint(A);
call(<<"double">>, global, [A], _Ctx) ->
    to_double(A);
call(<<"string">>, global, [A], _Ctx) ->
    to_string(A);
call(<<"bytes">>, global, [{bytes, _} = A], _Ctx) ->
    A;
call(<<"bytes">>, global, [A], _Ctx) when is_binary(A) -> {bytes, A};
call(<<"bool">>, global, [A], _Ctx) ->
    to_bool(A);
call(<<"duration">>, global, [{duration, _} = A], _Ctx) ->
    A;
call(<<"duration">>, global, [A], _Ctx) when is_binary(A) -> cel_expr_time:parse_duration(A);
call(<<"timestamp">>, global, [{timestamp, _} = A], _Ctx) ->
    A;
call(<<"timestamp">>, global, [A], _Ctx) when is_binary(A) -> cel_expr_time:parse_timestamp(A);
call(<<"timestamp">>, global, [A], _Ctx) when is_integer(A) ->
    cel_expr_time:timestamp(A * 1000000000);
call(<<"dyn">>, global, [A], _Ctx) ->
    A;
call(<<"type">>, global, [A], _Ctx) ->
    cel_expr_value:type(A);
%% Timestamps and durations
call(Name, receiver, [{timestamp, T}], _Ctx) ->
    timestamp_field(Name, T, undefined, [{timestamp, T}]);
call(Name, receiver, [{timestamp, T}, Zone], _Ctx) when is_binary(Zone) ->
    timestamp_field(Name, T, Zone, [{timestamp, T}, Zone]);
call(Name, receiver, [{duration, D}], _Ctx) when
    Name =:= <<"getHours">>;
    Name =:= <<"getMinutes">>;
    Name =:= <<"getSeconds">>;
    Name =:= <<"getMilliseconds">>
->
    cel_expr_time:duration_field(Name, D);
call(Name, _Style, Args, _Ctx) ->
    no_overload(Name, Args).

timestamp_field(Name, T, Zone, Args) ->
    case defines(Name, receiver) andalso binary:match(Name, <<"get">>) =:= {0, 3} of
        true -> cel_expr_time:timestamp_field(Name, T, Zone);
        false -> no_overload(Name, Args)
    end.

-spec no_overload(binary(), [cel_expr_value:value()]) -> no_return().
no_overload(Name, Args) ->
    Types = lists:join(<<", ">>, [cel_expr_value:type_name(A) || A <- Args]),
    cel_expr_value:error(iolist_to_binary([<<"no such overload: ">>, Name, $(, Types, $)])).

%%% Arithmetic

add(A, B) when is_integer(A), is_integer(B) -> cel_expr_value:int(A + B);
add({uint, A}, {uint, B}) -> cel_expr_value:uint(A + B);
add(A, B) when is_binary(A), is_binary(B) -> <<A/binary, B/binary>>;
add({bytes, A}, {bytes, B}) -> {bytes, <<A/binary, B/binary>>};
add(A, B) when is_list(A), is_list(B) -> A ++ B;
add({timestamp, T}, {duration, D}) -> cel_expr_time:timestamp(T + D);
add({duration, D}, {timestamp, T}) -> cel_expr_time:timestamp(T + D);
add({duration, A}, {duration, B}) -> cel_expr_time:duration(A + B);
add(A, B) -> doubles(<<"_+_">>, fun dadd/2, A, B).

sub(A, B) when is_integer(A), is_integer(B) -> cel_expr_value:int(A - B);
sub({uint, A}, {uint, B}) -> cel_expr_value:uint(A - B);
sub({timestamp, A}, {timestamp, B}) -> cel_expr_time:duration(A - B);
sub({timestamp, T}, {duration, D}) -> cel_expr_time:timestamp(T - D);
sub({duration, A}, {duration, B}) -> cel_expr_time:duration(A - B);
sub(A, B) -> doubles(<<"_-_">>, fun(X, Y) -> dadd(X, dneg(Y)) end, A, B).

mul(A, B) when is_integer(A), is_integer(B) -> cel_expr_value:int(A * B);
mul({uint, A}, {uint, B}) -> cel_expr_value:uint(A * B);
mul(A, B) -> doubles(<<"_*_">>, fun dmul/2, A, B).

divide(A, 0) when is_integer(A) -> cel_expr_value:error(<<"divide by zero">>);
divide(A, B) when is_integer(A), is_integer(B) -> cel_expr_value:int(A div B);
divide({uint, _}, {uint, 0}) -> cel_expr_value:error(<<"divide by zero">>);
divide({uint, A}, {uint, B}) -> {uint, A div B};
divide(A, B) -> doubles(<<"_/_">>, fun ddiv/2, A, B).

modulo(A, 0) when is_integer(A) -> cel_expr_value:error(<<"modulus by zero">>);
modulo(A, B) when is_integer(A), is_integer(B) -> A rem B;
modulo({uint, _}, {uint, 0}) -> cel_expr_value:error(<<"modulus by zero">>);
modulo({uint, A}, {uint, B}) -> {uint, A rem B};
modulo(A, B) -> no_overload(<<"_%_">>, [A, B]).

doubles(Name, Op, A, B) ->
    case cel_expr_value:is_double(A) andalso cel_expr_value:is_double(B) of
        true -> Op(A, B);
        false -> no_overload(Name, [A, B])
    end.

%% IEEE 754 double arithmetic, with NaN and the infinities as atoms.
dadd(nan, _) ->
    nan;
dadd(_, nan) ->
    nan;
dadd(infinity, '-infinity') ->
    nan;
dadd('-infinity', infinity) ->
    nan;
dadd(Inf, _) when is_atom(Inf) -> Inf;
dadd(_, Inf) when is_atom(Inf) -> Inf;
dadd(X, Y) ->
    try
        X + Y
    catch
        error:badarith -> infinity_like(X)
    end.

dneg(nan) -> nan;
dneg(infinity) -> '-infinity';
dneg('-infinity') -> infinity;
dneg(X) -> -X.

dmul(nan, _) ->
    nan;
dmul(_, nan) ->
    nan;
dmul(X, Y) when is_atom(X); is_atom(Y) ->
    case is_zero(X) orelse is_zero(Y) of
        true -> nan;
        false -> signed_infinity(negative(X) xor negative(Y))
    end;
dmul(X, Y) ->
    try
        X * Y
    catch
        error:badarith -> signed_infinity(negative(X) xor negative(Y))
    end.

ddiv(nan, _) ->
    nan;
ddiv(_, nan) ->
    nan;
ddiv(X, Y) when is_atom(X), is_atom(Y) -> nan;
ddiv(X, Y) when is_atom(X) -> signed_infinity(negative(X) xor negative(Y));
ddiv(X, Y) when is_atom(Y) ->
    case negative(X) xor negative(Y) of
        true -> -0.0;
        false -> 0.0
    end;
ddiv(X, Y) when Y == 0 ->
    case X == 0 of
        true -> nan;
        false -> signed_infinity(negative(X) xor negative(Y))
    end;
ddiv(X, Y) ->
    try
        X / Y
    catch
        error:badarith -> signed_infinity(negative(X) xor negative(Y))
    end.

is_zero(X) -> is_float(X) andalso X == 0.

negative(infinity) ->
    false;
negative('-infinity') ->
    true;
negative(X) ->
    <<Sign:1, _:63>> = <<X/float>>,
    Sign =:= 1.

signed_infinity(true) -> '-infinity';
signed_infinity(false) -> infinity.

infinity_like(X) -> signed_infinity(negative(X)).

%%% Collections

size_of(S) when is_binary(S) -> code_points(S, 0);
size_of({bytes, B}) -> byte_size(B);
size_of(L) when is_list(L) -> length(L);
size_of(M) when is_map(M) -> map_size(M);
size_of(A) -> no_overload(<<"size">>, [A]).

%% Code points are the bytes that do not continue one.
code_points(<<>>, N) -> N;
code_points(<<2#10:2, _:6, Rest/binary>>, N) -> code_points(Rest, N);
code_points(<<_, Rest/binary>>, N) -> code_points(Rest, N + 1).

list_index(List, Index) ->
    I =
        case Index of
            N when is_integer(N) -> N;
            {uint, N} ->
                N;
            D ->
                case cel_expr_value:is_double(D) andalso is_float(D) andalso D == trunc(D) of
                    true -> trunc(D);
                    false -> no_overload(<<"_[_]">>, [List, Index])
                end
        end,
    case I >= 0 andalso I < length(List) of
        true -> lists:nth(I + 1, List);
        false -> cel_expr_value:error(<<"index out of range: ", (integer_to_binary(I))/binary>>)
    end.

%% `a[?i]': `a[i]' if `a' has the index (or key) `i', as an optional; on an
%% optional too.
optional_index(optional_none, _Index) ->
    optional_none;
optional_index({optional, Target}, Index) ->
    optional_index(Target, Index);
optional_index(List, Index) when is_list(List) ->
    try list_index(List, Index) of
        Value -> {optional, Value}
    catch
        throw:{cel_expr_error, <<"index out of range: ", _/binary>>} -> optional_none
    end;
optional_index(Map, Key) when is_map(Map) ->
    case map_find(Key, Map) of
        {ok, Value} -> {optional, Value};
        error -> optional_none
    end;
optional_index(Target, Index) ->
    no_overload(<<"_[?_]">>, [Target, Index]).

%% The value of a key in a map, comparing numbers by value whatever their
%% types.
map_find(Key, Map) when is_integer(Key) ->
    case maps:find(Key, Map) of
        error when Key >= 0 -> maps:find({uint, Key}, Map);
        Found -> Found
    end;
map_find({uint, N} = Key, Map) ->
    case maps:find(Key, Map) of
        error when N =< ?INT64_MAX -> maps:find(N, Map);
        Found -> Found
    end;
map_find(Key, Map) when is_float(Key) ->
    case Key == trunc(Key) of
        true -> map_find(trunc(Key), Map);
        false -> error
    end;
map_find(Key, Map) when is_binary(Key); is_boolean(Key) ->
    maps:find(Key, Map);
map_find(_Key, _Map) ->
    error.

key_text(Key) when is_binary(Key) -> Key;
key_text(Key) -> to_string(Key).

%%% Regular expressions

%% @doc Whether a regular expression backend can be used: `re' always
%% can, and `re2' when the re2 package and its NIF load.
-spec regex_backend(term()) -> ok | {error, binary()}.
regex_backend(re) ->
    ok;
regex_backend(re2) ->
    case code:ensure_loaded(re2) of
        {module, re2} ->
            ok;
        {error, nofile} ->
            {error, <<"the re2 regex backend needs the re2 package, which is not installed">>};
        {error, Reason} ->
            {error,
                iolist_to_binary(
                    io_lib:format(
                        "the re2 regex backend needs the re2 package, which failed to load: ~p",
                        [Reason]
                    )
                )}
    end;
regex_backend(Backend) ->
    {error, iolist_to_binary(io_lib:format("unknown regex backend: ~p", [Backend]))}.

%% @doc Compiles a regular expression with RE2 syntax, as CEL's `matches'
%% takes, on a backend: `re' runs it with RE2's meaning, refusing what it
%% cannot, and `re2' refuses what RE2 refuses.
-spec regex(binary(), regex_backend()) -> regex().
regex(Pattern, re) ->
    case translate_regex(Pattern) of
        {ok, Translated} -> regex_compile(Pattern, Translated, re);
        {error, Reason} -> regex_error(Pattern, Reason)
    end;
regex(Pattern, re2) ->
    regex_compile(Pattern, Pattern, re2).

%% Compiles what a backend runs for `Pattern', which errors name.
regex_compile(Pattern, Source, re) ->
    case re:compile(Source, [unicode, dollar_endonly]) of
        {ok, Compiled} -> {regex, re, Compiled};
        {error, {Reason, _}} -> regex_error(Pattern, Reason)
    end;
regex_compile(Pattern, Source, re2) ->
    try re2:compile(Source) of
        {ok, Compiled} -> {regex, re2, Compiled};
        %% RE2's message, as bytes of UTF-8.
        {error, {_Code, Reason, _Arg}} -> regex_error(Pattern, list_to_binary(Reason));
        {error, Reason} -> regex_error(Pattern, atom_to_list(Reason))
    catch
        error:undef ->
            {error, Message} = regex_backend(re2),
            cel_expr_value:error(Message)
    end.

-spec regex_error(binary(), unicode:chardata()) -> no_return().
regex_error(Pattern, Reason) ->
    cel_expr_value:error(
        unicode:characters_to_binary(["invalid regular expression '", Pattern, "': ", Reason])
    ).

%% A pattern of RE2's syntax rewritten so that OTP's re runs it with RE2's
%% meaning, or why it cannot be: a construct that RE2 does not have, which
%% re might run with another meaning (lookarounds, backreferences, atomic
%% groups, possessive quantifiers, PCRE's escapes and options and the
%% like), or a repetition RE2 refuses as too large. Escapes, groups and
%% POSIX classes are checked against what RE2 has, and these are
%% rewritten, as PCRE reads them otherwise:
%%
%% - a `{' that does not begin a repetition as RE2 reads one (`{n}', `{n,}'
%%   or `{n,m}', without spaces or leading zeros), which is a literal `{',
%%   as PCRE would read `{,n}' and `{ n }' as repetitions;
%% - `\s', `\S' and `\v', whose whitespace has no vertical tab to RE2;
%% - octal escapes, which PCRE might read as backreferences;
%% - a `-' after `\d', `[:alpha:]' and the like in a class, which is a
%%   literal `-' to RE2, and an error to PCRE, and a class that begins with
%%   `:', `.' or `=', which PCRE refuses as a POSIX class out of place;
%% - `^' in multi-line mode, which PCRE does not match after a newline that
%%   ends the subject;
%% - `^', `$', `\b', `\B', `\A' and `\z', which RE2 repeats and PCRE refuses
%%   to, in a group of their own.
-spec translate_regex(binary()) -> {ok, binary()} | {error, unicode:chardata()}.
translate_regex(Pattern) ->
    translate_regex(Pattern, none, [{1, false}], []).

%% `Prev' is what came last outside a class: `quantifier', `{atom, N}',
%% whose repetitions are nested to a product of `N', or `none'. `Groups' is
%% each open group's, innermost first: the largest product of nested
%% repetitions in it, which RE2 refuses over 1000, and whether it is in
%% multi-line mode.
translate_regex(<<>>, _Prev, _Groups, Acc) ->
    {ok, iolist_to_binary(lists:reverse(Acc))};
translate_regex(<<"\\Q", Rest/binary>>, Prev, Groups, Acc) ->
    %% Literal text, to the next \E, as both read it.
    {Literal, After} =
        case binary:split(Rest, <<"\\E">>) of
            [L, A] -> {L, A};
            [L] -> {L, <<>>}
        end,
    Prev1 =
        case Literal of
            <<>> -> Prev;
            _ -> {atom, 1}
        end,
    translate_regex(After, Prev1, Groups, [[<<"\\Q">>, Literal, <<"\\E">>] | Acc]);
translate_regex(<<"\\C", _/binary>>, _Prev, _Groups, _Acc) ->
    %% Any byte, which re cannot match in a UTF-8 subject.
    unsupported(<<"\\C">>);
translate_regex(<<$\\, Rest/binary>>, _Prev, Groups, Acc) ->
    case regex_escape(Rest, outside) of
        {ok, Out, After} -> translate_regex(After, {atom, 1}, Groups, [Out | Acc]);
        {error, _} = Error -> Error
    end;
translate_regex(<<$[, Rest/binary>>, _Prev, Groups, Acc) ->
    case regex_class(Rest) of
        {ok, Out, After} -> translate_regex(After, {atom, 1}, Groups, [[$[ | Out] | Acc]);
        {error, _} = Error -> Error
    end;
translate_regex(<<"(?", Rest/binary>>, Prev, Groups, Acc) ->
    case regex_group(Rest) of
        {named, Out, After} ->
            [{_, Multiline} | _] = Groups,
            translate_regex(After, none, [{1, Multiline} | Groups], [[<<"(?">>, Out] | Acc]);
        {group, Out, After} ->
            [{_, Multiline} | _] = Groups,
            Frame = {1, regex_multiline(Out, Multiline)},
            translate_regex(After, none, [Frame | Groups], [[<<"(?">>, Out] | Acc]);
        {flags, Out, After} ->
            [{Max, Multiline} | Outer] = Groups,
            Groups1 = [{Max, regex_multiline(Out, Multiline)} | Outer],
            translate_regex(After, Prev, Groups1, [[<<"(?">>, Out] | Acc]);
        {error, _} = Error ->
            Error
    end;
translate_regex(<<"(*", _/binary>>, _Prev, _Groups, _Acc) ->
    unsupported(<<"(*">>);
translate_regex(<<$(, Rest/binary>>, _Prev, [{_, Multiline} | _] = Groups, Acc) ->
    translate_regex(Rest, none, [{1, Multiline} | Groups], [$( | Acc]);
translate_regex(<<$), Rest/binary>>, _Prev, [{Inner, _}, {Outer, Multiline} | Groups], Acc) ->
    translate_regex(Rest, {atom, Inner}, [{max(Inner, Outer), Multiline} | Groups], [$) | Acc]);
translate_regex(<<$^, Rest/binary>>, _Prev, [{_, true} | _] = Groups, Acc) ->
    translate_regex(Rest, {atom, 1}, Groups, [<<"(?:^|(?<=\n))">> | Acc]);
translate_regex(<<C, Rest/binary>>, _Prev, Groups, Acc) when C =:= $^; C =:= $$ ->
    translate_regex(Rest, {atom, 1}, Groups, [[<<"(?:">>, C, $)] | Acc]);
translate_regex(<<$|, Rest/binary>>, _Prev, Groups, Acc) ->
    translate_regex(Rest, none, Groups, [$| | Acc]);
translate_regex(<<${, Rest/binary>> = Bin, Prev, [{Top, Multiline} | Outer] = Groups, Acc) ->
    case regex_repeat(Rest) of
        {ok, Min, Max, After} ->
            Text = binary:part(Bin, 0, byte_size(Bin) - byte_size(After)),
            %% RE2 refuses counts over 1000, nested ones included.
            Count =
                case Max of
                    infinity -> Min;
                    _ -> Max
                end,
            Inner =
                case Prev of
                    {atom, N} -> N;
                    _ -> 1
                end,
            Product = max(Count, 1) * Inner,
            case Min > 1000 orelse Count > 1000 orelse Min > Count orelse Product > 1000 of
                true ->
                    {error, ["invalid repetition size: ", Text]};
                false ->
                    Groups1 = [{max(Top, Product), Multiline} | Outer],
                    translate_regex(After, quantifier, Groups1, [Text | Acc])
            end;
        error ->
            translate_regex(Rest, {atom, 1}, Groups, [<<"\\{">> | Acc])
    end;
translate_regex(<<$+, _/binary>>, quantifier, _Groups, _Acc) ->
    unsupported(<<"possessive quantifier">>);
translate_regex(<<C, Rest/binary>>, _Prev, Groups, Acc) when C =:= $*; C =:= $+; C =:= $? ->
    translate_regex(Rest, quantifier, Groups, [C | Acc]);
translate_regex(<<C, Rest/binary>>, _Prev, Groups, Acc) ->
    translate_regex(Rest, {atom, 1}, Groups, [C | Acc]).

-spec unsupported(unicode:chardata()) -> {error, unicode:chardata()}.
unsupported(Construct) ->
    {error, ["unsupported construct ", Construct]}.

%% A group or flags after `(?', as RE2 has them: `(?:', the named groups
%% `(?P<name>' and `(?<name>', and the flags i, m, s and U, set and cleared
%% after a `-', for the rest of the group, `(?flags)', or in a group of
%% their own, `(?flags:'.
regex_group(<<"P<", Rest/binary>>) ->
    regex_group_name(<<"P<">>, Rest);
regex_group(<<$<, C, _/binary>> = Bin) when C =/= $=, C =/= $! ->
    regex_group_name(<<"<">>, binary:part(Bin, 1, byte_size(Bin) - 1));
regex_group(Bin) ->
    regex_flags(Bin, Bin, set).

regex_group_name(Prefix, Rest) ->
    case binary:split(Rest, <<">">>) of
        [Name, After] -> {named, [Prefix, Name, $>], After};
        [_] -> unsupported([<<"(?">>, Prefix])
    end.

%% Whether flags `(?flags)' or `(?flags:' leave multi-line mode on.
regex_multiline(Flags, Multiline) ->
    {Set, Clear} =
        case binary:split(Flags, <<"-">>) of
            [S, C] -> {S, C};
            [S] -> {S, <<>>}
        end,
    Has = fun(Part) -> binary:match(Part, <<"m">>) =/= nomatch end,
    (Multiline orelse Has(Set)) andalso not Has(Clear).

%% `State' is `set', `clear' after a `-' and a flag, or `clear_start' just
%% after the `-', which RE2 wants a flag after.
regex_flags(Bin, <<C, Rest/binary>>, State) when C =:= $i; C =:= $m; C =:= $s; C =:= $U ->
    regex_flags(
        Bin,
        Rest,
        case State of
            clear_start -> clear;
            _ -> State
        end
    );
regex_flags(Bin, <<$-, Rest/binary>>, set) ->
    regex_flags(Bin, Rest, clear_start);
regex_flags(Bin, <<C, Rest/binary>>, State) when
    (C =:= $) orelse C =:= $:), State =/= clear_start
->
    Out = binary:part(Bin, 0, byte_size(Bin) - byte_size(Rest)),
    case C of
        $) -> {flags, Out, Rest};
        $: -> {group, Out, Rest}
    end;
regex_flags(Bin, Rest, _State) ->
    Read = binary:part(Bin, 0, byte_size(Bin) - byte_size(Rest)),
    Next =
        case Rest of
            <<C/utf8, _/binary>> -> <<C/utf8>>;
            <<C, _/binary>> -> <<C>>;
            <<>> -> <<>>
        end,
    unsupported([<<"(?">>, Read, Next]).

%% A repetition's bounds after its `{', as RE2 reads them: at most nine
%% digits each, without leading zeros.
regex_repeat(Bin) ->
    maybe
        {ok, Min, Rest} ?= regex_count(Bin),
        {ok, Max, <<$}, After/binary>>} ?=
            case Rest of
                <<$,, $}, _/binary>> -> {ok, infinity, binary:part(Rest, 1, byte_size(Rest) - 1)};
                <<$,, R/binary>> -> regex_count(R);
                _ -> {ok, Min, Rest}
            end,
        {ok, Min, Max, After}
    else
        _ -> error
    end.

regex_count(<<$0, D, _/binary>>) when D >= $0, D =< $9 ->
    error;
regex_count(Bin) ->
    Digits = digits(Bin),
    case byte_size(Digits) of
        N when N >= 1, N =< 9 ->
            {ok, binary_to_integer(Digits), binary:part(Bin, N, byte_size(Bin) - N)};
        _ ->
            error
    end.

digits(<<D, Rest/binary>>) when D >= $0, D =< $9 -> <<D, (digits(Rest))/binary>>;
digits(_) -> <<>>.

%% An escape after its `\', outside a class or in one, as RE2 has them: in
%% a class, \b (a backspace to PCRE), \A, \z and \Q are not.
regex_escape(<<C, Rest/binary>>, _Where) when C =:= $a; C =:= $f; C =:= $t; C =:= $n; C =:= $r ->
    {ok, [$\\, C], Rest};
regex_escape(<<$v, Rest/binary>>, _Where) ->
    {ok, <<"\\x{B}">>, Rest};
regex_escape(<<$s, Rest/binary>>, outside) ->
    {ok, <<"[\\t\\n\\f\\r ]">>, Rest};
regex_escape(<<$s, Rest/binary>>, class) ->
    {ok, <<"\\t\\n\\f\\r ">>, Rest};
regex_escape(<<$S, Rest/binary>>, outside) ->
    {ok, <<"[^\\t\\n\\f\\r ]">>, Rest};
regex_escape(<<$S, Rest/binary>>, class) ->
    %% Everything but RE2's whitespace, as ranges, which a class can hold.
    {ok, <<"\\x{0}-\\x{8}\\x{B}\\x{E}-\\x{1F}\\x{21}-\\x{10FFFF}">>, Rest};
regex_escape(<<C, Rest/binary>>, _Where) when C =:= $d; C =:= $D; C =:= $w; C =:= $W ->
    {ok, [$\\, C], Rest};
regex_escape(<<C, Rest/binary>>, outside) when C =:= $b; C =:= $B; C =:= $A; C =:= $z ->
    {ok, [<<"(?:\\">>, C, $)], Rest};
regex_escape(<<$0, Rest/binary>>, _Where) ->
    %% \0 and up to two more octal digits.
    regex_octal(Rest, 0, 2);
regex_escape(<<C, D, _/binary>> = Bin, _Where) when C >= $1, C =< $7, D >= $0, D =< $7 ->
    %% Up to three octal digits; a lone digit would be a backreference.
    regex_octal(Bin, 0, 3);
regex_escape(<<$x, H1, H2, Rest/binary>>, _Where) when ?IS_HEX(H1), ?IS_HEX(H2) ->
    {ok, [<<"\\x">>, H1, H2], Rest};
regex_escape(<<"x{", Rest/binary>>, _Where) ->
    case binary:split(Rest, <<"}">>) of
        [Hex, After] when Hex =/= <<>> ->
            case lists:all(fun(H) -> ?IS_HEX(H) end, binary_to_list(Hex)) of
                true -> {ok, [<<"\\x{">>, Hex, $}], After};
                false -> unsupported(<<"\\x">>)
            end;
        _ ->
            unsupported(<<"\\x">>)
    end;
regex_escape(<<C, Rest/binary>>, _Where) when C =:= $p; C =:= $P ->
    regex_property(C, Rest);
regex_escape(<<C, Rest/binary>>, _Where) when
    C < 16#80,
    not (C >= $a andalso C =< $z),
    not (C >= $A andalso C =< $Z),
    not (C >= $0 andalso C =< $9)
->
    %% Punctuation, which stands for itself.
    {ok, [$\\, C], Rest};
regex_escape(<<>>, _Where) ->
    %% A trailing \, which re refuses as RE2 does.
    {ok, <<"\\">>, <<>>};
regex_escape(<<C/utf8, _/binary>>, _Where) ->
    unsupported([$\\, C]);
regex_escape(<<C, _/binary>>, _Where) ->
    unsupported([$\\, C]).

regex_octal(<<D, Rest/binary>>, N, Digits) when Digits > 0, D >= $0, D =< $7 ->
    regex_octal(Rest, N * 8 + D - $0, Digits - 1);
regex_octal(Rest, N, _Digits) ->
    {ok, [<<"\\x{">>, integer_to_binary(N, 16), $}], Rest}.

%% A Unicode class after `\p' or `\P', but not PCRE's own: its special
%% classes (Xan, Xps, Xsp, Xuc, Xwd, L&) and its classes of properties with
%% values (sc:Greek, scx:Greek, Bidi_Class:L).
regex_property(C, <<${, Rest/binary>>) ->
    case binary:split(Rest, <<"}">>) of
        [Name, After] ->
            Loose = string:lowercase(
                binary:replace(Name, [<<"^">>, <<" ">>, <<"_">>, <<"-">>], <<>>, [global])
            ),
            case
                lists:member(Loose, [
                    <<"xan">>, <<"xps">>, <<"xsp">>, <<"xuc">>, <<"xwd">>, <<"l&">>
                ]) orelse
                    binary:match(Name, <<":">>) =/= nomatch
            of
                true -> unsupported([$\\, C, ${, Name, $}]);
                false -> {ok, [$\\, C, ${, Name, $}], After}
            end;
        [_] ->
            {ok, [$\\, C, ${], Rest}
    end;
regex_property(C, <<Name/utf8, Rest/binary>>) ->
    {ok, [$\\, C, <<Name/utf8>>], Rest};
regex_property(C, Rest) ->
    {ok, [$\\, C], Rest}.

%% A character class after its `[': its contents and the rest of the
%% pattern. Its first character, even after a `^', may be a literal `]'.
regex_class(<<$^, $], Rest/binary>>) ->
    regex_class_range(Rest, [<<"^]">>]);
regex_class(<<$^, C, Rest/binary>>) when ?IS_POSIX_START(C) ->
    regex_class_range(Rest, [[$^, $\\, C]]);
regex_class(<<$^, Rest/binary>>) ->
    regex_class_body(Rest, false, [$^]);
regex_class(<<$], Rest/binary>>) ->
    regex_class_range(Rest, [$]]);
regex_class(<<C, Rest/binary>>) when ?IS_POSIX_START(C) -> regex_class_range(Rest, [[$\\, C]]);
regex_class(Rest) ->
    regex_class_body(Rest, false, []).

%% `Set' is whether the last item was a set, such as \d or [:alpha:], which
%% a `-' after it does not make a range of to RE2.
regex_class_body(<<>>, _Set, Acc) ->
    {ok, lists:reverse(Acc), <<>>};
regex_class_body(<<$], Rest/binary>>, _Set, Acc) ->
    {ok, lists:reverse([$] | Acc]), Rest};
regex_class_body(<<$-, C, Rest/binary>>, true, Acc) when C =/= $] ->
    regex_class_body(<<C, Rest/binary>>, false, [<<"\\-">> | Acc]);
regex_class_body(<<$\\, Rest/binary>>, _Set, Acc) ->
    case regex_escape(Rest, class) of
        {ok, Out, After} ->
            Set =
                case Rest of
                    <<C, _/binary>> -> lists:member(C, "dDwWsSpP");
                    <<>> -> false
                end,
            case Set of
                true -> regex_class_body(After, true, [Out | Acc]);
                false -> regex_class_range(After, [Out | Acc])
            end;
        {error, _} = Error ->
            Error
    end;
regex_class_body(<<"[:", Rest/binary>> = Bin, _Set, Acc) ->
    case re:run(Rest, <<"^\\^?([a-z]+):]">>, [{capture, [0, 1], binary}]) of
        {match, [Whole, Name]} ->
            Names = [
                <<"alnum">>,
                <<"alpha">>,
                <<"ascii">>,
                <<"blank">>,
                <<"cntrl">>,
                <<"digit">>,
                <<"graph">>,
                <<"lower">>,
                <<"print">>,
                <<"punct">>,
                <<"space">>,
                <<"upper">>,
                <<"word">>,
                <<"xdigit">>
            ],
            case lists:member(Name, Names) of
                true ->
                    After = binary:part(Rest, byte_size(Whole), byte_size(Rest) - byte_size(Whole)),
                    regex_class_body(After, true, [[<<"[:">>, Whole] | Acc]);
                false ->
                    unsupported(binary:part(Bin, 0, 2 + byte_size(Whole)))
            end;
        nomatch ->
            case re:run(Rest, <<"^[^]]*:]">>, [{capture, none}]) of
                %% Any other [:...:], such as PCRE's [:<:].
                match ->
                    [Construct | _] = binary:split(Bin, <<":]">>),
                    unsupported([Construct, <<":]">>]);
                nomatch ->
                    regex_class_body(Rest, false, [<<"\\[">> | Acc])
            end
    end;
regex_class_body(<<$[, C, Rest/binary>>, _Set, Acc) when C =:= $.; C =:= $= ->
    %% A literal [, which PCRE would read as a collating element.
    regex_class_body(<<C, Rest/binary>>, false, [<<"\\[">> | Acc]);
regex_class_body(<<C/utf8, Rest/binary>>, _Set, Acc) ->
    regex_class_range(Rest, [<<C/utf8>> | Acc]);
regex_class_body(<<C, Rest/binary>>, _Set, Acc) ->
    regex_class_range(Rest, [C | Acc]).

%% The rest of a class after a character, which a `-' and a character make
%% the first of a range. The last is one character, even a `[', which PCRE
%% would read as the start of a POSIX class.
regex_class_range(<<$-, Next, _/binary>> = Bin, Acc) when Next =/= $] ->
    case Bin of
        <<$-, $\\, Rest/binary>> ->
            case regex_escape(Rest, class) of
                {ok, Out, After} -> regex_class_body(After, false, [Out, $- | Acc]);
                {error, _} = Error -> Error
            end;
        <<$-, $[, Rest/binary>> ->
            regex_class_body(Rest, false, [<<"\\[">>, $- | Acc]);
        <<$-, Last/utf8, Rest/binary>> ->
            regex_class_body(Rest, false, [<<Last/utf8>>, $- | Acc]);
        <<$-, Last, Rest/binary>> ->
            regex_class_body(Rest, false, [Last, $- | Acc])
    end;
regex_class_range(Rest, Acc) ->
    regex_class_body(Rest, false, Acc).

%% @doc Whether a regular expression compiled by {@link regex/2} matches
%% part of `S', as `matches' tests it. Fails with `{cel_expr_error,
%% Message}' if the backend gives up, as `re' does on a match that
%% backtracks too far.
-spec matches(binary(), regex()) -> boolean().
matches(S, Regex) ->
    match(S, Regex).

match(S, Regex) ->
    regex_run(S, Regex, 0, {capture, none}) =:= match.

regex_run(S, {regex, re, Compiled}, Offset, Capture) ->
    Options = [{offset, Offset}, Capture, {match_limit, ?MATCH_LIMIT}, report_errors],
    Result =
        case Offset of
            0 ->
                re:run(S, Compiled, Options);
            _ ->
                %% re:run checks that all of the subject is UTF-8 every
                %% time, which would make finding each match in turn take
                %% time quadratic in the subject. This, which re's own
                %% global matching runs on, does not: the search from the
                %% subject's start has checked it.
                re:internal_run(S, Compiled, Options, false)
        end,
    case Result of
        {error, _} -> cel_expr_value:error(<<"regular expression match limit exceeded">>);
        _ -> Result
    end;
regex_run(S, {regex, re2, Compiled}, Offset, Capture) ->
    case re2:match(S, Compiled, [{offset, Offset}, Capture]) of
        {error, Reason} ->
            cel_expr_value:error(
                <<"regular expression match failed: ", (atom_to_binary(Reason))/binary>>
            );
        Result ->
            Result
    end.

%% @doc Compiles a regular expression as {@link regex/2} does, to find
%% where it matches with {@link regex_find/3}.
%%
%% The re2 package does not tell where an empty match is, nor an empty
%% group from one that took no part in the match. So what runs is the
%% pattern and, in a group after its own, the character that follows it, or
%% the subject's end, one of which always does: the match is then empty
%% only at the subject's end, and the last group begins where the pattern's
%% match ends. RE2 also has `\B' match between the bytes of a character,
%% where neither follows, so such matches, which Go's `regexp' does not
%% find, are left out.
-spec regex_search(binary(), regex_backend()) -> regex_search().
regex_search(Pattern, Backend) ->
    %% The pattern has to compile alone: `a)(b' would in a group.
    _ = regex(Pattern, Backend),
    Source = regex_embeddable(Pattern, Backend),
    %% Matches the empty string without trying the pattern, with a last
    %% group that takes part, so that both backends list every group.
    Probe = regex_compile(Pattern, [<<"(?:">>, Source, <<")??()">>], Backend),
    {match, [_Whole | Groups]} = regex_run(<<>>, Probe, 0, {capture, all, index}),
    Regex = regex_compile(Pattern, [<<"(?:">>, Source, <<")((?s:.)|\\z)">>], Backend),
    {regex_search, length(Groups) - 1, Regex}.

%% A valid pattern as its backend runs it, to put in a group: a \Q without
%% its \E would quote the end of the group too.
regex_embeddable(Pattern, re) ->
    {ok, Translated} = translate_regex(Pattern),
    Translated;
regex_embeddable(Pattern, re2) ->
    case regex_quotes_end(Pattern) of
        true -> [Pattern, <<"\\E">>];
        false -> Pattern
    end.

regex_quotes_end(<<"\\Q", Rest/binary>>) ->
    case binary:split(Rest, <<"\\E">>) of
        [_, After] -> regex_quotes_end(After);
        [_] -> true
    end;
regex_quotes_end(<<$\\, _, Rest/binary>>) ->
    regex_quotes_end(Rest);
regex_quotes_end(<<_, Rest/binary>>) ->
    regex_quotes_end(Rest);
regex_quotes_end(<<>>) ->
    false.

%% @doc How many capturing groups a regular expression has.
-spec regex_groups(regex_search()) -> non_neg_integer().
regex_groups({regex_search, Groups, _Regex}) -> Groups.

%% @doc The first match in `S' at or after the byte `Offset': where it
%% begins and ends, and the text of each capturing group, which is empty
%% for one that took no part in the match. `S' has to have been searched
%% from its start before it is from another offset, which has to be a
%% character's. Fails as {@link matches/2} does.
-spec regex_find(binary(), regex_search(), non_neg_integer()) ->
    {non_neg_integer(), non_neg_integer(), [binary()]} | nomatch.
regex_find(S, {regex_search, Count, Regex}, Offset) ->
    case regex_run(S, Regex, Offset, {capture, all, index}) of
        {match, [Whole | Captured]} ->
            {Groups, [Next]} = lists:split(Count, Captured),
            {regex_position(Whole, S), regex_position(Next, S), [
                regex_text(Group, S)
             || Group <- Groups
            ]};
        nomatch ->
            nomatch
    end.

regex_position({_, 0}, S) -> byte_size(S);
regex_position({Start, _}, _S) -> Start.

regex_text({_, 0}, _S) -> <<>>;
regex_text({Start, Length}, S) -> binary:part(S, Start, Length).

%%% Conversions

to_int(A) when is_integer(A) ->
    A;
to_int({uint, N}) ->
    cel_expr_value:int(N);
to_int(A) when is_float(A) ->
    case A > -9223372036854775808.0 andalso A < 9223372036854775808.0 of
        true -> trunc(A);
        false -> cel_expr_value:error(<<"int overflow">>)
    end;
to_int(A) when A =:= nan; A =:= infinity; A =:= '-infinity' ->
    cel_expr_value:error(<<"int overflow">>);
to_int(A) when is_binary(A) ->
    case parse_integer(A, true) of
        {ok, N} -> cel_expr_value:int(N);
        error -> cel_expr_value:error(<<"invalid int: '", A/binary, "'">>)
    end;
to_int({duration, D}) ->
    D;
to_int({timestamp, T}) ->
    cel_expr_time:floor_div(T, 1000000000);
to_int(A) ->
    no_overload(<<"int">>, [A]).

to_uint({uint, _} = A) ->
    A;
to_uint(A) when is_integer(A) ->
    cel_expr_value:uint(A);
to_uint(A) when is_float(A) ->
    case A > -1.0 andalso A < 18446744073709551616.0 of
        true -> {uint, trunc(A)};
        false -> cel_expr_value:error(<<"uint overflow">>)
    end;
to_uint(A) when A =:= nan; A =:= infinity; A =:= '-infinity' ->
    cel_expr_value:error(<<"uint overflow">>);
to_uint(A) when is_binary(A) ->
    case parse_integer(A, false) of
        {ok, N} -> cel_expr_value:uint(N);
        error -> cel_expr_value:error(<<"invalid uint: '", A/binary, "'">>)
    end;
to_uint(A) ->
    no_overload(<<"uint">>, [A]).

%% A decimal integer, signed if `Signed'.
parse_integer(<<$-, Digits/binary>>, true) ->
    case parse_digits(Digits) of
        {ok, N} -> {ok, -N};
        error -> error
    end;
parse_integer(<<$+, Digits/binary>>, true) ->
    parse_digits(Digits);
parse_integer(Digits, _Signed) ->
    parse_digits(Digits).

parse_digits(<<>>) ->
    error;
parse_digits(Digits) ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Digits)) of
        true -> {ok, binary_to_integer(Digits)};
        false -> error
    end.

to_double(A) when is_integer(A) -> float(A);
to_double({uint, N}) ->
    float(N);
to_double(A) when is_binary(A) -> parse_double(A);
to_double(A) ->
    case cel_expr_value:is_double(A) of
        true -> A;
        false -> no_overload(<<"double">>, [A])
    end.

%% A double as Go's `strconv.ParseFloat' reads one.
parse_double(Text) ->
    {Negative, Unsigned} =
        case Text of
            <<$-, R/binary>> -> {true, R};
            <<$+, R/binary>> -> {false, R};
            _ -> {false, Text}
        end,
    case string:lowercase(Unsigned) of
        Inf when Inf =:= <<"inf">>; Inf =:= <<"infinity">> ->
            signed_infinity(Negative);
        <<"nan">> ->
            nan;
        _ ->
            case
                re:run(Unsigned, "^([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?$", [
                    {capture, none}
                ])
            of
                match -> decimal_double(Negative, Unsigned);
                nomatch -> cel_expr_value:error(<<"invalid double: '", Text/binary, "'">>)
            end
    end.

decimal_double(Negative, Text) ->
    {Mantissa, Exponent} =
        case binary:split(Text, [<<"e">>, <<"E">>]) of
            [M, E] -> {M, <<"e", E/binary>>};
            [M] -> {M, <<>>}
        end,
    Point =
        case binary:split(Mantissa, <<".">>) of
            [<<>>, Frac] -> <<"0.", Frac/binary>>;
            [Int, <<>>] -> <<Int/binary, ".0">>;
            [Int, Frac] -> <<Int/binary, ".", Frac/binary>>;
            [Int] -> <<Int/binary, ".0">>
        end,
    Value =
        try
            binary_to_float(<<Point/binary, Exponent/binary>>)
        catch
            error:badarg -> infinity
        end,
    case Negative of
        true -> dneg(Value);
        false -> Value
    end.

to_string(A) when is_binary(A) ->
    A;
to_string(A) when is_integer(A) ->
    integer_to_binary(A);
to_string({uint, N}) ->
    integer_to_binary(N);
to_string(A) when is_boolean(A) ->
    atom_to_binary(A);
to_string({bytes, B}) ->
    case unicode:characters_to_binary(B) of
        B -> B;
        _ -> cel_expr_value:error(<<"invalid UTF-8 in bytes">>)
    end;
to_string({timestamp, T}) ->
    cel_expr_time:format_timestamp(T);
to_string({duration, D}) ->
    cel_expr_time:format_duration(D);
to_string({ip, _} = A) ->
    cel_expr_ext_network:format(A);
to_string({cidr, _, _} = A) ->
    cel_expr_ext_network:format(A);
to_string(A) ->
    case cel_expr_value:is_double(A) of
        true -> cel_expr_value:format_double(A, 6);
        false -> no_overload(<<"string">>, [A])
    end.

to_bool(A) when is_boolean(A) ->
    A;
to_bool(A) when is_binary(A) ->
    case A of
        _ when
            A =:= <<"1">>;
            A =:= <<"t">>;
            A =:= <<"T">>;
            A =:= <<"true">>;
            A =:= <<"TRUE">>;
            A =:= <<"True">>
        ->
            true;
        _ when
            A =:= <<"0">>;
            A =:= <<"f">>;
            A =:= <<"F">>;
            A =:= <<"false">>;
            A =:= <<"FALSE">>;
            A =:= <<"False">>
        ->
            false;
        _ ->
            cel_expr_value:error(<<"invalid bool: '", A/binary, "'">>)
    end;
to_bool(A) ->
    no_overload(<<"bool">>, [A]).
