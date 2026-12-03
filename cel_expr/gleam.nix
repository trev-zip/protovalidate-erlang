# The cel_expr package as Gleam builds it, which is how gleam publish builds it for Hex: the Erlang
# modules and the Gleam binding, its docs, and the binding's tests. default.nix builds and tests
# the Erlang modules with rebar3; this is its passthru.gleam.
{
  lib,
  beamMinimal29Packages,
  mkGleamPackage,
  version,
}:

mkGleamPackage {
  pname = "cel_expr-gleam";
  inherit version;

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.difference ./. (
      lib.fileset.unions [
        ./checks.nix
        ./default.nix
        ./gleam.nix
        ./re2.nix
        (lib.fileset.maybeMissing ./_build)
        (lib.fileset.maybeMissing ./build)
      ]
    );
  };

  gleamLibrary = true;
  # cel_expr needs Erlang/OTP 29.
  beamPackages = beamMinimal29Packages;

  meta = {
    description = "Common Expression Language (CEL) for Erlang, Elixir and Gleam, built by Gleam";
    license = lib.licenses.mit;
    homepage = "https://trev.zip/llc/protovalidate-erlang/src/branch/main/cel_expr";
  };
}
