#!/usr/bin/env bash
# Runs the tests, as the elixir check does. ERL_LIBS must hold
# cel_expr and protovalidate; without it, they are built with rebar3.
set -euo pipefail

cd "$(dirname "$0")"
if [ -z "${ERL_LIBS:-}" ]; then
	(cd ../protovalidate && rebar3 compile >&2)
	ERL_LIBS=$(cd ../protovalidate/_build/default/lib && pwd):$(cd ../protovalidate/_build/default/checkouts && pwd)
	export ERL_LIBS
fi
mix test
