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

-export([call/4, defines/2, regex/2, regex_backend/1]).

-export_type([style/0, context/0, regex_backend/0, regex/0]).

%% The re2 package is optional: its functions are called only on the re2
%% backend, which `regex_backend/1' checks is there.
-ignore_xref([{re2, compile, 1}, {re2, match, 3}]).
-dialyzer({no_unknown, [regex/2, match/2]}).

%% Whether a function is called as `f(x)' or as `x.f()'.
-type style() :: global | receiver.

%% What runs `matches': OTP's `re', which refuses patterns it would run
%% with another meaning than RE2's and limits backtracking, or the NIF of
%% the re2 package (https://hex.pm/packages/re2), which runs RE2 itself, in
%% time linear in the subject, for an application that depends on it.
-type regex_backend() :: re | re2.

%% A compiled regular expression.
-opaque regex() :: {regex, re, re:mp()} | {regex, re2, term()}.

%% What functions need from the evaluation: the type provider, for
%% comparing messages, and the regular expression backend.
-type context() :: #{provider := cel_expr_provider:provider(), regex := regex_backend()}.

-define(INT64_MIN, -16#8000000000000000).
-define(INT64_MAX, 16#7FFFFFFFFFFFFFFF).
-define(UINT64_MAX, 16#FFFFFFFFFFFFFFFF).
%% re's limits on backtracking, which stop a pattern from taking time
%% exponential in its subject.
-define(MATCH_LIMIT, 1000000).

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
%% takes, on a backend: `re' refuses what it would run with another
%% meaning, and `re2' what RE2 refuses.
-spec regex(binary(), regex_backend()) -> regex().
regex(Pattern, re) ->
    case unsupported_regex(Pattern) of
        false ->
            case re:compile(Pattern, [unicode, dollar_endonly]) of
                {ok, Compiled} -> {regex, re, Compiled};
                {error, {Reason, _}} -> regex_error(Pattern, Reason)
            end;
        Construct ->
            regex_error(Pattern, ["unsupported construct ", Construct])
    end;
regex(Pattern, re2) ->
    try re2:compile(Pattern) of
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

%% The first construct of a pattern that RE2 does not have, or that means
%% something else to RE2: lookaround, backreferences, atomic and possessive
%% groups, recursion, conditionals and the like. Character classes are
%% skipped, as these mean nothing special in them.
unsupported_regex(Pattern) ->
    scan_regex(Pattern, none).

%% `Prev' is whether the last token outside a class was a quantifier.
scan_regex(<<>>, _Prev) ->
    false;
scan_regex(<<$\\, C, Rest/binary>>, _Prev) ->
    case (C >= $1 andalso C =< $9) orelse lists:member(C, "gGkKZXRhHvVNC") of
        true -> <<$\\, C>>;
        false -> scan_regex(Rest, none)
    end;
scan_regex(<<$[, Rest/binary>>, _Prev) ->
    case skip_class(Rest) of
        {ok, After} -> scan_regex(After, none);
        {unsupported, Construct} -> Construct
    end;
scan_regex(<<"(?", C, _/binary>> = Bin, _Prev) when
    C =:= $=; C =:= $!; C =:= $>; C =:= $|; C =:= $R; C =:= $+; C =:= $&; C =:= $(; C >= $0, C =< $9
->
    binary:part(Bin, 0, 3);
scan_regex(<<"(?<", C, _/binary>> = Bin, _Prev) when C =:= $=; C =:= $! ->
    binary:part(Bin, 0, 4);
scan_regex(<<"(?P", C, _/binary>> = Bin, _Prev) when C =:= $>; C =:= $= ->
    binary:part(Bin, 0, 4);
scan_regex(<<"(*", _/binary>>, _Prev) ->
    <<"(*">>;
scan_regex(<<$+, _/binary>>, quantifier) ->
    <<"possessive quantifier">>;
scan_regex(<<C, Rest/binary>>, _Prev) when C =:= $*; C =:= $+; C =:= $?; C =:= $} ->
    scan_regex(Rest, quantifier);
scan_regex(<<_, Rest/binary>>, _Prev) ->
    scan_regex(Rest, none).

%% The rest of a pattern after a character class, whose first character,
%% even after a `^', may be a literal `]'.
skip_class(<<$^, $], Rest/binary>>) -> class_body(Rest);
skip_class(<<$^, Rest/binary>>) -> class_body(Rest);
skip_class(<<$], Rest/binary>>) -> class_body(Rest);
skip_class(Rest) -> class_body(Rest).

class_body(<<>>) ->
    {ok, <<>>};
class_body(<<$], Rest/binary>>) ->
    {ok, Rest};
class_body(<<$\\, C, Rest/binary>>) ->
    case lists:member(C, "hHvVNCX") of
        true -> {unsupported, <<$\\, C>>};
        false -> class_body(Rest)
    end;
class_body(<<"[:", Rest/binary>>) ->
    %% A POSIX class, such as [:alpha:].
    case binary:split(Rest, <<":]">>) of
        [_, After] -> class_body(After);
        [_] -> {ok, <<>>}
    end;
class_body(<<_, Rest/binary>>) ->
    class_body(Rest).

match(S, {regex, re, Compiled}) ->
    case re:run(S, Compiled, [{capture, none}, {match_limit, ?MATCH_LIMIT}, report_errors]) of
        match -> true;
        nomatch -> false;
        {error, _} -> cel_expr_value:error(<<"regular expression match limit exceeded">>)
    end;
match(S, {regex, re2, Compiled}) ->
    case re2:match(S, Compiled, [{capture, none}]) of
        match ->
            true;
        nomatch ->
            false;
        {error, Reason} ->
            cel_expr_value:error(
                <<"regular expression match failed: ", (atom_to_binary(Reason))/binary>>
            )
    end.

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
