# AGENTS.md

## Task Completion Requirements

- `nix fmt` must be used for formatting.
- `nix flake check` must pass before considering tasks completed. Intent-to-add (`git add -N`) new files so `nix flake check` can see them.

## Version Control Requirements

- Commit messages created by agents must follow [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/).
- Commits created by agents must include an `Assisted-by: [tool name] ([primary model name and version])` Git commit trailer.
- Branch names created by agents must follow [Conventional Branch 1.0.0](https://conventionalbranch.org/v1.0.0/).
- In pull request descriptions and commit messages, put a closing keyword (`close`, `closes`, `closed`, `fix`, `fixes`, `fixed`, `resolve`, `resolves`, `resolved`) right before an issue reference only when the change should close that issue, and a reopening keyword (`reopen`, `reopens`, `reopened`) only when it should reopen it. Forgejo, Gitea and GitHub act on a closing keyword on merge wherever it appears, even in a negated sentence such as "this does not close #123", and Forgejo and Gitea act on a reopening keyword the same way. Refer to an issue that stays as it is as "Refs #123" or "#123 stays open".

## Project Snapshot

protovalidate and CEL for Erlang, with Elixir and Gleam on top later. It is a VERY EARLY WIP.

- `cel_expr/` is the CEL implementation (Hex `cel_expr`; `cel` is taken by an unrelated Gleam package). It is meant to be used on its own, so it must not depend on protovalidate.
- `protovalidate/` is protovalidate on `cel_expr`, which it takes from `_checkouts` locally and in its Nix build.
- Rules are read from descriptors at runtime, compiled once per message type and reused. No code generation.
- Messages are read from their wire encoding with a `FileDescriptorSet` (`cel_expr_pb`), not from gpb terms, so that every protobuf library's messages (gpb maps, records for Gleam) work; TrevRPC's validators get each request's bytes. Violations are the maps gpb decodes `buf.validate.Violation` into, which TrevRPC's `trevrpc_violations` reads and writes.
- gpb represents NaN and infinities as the atoms `nan`, `infinity` and `'-infinity'`, and Erlang integers never overflow: CEL's double and int64/uint64 semantics must be implemented explicitly.
- Regular expressions use OTP's `re` by default: `cel_expr_stdlib:translate_regex/1` rewrites RE2's syntax into what PCRE reads with the same meaning, checking escapes, groups and POSIX classes against what RE2 has, and refuses what it cannot. `cel_expr_eval_tests:regex_meaning_test_/0` holds RE2's answers, which both backends must give. `regex => re2` (a `cel_expr` env key, and `protovalidate:new/2`'s option) runs them on the `re2` Hex package's NIF, which neither package depends on: `cel_expr_stdlib` calls it only on that backend, and `cel_expr_stdlib:regex_backend/1` checks that it loads. `CEL_EXPR_REGEX=re2` runs the tests on it, with `ERL_LIBS` pointing at `erlang-re2` (`cel_expr/re2.nix`, its NIF built against nixpkgs' RE2), which the development shell sets; `cel_expr-re2`, `protovalidate-re2` and `protovalidate-conformance-re2` check it.
- `protovalidate` follows protovalidate-go's builder (`protovalidate_compiler` makes plans per message type) and evaluator; standard rules run their predefined CEL expressions with `rules` and `rule` bound as compile-time constants. Rules' expressions are type-checked with `this`, `rules`, `rule` and `now` declared, and must give a bool or a string. Its conformance check (`protovalidate-conformance`) runs the harness strictly.
- The TrevRPC adapter lives in the TrevRPC repository, not here.
- Each package is one Hex package for Erlang, Gleam and Elixir, as TrevRPC's `trevrpc-erlang` is: a `gleam.toml` beside `rebar.config`, published with `gleam publish`. The typed Gleam binding lives in `src/<package>/*.gleam` (a top-level Gleam module would clash with the Erlang one), calling `<package>_gleam_ffi.erl`, which converts Gleam's records (tuples tagged with the constructor in snake case) to and from the Erlang terms. Its tests are `test/<package>_test.gleam`, run through `<package>_gleam_test_ffi` so that `gleam test` skips the eunit modules. `gleam_stdlib` is a Gleam dependency only, not in `rebar.config`. `<package>/gleam.nix` builds the package with Gleam (`passthru.gleam`, checked as `<package>-gleam`). Renovate's Gleam manager updates both packages' Gleam dependencies, skipping `protovalidate`'s path dependency on `cel_expr`; `rebar.config` has no Hex dependencies to keep in step with them.
- Elixir has no wrapper: it calls the Erlang modules directly. `elixir/` is a Mix project that does, checked as `elixir`.
- CEL values are plain Erlang terms (see `cel_expr_value`): ints are integers, uints `{uint, N}`, doubles floats or `nan`/`infinity`/`'-infinity'`, strings binaries, bytes `{bytes, B}`, messages `{message, Type, Raw}` read through a `cel_expr_provider`. Evaluation errors are thrown as `{cel_expr_error, Message}` and caught where CEL absorbs them.
- `cel_expr`'s extension libraries mirror cel-go's (v0.33) at their latest versions and are opt-in through the `extensions` env key, which also enables their macros in the parser; each has a `cel_expr_ext_*` module for its functions (if any) and its overloads in `cel_expr_decls:extension/1`. Functions two extensions both define (`reverse`) are merged in `cel_expr_eval`.
- `cel_expr`'s type checker (`cel_expr_checker`, `cel_expr_types`) follows cel-go's (v0.33) algorithm; `cel_expr:compile/2` checks when the environment declares `variables`. Its standard declarations (`cel_expr_decls`) mirror cel-go's.
- `bench/` benchmarks both packages beside protovalidate-go and cel-go (`nix run .#bench`, `bench/README.md`): Go writes the messages (`bench/go/cases.go`) that both sides validate from their encodings, and the comparison fails when the sides disagree on a result. Measure on the benchmark host. A benchmark builds what it measures in the process it times, as copying compiled rules into a process loses their sharing. After changing `bench/go/go.mod`, update `vendorHash` in `bench/default.nix`.
- `cel_expr/test/cel_expr_conformance_failures.eterm` must stay accurate: listed tests must fail, others must pass.
- Follow the Erlang conventions of TrevRPC's `trevrpc-erlang/`: OTP 29, `warnings_as_errors`, specs on exported functions, eunit, xref and dialyzer, erlfmt.
