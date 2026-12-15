# contributing

## requirements

- [nix](https://nixos.org/)

## getting started

```sh
nix develop
```

with [direnv](https://direnv.net/):

```sh
ln -s .envrc.project .envrc
direnv allow
```

### test

each package is a rebar3 project. `protovalidate` takes `cel_expr` from `_checkouts`, which links to `../cel_expr`

`cel_expr`'s tests include CEL's conformance tests from [cel-conformance](https://github.com/cel-expr/cel-conformance), read from the directory `CEL_CONFORMANCE` names, which the development shell sets to the pinned cel-conformance. `cel_expr/test/cel_expr_conformance_failures.eterm` lists the tests that are skipped or must fail, and why; when a change makes one pass, take it off the list

`matches()` runs on OTP's `re` unless an environment asks for the opt-in `re2` package. the tests, conformance tests included, run on the backend `CEL_EXPR_REGEX` names: `re`, or `re2`, which the development shell puts on the code path with `ERL_LIBS`

```sh
CEL_EXPR_REGEX=re2 rebar3 eunit
```

`cel_expr/test/proto/fixtures.binpb` is the descriptor set of the protos beside it; after changing them, run `cel_expr/test/proto/generate.sh`

```sh
cd cel_expr # or protovalidate
rebar3 eunit
rebar3 xref
rebar3 dialyzer
```

each package is also a Gleam project, whose typed binding is in `src/<package>/`, with an Erlang module (`<package>_gleam_ffi`) beside it. `gleam test` runs the binding's tests, `test/<package>_test.gleam`, and only those: rebar3 runs the eunit tests

```sh
cd cel_expr # or protovalidate
gleam test
```

`elixir/` is a Mix project whose tests call the packages from Elixir

```sh
elixir/test.sh
```

### benchmark

`bench/` compares `protovalidate` and `cel_expr` with protovalidate-go and cel-go on the same messages and expressions (see [bench/README.md](bench/README.md))

```sh
nix run .#bench
```

after changing the benchmarks' go dependencies (`bench/go/go.mod`) or updating the `protovalidate` input, whose conformance harness is a go module too, update `bench/go/go.sum` and the modules' `gomod2nix.toml`:

```sh
nix run .#update-go-deps
```

### format

```sh
nix fmt
```

### check

```sh
nix flake check
```

### release

with [bumper](https://trev.zip/llc/bumper):

```sh
bumper
```

releases are automatically created for [significant](https://www.conventionalcommits.org/en/v1.0.0/#summary) changes (`feat`, `fix` and `perf`). `cel_expr` and `protovalidate` keep their own versions and tags (`cel_expr/v0.1.0`), and the root's tag (`v0.1.0`), made with every release, triggers the release workflow, which publishes them to Forgejo and hex.pm
