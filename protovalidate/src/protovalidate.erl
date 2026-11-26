%% @doc protovalidate (https://protovalidate.com) for Erlang, Elixir and
%% Gleam: checks protobuf messages, as the maps gpb decodes them into,
%% against the `buf.validate' rules of their descriptors, and reports the
%% rules they break as `buf.validate.Violation' maps.
%%
%% Not implemented yet; see the README for the plan.
-module(protovalidate).
