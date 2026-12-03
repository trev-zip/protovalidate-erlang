%% @doc The Erlang side of the benchmarks (see bench/README.md):
%% protovalidate on the messages the Go side writes (`bench cases DIR'),
%% and cel_expr on the expressions of `DIR/cel.tsv', timed as the Go side
%% times protovalidate-go and cel-go, with its results in the same form.
%%
%% ```
%% erl -noshell -pa ... -run protovalidate_bench main -extra [-quick] [-filter RE] [-regex re2] [-profile TYPE] DIR
%% '''
%%
%% `-profile' runs the benchmarks under `tprof' instead of timing them,
%% and writes where their time (`call_time'), calls (`call_count') or
%% allocations (`call_memory') go.
-module(protovalidate_bench).

-export([main/0]).

-define(USAGE,
    "usage: protovalidate_bench [-quick] [-filter RE] [-regex re|re2] "
    "[-profile call_time|call_count|call_memory] DIR"
).

%% The variables cel.tsv's expressions are compiled and evaluated with.
-define(CEL_VARIABLES, #{
    <<"name">> => string,
    <<"email">> => string,
    <<"age">> => int,
    <<"score">> => double,
    <<"tags">> => {list, string},
    <<"scores">> => {map, string, int}
}).
-define(CEL_ACTIVATION, #{
    <<"name">> => <<"alice-example">>,
    <<"email">> => <<"alice@example.com">>,
    <<"age">> => 42,
    <<"score">> => 87.5,
    <<"tags">> => [<<"a">>, <<"b">>, <<"c">>, <<"d">>, <<"e">>],
    <<"scores">> => #{<<"math">> => 90, <<"art">> => 75, <<"history">> => 82}
}).

%% Each sample runs for SAMPLE nanoseconds, SAMPLES times.
-define(SAMPLING, {20_000_000, 25}).
-define(QUICK_SAMPLING, {1_000_000, 3}).

%% @doc Runs the benchmarks with the arguments after `-extra'.
-spec main() -> no_return().
main() ->
    Args = init:get_plain_arguments(),
    Defaults = #{quick => false, filter => "", regex => re, profile => none},
    try
        run(options(Args, Defaults)),
        halt(0)
    catch
        throw:{?MODULE, Message} ->
            io:format(standard_error, "bench: ~ts~n", [Message]),
            halt(1);
        Class:Reason:Stacktrace ->
            io:format(standard_error, "bench: ~ts~n", [
                erl_error:format_exception(Class, Reason, Stacktrace)
            ]),
            halt(1)
    end.

options(["-quick" | Rest], Options) ->
    options(Rest, Options#{quick := true});
options(["-filter", Filter | Rest], Options) ->
    options(Rest, Options#{filter := Filter});
options(["-regex", Regex | Rest], Options) when Regex =:= "re"; Regex =:= "re2" ->
    options(Rest, Options#{regex := list_to_atom(Regex)});
options(["-profile", Type | Rest], Options) when
    Type =:= "call_time"; Type =:= "call_count"; Type =:= "call_memory"
->
    options(Rest, Options#{profile := list_to_atom(Type)});
options([Dir], Options) ->
    Options#{dir => Dir};
options(_, _) ->
    fail(?USAGE).

run(#{dir := Dir, quick := Quick, filter := Filter, regex := Regex, profile := Profile}) ->
    Filter1 =
        case re:compile(Filter) of
            {ok, Compiled} -> Compiled;
            {error, _} -> fail(["invalid filter: ", Filter])
        end,
    Ctx = #{
        filter => Filter1,
        sampling =>
            case Quick of
                true -> ?QUICK_SAMPLING;
                false -> ?SAMPLING
            end,
        impl =>
            case Regex of
                re -> <<"erlang">>;
                re2 -> <<"erlang-re2">>
            end,
        profile => Profile
    },
    protovalidate(Dir, Regex, Ctx),
    cel(Dir, Regex, Ctx).

%%% protovalidate

%% Making a validator, compiling each message type's rules, and validating
%% each case from its encoding.
protovalidate(Dir, Regex, Ctx) ->
    Descriptors = read(Dir, "descriptors.binpb"),
    Options = #{regex => Regex},
    Validator = fun() ->
        case protovalidate:new(Descriptors, Options) of
            {ok, V} -> V;
            {error, Error} -> fail(Error)
        end
    end,
    Compile = fun(Type) ->
        case protovalidate:compile(Validator(), Type) of
            {ok, C} -> C;
            {error, Error} -> fail([Type, ": ", Error])
        end
    end,
    bench(
        <<"new">>, <<"ok">>, fun() -> fun() -> protovalidate:new(Descriptors, Options) end end, Ctx
    ),
    lists:foldl(
        fun(Line, Compiled) -> validate(Dir, Line, Validator, Compile, Compiled, Ctx) end,
        #{},
        lines(Dir, "cases.tsv")
    ),
    ok.

validate(Dir, Line, Validator, Compile, Compiled, Ctx) ->
    [Name, Type, Validity] =
        case binary:split(Line, <<"\t">>, [global]) of
            [_, _, _] = Fields -> Fields;
            _ -> fail(["cases.tsv: malformed line ", Line])
        end,
    is_map_key(Type, Compiled) orelse
        bench(
            <<"compile/", Type/binary>>,
            <<"ok">>,
            fun() ->
                V = Validator(),
                fun() -> protovalidate:compile(V, Type) end
            end,
            Ctx
        ),
    Encoded = read(Dir, [Name, ".binpb"]),
    Check =
        case protovalidate:validate(Compile(Type), Encoded) of
            ok ->
                <<"ok">>;
            {error, {validation, Violations}} ->
                <<"violations=", (integer_to_binary(length(Violations)))/binary>>;
            {error, {_, Error}} ->
                fail([Name, ": ", Error])
        end,
    (Check =:= <<"ok">>) =:= (Validity =:= <<"valid">>) orelse
        fail([Name, ": expected it to be ", Validity, ", got ", Check]),
    bench(
        <<"validate/", Name/binary>>,
        Check,
        fun() ->
            C = Compile(Type),
            fun() -> protovalidate:validate(C, Encoded) end
        end,
        Ctx
    ),
    Compiled#{Type => true}.

%%% cel_expr

%% Compiling (parsing, checking and planning) and evaluating cel.tsv's
%% expressions.
cel(Dir, Regex, Ctx) ->
    Env = #{variables => ?CEL_VARIABLES, regex => Regex},
    Activation = ?CEL_ACTIVATION,
    lists:foreach(
        fun(Line) ->
            [Name, Expression] =
                case binary:split(Line, <<"\t">>) of
                    [_, _] = Fields -> Fields;
                    _ -> fail(["cel.tsv: malformed line ", Line])
                end,
            Program =
                case cel_expr:compile(Expression, Env) of
                    {ok, P} -> P;
                    {error, [#{message := CompileError} | _]} -> fail([Name, ": ", CompileError])
                end,
            Check =
                case cel_expr:eval(Program, Activation) of
                    {ok, Result} -> cel_check(Result);
                    {error, Error} -> fail([Name, ": ", Error])
                end,
            bench(
                <<"cel_compile/", Name/binary>>,
                <<"ok">>,
                fun() -> fun() -> cel_expr:compile(Expression, Env) end end,
                Ctx
            ),
            bench(
                <<"cel_eval/", Name/binary>>,
                Check,
                fun() -> fun() -> cel_expr:eval(Program, Activation) end end,
                Ctx
            )
        end,
        lines(Dir, "cel.tsv")
    ).

%% A result as the Go side writes it, as Go formats it, and strings quoted.
cel_check(Result) when is_boolean(Result) -> atom_to_binary(Result);
cel_check(Result) when is_integer(Result) -> integer_to_binary(Result);
cel_check(Result) when is_binary(Result) -> <<$", Result/binary, $">>;
cel_check(Result) -> iolist_to_binary(io_lib:format("~p", [Result])).

%%% Measurement

%% Times the function `Setup' gives as the benchmark `Name', which checks
%% `Check', and writes the result, or profiles it.
bench(Name, Check, Setup, #{filter := Filter, impl := Impl} = Ctx) ->
    case re:run(Name, Filter, [{capture, none}]) of
        match ->
            io:format(standard_error, "~ts (~ts)~n", [Name, Impl]),
            case Ctx of
                #{profile := none, sampling := Sampling} ->
                    {Median, Fastest} = isolated(fun() -> measure(Setup(), Sampling) end),
                    io:format("~ts\t~ts\t~.1f\t~.1f\t~ts~n", [Name, Impl, Median, Fastest, Check]);
                #{profile := Type, sampling := {Sample, _}} ->
                    io:format("~n## ~ts~n~n", [Name]),
                    isolated(fun() -> profile(Setup(), Type, Sample) end)
            end;
        nomatch ->
            ok
    end.

%% Runs `Fun' in a process of its own, with a heap of its own. What it
%% benchmarks is made in that process rather than copied into it: copying
%% a term loses the sharing in it, which compiled rules have a lot of.
isolated(Fun) ->
    {Pid, Ref} = spawn_monitor(fun() -> exit({?MODULE, Fun()}) end),
    receive
        {'DOWN', Ref, process, Pid, {?MODULE, Result}} -> Result;
        {'DOWN', Ref, process, Pid, Reason} -> fail(io_lib:format("~p", [Reason]))
    end.

%% The median and fastest of a sampling's times per call of `Fun', in
%% nanoseconds, with each sample calling it as many times as fill its time.
measure(Fun, {Sample, Samples}) ->
    Iterations = iterations(Fun, Sample, 1),
    Sorted = lists:sort([time(Fun, Iterations) / Iterations || _ <- lists:seq(1, Samples)]),
    N = length(Sorted),
    Median =
        case N rem 2 of
            1 -> lists:nth(N div 2 + 1, Sorted);
            0 -> (lists:nth(N div 2, Sorted) + lists:nth(N div 2 + 1, Sorted)) / 2
        end,
    {Median, hd(Sorted)}.

%% How many calls of `Fun' take `Sample' nanoseconds.
iterations(Fun, Sample, Iterations) ->
    case time(Fun, Iterations) of
        Elapsed when Elapsed >= Sample div 4 -> max(1, Iterations * Sample div Elapsed);
        _ -> iterations(Fun, Sample, Iterations * 2)
    end.

time(Fun, Iterations) ->
    Start = erlang:monotonic_time(nanosecond),
    loop(Fun, Iterations),
    erlang:monotonic_time(nanosecond) - Start.

loop(_Fun, 0) ->
    ok;
loop(Fun, N) ->
    _ = Fun(),
    loop(Fun, N - 1).

%% Profiles as many calls of `Fun' as take ten samples' time unprofiled,
%% writing the report.
profile(Fun, Type, Sample) ->
    Iterations = iterations(Fun, Sample * 10, 1),
    io:format("~b calls~n~n", [Iterations]),
    _ = tprof:profile(fun() -> loop(Fun, Iterations) end, #{type => Type, report => total}),
    ok.

%%% Files

read(Dir, Name) ->
    case file:read_file(filename:join(Dir, iolist_to_binary(Name))) of
        {ok, Data} -> Data;
        {error, Reason} -> fail([Name, ": ", file:format_error(Reason)])
    end.

%% A file's lines, but for empty ones and comments.
lines(Dir, Name) ->
    [
        L
     || L <- binary:split(read(Dir, Name), <<"\n">>, [global]), L =/= <<>>, binary:first(L) =/= $#
    ].

-spec fail(iodata()) -> no_return().
fail(Message) ->
    throw({?MODULE, unicode:characters_to_binary(Message)}).
