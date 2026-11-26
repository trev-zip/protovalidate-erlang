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

`cel_expr`'s tests include [cel-spec](https://github.com/google/cel-spec)'s conformance tests, read from the directory `CEL_SPEC` names, which the development shell sets to the pinned cel-spec. `cel_expr/test/cel_expr_conformance_failures.eterm` lists the tests that are skipped or must fail, and why; when a change makes one pass, take it off the list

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

`protovalidate`'s Hex dependencies are `cel_expr`'s: change them in `cel_expr`, with `gleam add` or by hand and `gleam deps update`, then copy them over

```sh
nix run .#sync-gleam-deps
```

`elixir/` is a Mix project whose tests call the packages from Elixir

```sh
elixir/test.sh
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

releases are automatically created for [significant](https://www.conventionalcommits.org/en/v1.0.0/#summary) changes
