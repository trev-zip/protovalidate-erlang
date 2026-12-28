# protovalidate-erlang

[![check](https://trev.zip/llc/protovalidate-erlang/actions/workflows/check.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=check&labelColor=%23313244)](https://trev.zip/llc/protovalidate-erlang/actions?workflow=check.yaml)
[![vulnerable](https://trev.zip/llc/protovalidate-erlang/actions/workflows/vulnerable.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=vulnerable&labelColor=%23313244)](https://trev.zip/llc/protovalidate-erlang/actions?workflow=vulnerable.yaml)
[![nixpkgs](https://shields.trev.zip/endpoint?url=https%3A%2F%2Fnix-shield.trev.zip%2Fbadge%3Furl%3Dhttps%253A%252F%252Ftrev.zip%252Fllc%252Fprotovalidate-erlang%252Fraw%252Fbranch%252Fmain%252Fflake.lock%26input%3Dnixpkgs&logoColor=%23bac2de&labelColor=%23313244&color=%235277C3)](https://nixos.org/)
[![cel_expr](https://shields.trev.zip/hexpm/v/cel_expr?logo=erlang&logoColor=%23bac2de&label=cel_expr&labelColor=%23313244&color=%23A90533)](https://hex.pm/packages/cel_expr)
[![protovalidate](https://shields.trev.zip/hexpm/v/protovalidate?logo=erlang&logoColor=%23bac2de&label=protovalidate&labelColor=%23313244&color=%23A90533)](https://hex.pm/packages/protovalidate)

protovalidate and CEL for Erlang, Elixir and Gleam. `protovalidate` passes protovalidate's conformance suite; `cel_expr` passes CEL's conformance tests, type-checked, for the core language, protobuf messages, optional types and cel-go's extension libraries (bindings, encoders, lists, math, network, protos, regex, sets, strings and two-variable comprehensions), apart from type deductions newer than cel-go's

> [!NOTE]
> pre-1.0: the API may change between minor versions

| package                          | description                                                                                                                                        |
| -------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`cel_expr`](cel_expr)           | the [Common Expression Language](https://cel.dev): parser, type checker, evaluator and standard library, with protobuf messages, usable on its own |
| [`protovalidate`](protovalidate) | [protovalidate](https://protovalidate.com): validates protobuf messages against their `buf.validate` rules, on `cel_expr`                          |

[TrevRPC](https://trev.zip/llc/TrevRPC)'s Erlang runtime uses `protovalidate` for request validation, through an adapter that lives in TrevRPC.

```erlang
{ok, Validator} = protovalidate:new(DescriptorSet),
{ok, Compiled} = protovalidate:compile(Validator, <<"example.v1.User">>),
ok = protovalidate:validate(Compiled, Encoded),
{error, {validation, [#{rule_id := <<"string.min_len">>} | _]}} = protovalidate:validate(Compiled, Invalid).
```

## design

- **runtime rules**: `protovalidate` reads the rules from message descriptors at runtime, as protovalidate-go, -java and -python do, rather than generating code. it compiles a message type's rules once, the first time it sees the type, and reuses the result for every message of that type
- **encoded messages**: messages are read from their encoding, described by a `FileDescriptorSet`, so any protobuf library's messages can be validated: TrevRPC hands validators each request's bytes. a message's fields are indexed in one pass and decoded only when a rule reads them. violations are the maps [gpb](https://github.com/tomas-abrahamsson/gpb) decodes `buf.validate.Violation` into, which TrevRPC's runtime reads
- **regular expressions**: `matches()` and the regex extension run on OTP's `re` by default, with a limit on backtracking. CEL specifies RE2 syntax, which is rewritten for `re` where PCRE reads it otherwise (`\s`, `{,n}`, octal escapes and the like), and patterns `re` can't run with the same meaning (lookaround, backreferences, possessive quantifiers, PCRE's own escapes and the like) are refused. for exact RE2 semantics and linear-time matching, which matter when `string.pattern` rules match what a peer sends, `regex => re2` runs them on the [re2](https://hex.pm/packages/re2) NIF, which an application opts into by depending on it: neither package does
- **conformance**: `cel_expr` is tested against CEL's conformance tests ([cel-conformance](https://github.com/cel-expr/cel-conformance)), where the type deduction tests added after the commit cel-go tests against must fail until cel-go catches up ([#28](https://trev.zip/llc/protovalidate-erlang/issues/28); `cel_expr/test/cel_expr_conformance_failures.eterm` lists them), and `protovalidate` against [protovalidate](https://github.com/bufbuild/protovalidate)'s conformance suite, with exact violation messages and compilation errors told from runtime ones, which it passes. the parser is also tested against cel-go's parser tests, which `cel_expr/test/cel_go_parser_cases.eterm` holds under cel-go's Apache-2.0 license. `protovalidate`'s address and URI checks are ported from protovalidate-go's, under its Apache-2.0 license
- **Elixir and Gleam**: each package is one Hex package for all three, as TrevRPC's runtime is. Gleam gets a typed binding (`cel_expr/env`, `cel_expr/program`, `protovalidate/validator` and the rest), published with the Erlang modules by `gleam publish`; Elixir calls the Erlang modules directly. the packages' READMEs show both

## contributing

see [CONTRIBUTING.md](CONTRIBUTING.md) for requirements and getting started
