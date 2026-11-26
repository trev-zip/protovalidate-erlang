# protovalidate-erlang

[![check](https://trev.zip/llc/protovalidate-erlang/actions/workflows/check.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=check&labelColor=%23313244)](https://trev.zip/llc/protovalidate-erlang/actions?workflow=check.yaml)
[![vulnerable](https://trev.zip/llc/protovalidate-erlang/actions/workflows/vulnerable.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=vulnerable&labelColor=%23313244)](https://trev.zip/llc/protovalidate-erlang/actions?workflow=vulnerable.yaml)
[![nixpkgs](https://shields.trev.zip/endpoint?url=https%3A%2F%2Fnix-shield.trev.zip%2Fbadge%3Furl%3Dhttps%253A%252F%252Ftrev.zip%252Fllc%252Fprotovalidate-erlang%252Fraw%252Fbranch%252Fmain%252Fflake.lock%26input%3Dnixpkgs&logoColor=%23bac2de&labelColor=%23313244&color=%235277C3)](https://nixos.org/)

protovalidate and CEL for Erlang, Elixir and Gleam

> [!WARNING]
> very early work in progress: `cel_expr` parses and evaluates expressions, with protobuf messages and the strings extension, but has no type checker or other extension libraries yet, and `protovalidate` does nothing yet

| package                          | description                                                                                                                |
| -------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| [`cel_expr`](cel_expr)           | the [Common Expression Language](https://cel.dev): parser, type checker, evaluator and standard library, usable on its own |
| [`protovalidate`](protovalidate) | [protovalidate](https://protovalidate.com): validates protobuf messages against their `buf.validate` rules, on `cel_expr`  |

[TrevRPC](https://trev.zip/llc/TrevRPC)'s Erlang runtime uses `protovalidate` for request validation, through an adapter that lives in TrevRPC.

## design

- **runtime rules**: `protovalidate` reads the rules from message descriptors at runtime, as protovalidate-go, -java and -python do, rather than generating code. it compiles a message type's rules once, the first time it sees the type, and reuses the result for every message of that type
- **encoded messages**: messages are read from their encoding, described by a `FileDescriptorSet`, so any protobuf library's messages can be validated: TrevRPC hands validators each request's bytes. a message's fields are indexed in one pass and decoded only when a rule reads them. violations are the maps [gpb](https://github.com/tomas-abrahamsson/gpb) decodes `buf.validate.Violation` into, which TrevRPC's runtime reads
- **regular expressions**: `matches()` runs on OTP's `re` by default. CEL specifies RE2 syntax, so patterns `re` can't run with the same meaning are refused when they compile. an application can opt in to the [re2](https://hex.pm/packages/re2) NIF instead, for exact RE2 semantics and linear-time matching
- **conformance**: `cel_expr` is tested against [cel-spec](https://github.com/google/cel-spec)'s conformance tests, and `protovalidate` against [protovalidate](https://github.com/bufbuild/protovalidate)'s conformance suite. the parser is also tested against cel-go's parser tests, which `cel_expr/test/cel_go_parser_cases.eterm` holds under cel-go's Apache-2.0 license
- **Elixir and Gleam**: both can call the Erlang API directly. thin idiomatic wrappers come later

## contributing

see [CONTRIBUTING.md](CONTRIBUTING.md) for requirements and getting started
