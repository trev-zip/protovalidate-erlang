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

```sh
cd cel_expr # or protovalidate
rebar3 eunit
rebar3 xref
rebar3 dialyzer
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
