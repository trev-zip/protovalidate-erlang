%% The executor of protovalidate's conformance tests: reads a
%% buf.validate.conformance.harness.TestConformanceRequest from standard
%% input and writes its TestConformanceResponse to standard output.
%%
%% The harness (protovalidate-conformance) runs it as
%% `erl -noshell -pa ... -run protovalidate_conformance main'. Patterns run
%% on the regular expression backend `CEL_EXPR_REGEX' names: `re', or `re2'
%% with the re2 package on the code path (`ERL_LIBS').
-module(protovalidate_conformance).

-export([main/0, respond/1]).

main() ->
    ok = io:setopts(standard_io, [binary, {encoding, latin1}]),
    Request = read_all(<<>>),
    ok = file:write(standard_io, respond(Request)),
    halt(0).

read_all(Acc) ->
    case file:read(standard_io, 65536) of
        {ok, Data} -> read_all(<<Acc/binary, Data/binary>>);
        eof -> Acc
    end.

%% TestConformanceRequest: fdset 2, cases 3 (map<string, Any>).
%% TestConformanceResponse: results 1 (map<string, TestResult>).
-spec respond(binary()) -> binary().
respond(Request) ->
    {ok, Fields} = cel_expr_pb_wire:fields(Request),
    FileSet = iolist_to_binary([B || {2, {bytes, B}} <- Fields]),
    Cases = [entry(E) || {3, {bytes, E}} <- Fields],
    Results =
        case protovalidate:new(FileSet, #{regex => regex_backend()}) of
            {ok, Validator} ->
                {Rs, _} = lists:mapfoldl(
                    fun(Case, Cache) -> run(Validator, Case, Cache) end, #{}, Cases
                ),
                Rs;
            {error, Error} ->
                [{Name, {unexpected_error, Error}} || {Name, _, _} <- Cases]
        end,
    iolist_to_binary([
        cel_expr_pb_wire:length_delimited(1, [
            cel_expr_pb_wire:encode(1, string, Name),
            cel_expr_pb_wire:length_delimited(2, result(Result))
        ])
     || {Name, Result} <- Results
    ]).

regex_backend() ->
    case os:getenv("CEL_EXPR_REGEX") of
        "re2" -> re2;
        _ -> re
    end.

%% A case: its name, and its message's type and encoding from the Any.
entry(Bin) ->
    {ok, Fields} = cel_expr_pb_wire:fields(Bin),
    Name = iolist_to_binary([B || {1, {bytes, B}} <- Fields]),
    {ok, Any} = cel_expr_pb_wire:fields(iolist_to_binary([B || {2, {bytes, B}} <- Fields])),
    Url = iolist_to_binary([B || {1, {bytes, B}} <- Any]),
    Value = iolist_to_binary([B || {2, {bytes, B}} <- Any]),
    {Name, lists:last(binary:split(Url, <<"/">>, [global])), Value}.

run(Validator, {Name, Type, Value}, Cache) ->
    {Compiled, Cache1} =
        case maps:find(Type, Cache) of
            {ok, C} ->
                {C, Cache};
            error ->
                C = protovalidate:compile(Validator, Type),
                {C, Cache#{Type => C}}
        end,
    Result =
        try
            case Compiled of
                {ok, Plans} ->
                    case protovalidate:validate(Plans, Value) of
                        ok -> success;
                        {error, Error} -> Error
                    end;
                {error, Error} ->
                    {compilation, Error}
            end
        catch
            Class:Reason:Stack ->
                {unexpected_error,
                    iolist_to_binary(io_lib:format("~p:~p ~p", [Class, Reason, Stack]))}
        end,
    {{Name, Result}, Cache1}.

%% TestResult: success 1, validation_error 2, compilation_error 3,
%% runtime_error 4, unexpected_error 5.
result(success) ->
    cel_expr_pb_wire:encode(1, bool, true);
result({validation, Violations}) ->
    cel_expr_pb_wire:length_delimited(2, protovalidate_violations:encode(Violations));
result({compilation, Message}) ->
    cel_expr_pb_wire:encode(3, string, Message);
result({runtime, Message}) ->
    cel_expr_pb_wire:encode(4, string, Message);
result({unexpected_error, Message}) ->
    cel_expr_pb_wire:encode(5, string, Message).
