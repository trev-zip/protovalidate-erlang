%% @doc Native checks of standard rules, as protovalidate-go has for the
%% common ones: a predicate of a value that holds only if every expression
%% of a rule would pass it, so that validation can skip them.
%%
%% A predicate is sound rather than complete: when it does not hold, the
%% rule's expressions run and report the violation, if there is one, as
%% they would have. So a predicate holds only for values of the type it
%% expects, compares numbers only when they are plain numbers (not NaN or
%% an infinity), and holds for no value at all where the rules make that
%% simpler, as for an exclusive range (`gt' above `lt').
-module(protovalidate_native).

-export([native/6, predicate/5]).

-export_type([native/0, predicate/0]).

%% A program's native check: `pass' if its expression would pass the
%% value, `fail' if it would fail it with the rule's message, and
%% `unknown' when the expression must run to tell, or to say why.
-type native() :: fun((cel_expr_value:value()) -> pass | fail | unknown).

-type predicate() :: fun((cel_expr_value:value()) -> boolean()).

-define(NUMERIC, [
    <<"int32">>,
    <<"int64">>,
    <<"uint32">>,
    <<"uint64">>,
    <<"sint32">>,
    <<"sint64">>,
    <<"fixed32">>,
    <<"fixed64">>,
    <<"sfixed32">>,
    <<"sfixed64">>,
    <<"float">>,
    <<"double">>
]).

%% @doc The native check of the program `Id' of the rule `Rule' (see
%% {@link predicate/5}), or `undefined' if it has none. The formats'
%% checks, and `email''s and `uuid''s, are exact: they call what the
%% expressions call, so they tell failures too. The others are the
%% predicates, which tell passes only.
-spec native(
    binary(),
    binary(),
    cel_expr_value:value(),
    fun((binary()) -> cel_expr_value:value() | undefined),
    cel_expr_stdlib:regex_backend(),
    binary()
) -> native() | undefined.
native(<<"string">>, Rule, true, Get, Regex, Id) when is_binary(Id) ->
    case exact(Rule, Id) of
        undefined -> sound(predicate(<<"string">>, Rule, true, Get, Regex));
        Exact -> Exact
    end;
native(Set, Rule, Value, Get, Regex, _Id) ->
    sound(predicate(Set, Rule, Value, Get, Regex)).

sound(undefined) ->
    undefined;
sound(Predicate) ->
    fun(V) ->
        case Predicate(V) of
            true -> pass;
            false -> unknown
        end
    end.

%% A format's expressions: `string.RULE', which passes an empty value or a
%% valid one, and `string.RULE_empty', which fails an empty value.
exact(Rule, Id) ->
    Main = <<"string.", Rule/binary>>,
    Empty = <<Main/binary, "_empty">>,
    case is_format(Rule) of
        undefined ->
            undefined;
        Is when Id =:= Main, Rule =:= <<"uri_ref">> ->
            verdict(Is);
        Is when Id =:= Main ->
            verdict(fun(V) -> V =:= <<>> orelse Is(V) end);
        _Is when Id =:= Empty ->
            verdict(fun(V) -> V =/= <<>> end);
        _Is ->
            undefined
    end.

verdict(Pass) ->
    fun
        (V) when is_binary(V) ->
            case Pass(V) of
                true -> pass;
                false -> fail
            end;
        (_) ->
            unknown
    end.

is_format(<<"email">>) -> fun protovalidate_net:is_email/1;
is_format(<<"uuid">>) -> fun is_uuid/1;
is_format(<<"uri_ref">>) -> fun protovalidate_uri:is_uri_ref/1;
is_format(Rule) -> format(Rule).

%% @doc The predicate of the rule `Rule' of the type-specific rules
%% `Set' (a member of FieldRules' `type' oneof, such as `string'), whose
%% value is `Value', with `Get' giving the other rules of the set (or
%% `undefined' for those not set), and patterns run on `Regex', or
%% `undefined' if it has none.
-spec predicate(
    binary(),
    binary(),
    cel_expr_value:value(),
    fun((binary()) -> cel_expr_value:value() | undefined),
    cel_expr_stdlib:regex_backend()
) -> predicate() | undefined.
predicate(Set, Rule, Value, Get, Regex) ->
    case lists:member(Set, ?NUMERIC) of
        true -> numeric(Rule, Value, Get);
        false when Set =:= <<"string">> -> string(Rule, Value, Regex);
        false -> rule(Set, Rule, Value)
    end.

%%% Strings' patterns and formats

string(<<"pattern">>, Pattern, Regex) when is_binary(Pattern) ->
    %% A pattern that does not compile fails the expressions as they run,
    %% as does a match that the backend gives up on.
    try cel_expr_stdlib:regex(Pattern, Regex) of
        Compiled ->
            fun(V) ->
                try
                    is_binary(V) andalso cel_expr_stdlib:matches(V, Compiled)
                catch
                    throw:{cel_expr_error, _} -> false
                end
            end
    catch
        throw:{cel_expr_error, _} -> undefined
    end;
string(<<"uri_ref">>, true, _Regex) ->
    %% Its expressions take an empty value as a reference.
    fun(V) -> is_binary(V) andalso protovalidate_uri:is_uri_ref(V) end;
string(Rule, true, _Regex) ->
    %% The formats' expressions fail an empty value too.
    case format(Rule) of
        undefined -> rule(<<"string">>, Rule, true);
        Is -> fun(V) -> is_binary(V) andalso V =/= <<>> andalso Is(V) end
    end;
string(Rule, Value, _Regex) ->
    rule(<<"string">>, Rule, Value).

format(<<"hostname">>) ->
    fun protovalidate_net:is_hostname/1;
format(<<"ip">>) ->
    fun(S) -> protovalidate_net:is_ip(S, 0) end;
format(<<"ipv4">>) ->
    fun(S) -> protovalidate_net:is_ip(S, 4) end;
format(<<"ipv6">>) ->
    fun(S) -> protovalidate_net:is_ip(S, 6) end;
format(<<"uri">>) ->
    fun protovalidate_uri:is_uri/1;
format(<<"address">>) ->
    fun(S) -> protovalidate_net:is_hostname(S) orelse protovalidate_net:is_ip(S, 0) end;
format(<<"ip_with_prefixlen">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 0, false) end;
format(<<"ipv4_with_prefixlen">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 4, false) end;
format(<<"ipv6_with_prefixlen">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 6, false) end;
format(<<"ip_prefix">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 0, true) end;
format(<<"ipv4_prefix">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 4, true) end;
format(<<"ipv6_prefix">>) ->
    fun(S) -> protovalidate_net:is_ip_prefix(S, 6, true) end;
format(<<"host_and_port">>) ->
    fun(S) -> protovalidate_net:is_host_and_port(S, true) end;
format(<<"tuuid">>) ->
    fun is_tuuid/1;
format(<<"ulid">>) ->
    fun is_ulid/1;
format(<<"protobuf_fqn">>) ->
    fun is_fqn/1;
format(<<"protobuf_dot_fqn">>) ->
    fun is_dot_fqn/1;
format(_) ->
    undefined.

%%% Numbers

numeric(Bound, _Value, Get) when
    Bound =:= <<"gt">>; Bound =:= <<"gte">>; Bound =:= <<"lt">>; Bound =:= <<"lte">>
->
    %% Each bound's expressions pass a value within every bound set.
    Bounds = [
        {Op, num(B)}
     || {Op, Name} <- [{gt, <<"gt">>}, {gte, <<"gte">>}, {lt, <<"lt">>}, {lte, <<"lte">>}],
        B <- [Get(Name)],
        B =/= undefined
    ],
    case lists:keymember(error, 2, Bounds) of
        true -> undefined;
        false -> bounds(Bounds)
    end;
numeric(<<"const">>, Value, _Get) ->
    case num(Value) of
        error -> undefined;
        Const -> fun(V) -> num(V) == Const end
    end;
numeric(<<"in">>, Values, _Get) ->
    with_nums(Values, fun(Nums) ->
        fun(V) ->
            case num(V) of
                error -> false;
                N -> lists:any(fun(X) -> X == N end, Nums)
            end
        end
    end);
numeric(<<"not_in">>, Values, _Get) ->
    with_nums(Values, fun(Nums) ->
        fun(V) ->
            case num(V) of
                error -> false;
                N -> not lists:any(fun(X) -> X == N end, Nums)
            end
        end
    end);
numeric(<<"finite">>, true, _Get) ->
    %% NaN and the infinities are atoms.
    fun(V) -> is_float(V) end;
numeric(_Rule, _Value, _Get) ->
    undefined.

bounds([{gte, Min}]) ->
    fun(V) -> is_plain(V) andalso num(V) >= Min end;
bounds([{gt, Min}]) ->
    fun(V) -> is_plain(V) andalso num(V) > Min end;
bounds([{lte, Max}]) ->
    fun(V) -> is_plain(V) andalso num(V) =< Max end;
bounds([{lt, Max}]) ->
    fun(V) -> is_plain(V) andalso num(V) < Max end;
bounds(Bounds) ->
    fun(V) ->
        case num(V) of
            error -> false;
            N -> lists:all(fun(B) -> within(N, B) end, Bounds)
        end
    end.

within(N, {gt, B}) -> N > B;
within(N, {gte, B}) -> N >= B;
within(N, {lt, B}) -> N < B;
within(N, {lte, B}) -> N =< B.

with_nums(Values, Fun) when is_list(Values) ->
    Nums = [num(V) || V <- Values],
    case lists:member(error, Nums) of
        true -> undefined;
        false -> Fun(Nums)
    end;
with_nums(_Values, _Fun) ->
    undefined.

%% A plain number's value: an int's, a uint's or a finite double's.
num(N) when is_integer(N); is_float(N) -> N;
num({uint, N}) when is_integer(N) -> N;
num(_) -> error.

is_plain(V) -> num(V) =/= error.

%%% Strings, bytes, enums, repeated and map fields

rule(<<"string">>, <<"len">>, {uint, N}) ->
    fun(V) -> is_binary(V) andalso code_points(V) =:= N end;
rule(<<"string">>, <<"min_len">>, {uint, N}) ->
    %% A code point takes at most four bytes.
    fun(V) -> is_binary(V) andalso (byte_size(V) >= 4 * N orelse code_points(V) >= N) end;
rule(<<"string">>, <<"max_len">>, {uint, N}) ->
    fun(V) -> is_binary(V) andalso (byte_size(V) =< N orelse code_points(V) =< N) end;
rule(<<"string">>, <<"len_bytes">>, {uint, N}) ->
    fun(V) -> is_binary(V) andalso byte_size(V) =:= N end;
rule(<<"string">>, <<"min_bytes">>, {uint, N}) ->
    fun(V) -> is_binary(V) andalso byte_size(V) >= N end;
rule(<<"string">>, <<"max_bytes">>, {uint, N}) ->
    fun(V) -> is_binary(V) andalso byte_size(V) =< N end;
rule(<<"string">>, <<"const">>, Const) when is_binary(Const) ->
    fun(V) -> V =:= Const end;
rule(<<"string">>, <<"in">>, Values) when is_list(Values) ->
    fun(V) -> is_binary(V) andalso lists:member(V, Values) end;
rule(<<"string">>, <<"not_in">>, Values) when is_list(Values) ->
    fun(V) -> is_binary(V) andalso not lists:member(V, Values) end;
rule(<<"string">>, <<"prefix">>, Prefix) when is_binary(Prefix) ->
    fun(V) -> is_binary(V) andalso has_prefix(V, Prefix) end;
rule(<<"string">>, <<"suffix">>, Suffix) when is_binary(Suffix) ->
    fun(V) -> is_binary(V) andalso has_suffix(V, Suffix) end;
rule(<<"string">>, <<"contains">>, Part) when is_binary(Part) ->
    fun(V) -> is_binary(V) andalso contains(V, Part) end;
rule(<<"string">>, <<"not_contains">>, Part) when is_binary(Part), Part =/= <<>> ->
    fun(V) -> is_binary(V) andalso binary:match(V, Part) =:= nomatch end;
rule(<<"string">>, <<"email">>, true) ->
    %% Its expressions fail an empty value too.
    fun(V) -> is_binary(V) andalso V =/= <<>> andalso protovalidate_net:is_email(V) end;
rule(<<"string">>, <<"uuid">>, true) ->
    fun(V) -> is_binary(V) andalso is_uuid(V) end;
rule(<<"bytes">>, <<"len">>, {uint, N}) ->
    fun
        ({bytes, B}) -> byte_size(B) =:= N;
        (_) -> false
    end;
rule(<<"bytes">>, <<"min_len">>, {uint, N}) ->
    fun
        ({bytes, B}) -> byte_size(B) >= N;
        (_) -> false
    end;
rule(<<"bytes">>, <<"max_len">>, {uint, N}) ->
    fun
        ({bytes, B}) -> byte_size(B) =< N;
        (_) -> false
    end;
rule(<<"bytes">>, <<"const">>, {bytes, _} = Const) ->
    fun(V) -> V =:= Const end;
rule(<<"bytes">>, <<"in">>, Values) when is_list(Values) ->
    fun(V) -> lists:member(V, Values) end;
rule(<<"bytes">>, <<"not_in">>, Values) when is_list(Values) ->
    fun
        ({bytes, _} = V) -> not lists:member(V, Values);
        (_) -> false
    end;
rule(<<"enum">>, <<"const">>, Const) when is_integer(Const) ->
    fun(V) -> V =:= Const end;
rule(<<"enum">>, <<"in">>, Values) when is_list(Values) ->
    fun(V) -> is_integer(V) andalso lists:member(V, Values) end;
rule(<<"enum">>, <<"not_in">>, Values) when is_list(Values) ->
    fun(V) -> is_integer(V) andalso not lists:member(V, Values) end;
rule(<<"repeated">>, <<"min_items">>, {uint, N}) ->
    fun(V) -> is_list(V) andalso length(V) >= N end;
rule(<<"repeated">>, <<"max_items">>, {uint, N}) ->
    fun(V) -> is_list(V) andalso length(V) =< N end;
rule(<<"repeated">>, <<"unique">>, true) ->
    %% Scalars CEL takes as equal are equal (==) in Erlang too, as messages
    %% with different encodings need not be.
    fun(V) ->
        is_list(V) andalso lists:all(fun is_scalar/1, V) andalso
            length(lists:usort(V)) =:= length(V)
    end;
rule(<<"map">>, <<"min_pairs">>, {uint, N}) ->
    fun(V) -> is_map(V) andalso map_size(V) >= N end;
rule(<<"map">>, <<"max_pairs">>, {uint, N}) ->
    fun(V) -> is_map(V) andalso map_size(V) =< N end;
rule(_Set, _Rule, _Value) ->
    undefined.

is_scalar(V) when is_binary(V); is_number(V); is_boolean(V) -> true;
is_scalar({uint, _}) -> true;
is_scalar({bytes, _}) -> true;
is_scalar(_) -> false.

%% Code points as `size()' counts them: the bytes that do not continue one.
code_points(S) -> code_points(S, 0).

code_points(<<>>, N) -> N;
code_points(<<2#10:2, _:6, Rest/binary>>, N) -> code_points(Rest, N);
code_points(<<_, Rest/binary>>, N) -> code_points(Rest, N + 1).

has_prefix(S, Prefix) ->
    Size = byte_size(Prefix),
    case S of
        <<Prefix:Size/binary, _/binary>> -> true;
        _ -> false
    end.

has_suffix(S, Suffix) ->
    Size = byte_size(Suffix),
    Skip = byte_size(S) - Size,
    Skip >= 0 andalso binary:part(S, Skip, Size) =:= Suffix.

contains(_S, <<>>) -> true;
contains(S, Part) -> binary:match(S, Part) =/= nomatch.

%% `^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
is_uuid(<<A:8/binary, $-, B:4/binary, $-, C:4/binary, $-, D:4/binary, $-, E:12/binary>>) ->
    lists:all(fun is_hex/1, [A, B, C, D, E]);
is_uuid(_) ->
    false.

is_hex(<<>>) ->
    true;
is_hex(<<C, Rest/binary>>) when C >= $0, C =< $9; C >= $a, C =< $f; C >= $A, C =< $F ->
    is_hex(Rest);
is_hex(_) ->
    false.

%% `^[0-9a-fA-F]{32}$'
is_tuuid(S) -> byte_size(S) =:= 32 andalso is_hex(S).

%% `^[0-7][0-9A-HJKMNP-TV-Za-hjkmnp-tv-z]{25}$'
is_ulid(<<First, Rest:25/binary>>) when First >= $0, First =< $7 ->
    is_crockford(Rest);
is_ulid(_) ->
    false.

is_crockford(<<>>) ->
    true;
is_crockford(<<C, _/binary>>) when C =:= $I; C =:= $L; C =:= $O; C =:= $U -> false;
is_crockford(<<C, _/binary>>) when C =:= $i; C =:= $l; C =:= $o; C =:= $u -> false;
is_crockford(<<C, Rest/binary>>) when C >= $0, C =< $9; C >= $A, C =< $Z; C >= $a, C =< $z ->
    is_crockford(Rest);
is_crockford(_) ->
    false.

%% `^[A-Za-z_][A-Za-z_0-9]*(\\.[A-Za-z_][A-Za-z_0-9]*)*$'
is_fqn(S) -> lists:all(fun is_ident/1, binary:split(S, <<".">>, [global])).

%% `^\\.[A-Za-z_][A-Za-z_0-9]*(\\.[A-Za-z_][A-Za-z_0-9]*)*$'
is_dot_fqn(<<$., S/binary>>) -> is_fqn(S);
is_dot_fqn(_) -> false.

is_ident(<<C, Rest/binary>>) when C >= $A, C =< $Z; C >= $a, C =< $z; C =:= $_ ->
    is_ident_rest(Rest);
is_ident(_) ->
    false.

is_ident_rest(<<>>) ->
    true;
is_ident_rest(<<C, Rest/binary>>) when
    C >= $A, C =< $Z; C >= $a, C =< $z; C >= $0, C =< $9; C =:= $_
->
    is_ident_rest(Rest);
is_ident_rest(_) ->
    false.
