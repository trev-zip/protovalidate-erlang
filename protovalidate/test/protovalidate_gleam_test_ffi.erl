%% What the Gleam tests need from Erlang: running them.
-module(protovalidate_gleam_test_ffi).

-export([run_tests/0]).

%% Runs the tests in protovalidate_test, with eunit's timeouts scaled as
%% gleeunit scales them, and halts with their result.
run_tests() ->
    case eunit:test(protovalidate_test, [verbose, {scale_timeouts, 10}]) of
        ok -> erlang:halt(0);
        error -> erlang:halt(1)
    end.
