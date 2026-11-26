# The protovalidate package as Gleam builds it, which is how gleam publish builds it for Hex: the
# Erlang modules and the Gleam binding, its docs, and the binding's tests. default.nix builds and
# tests the Erlang modules with rebar3; this is its passthru.gleam.
{
  lib,
  beamMinimal29Packages,
  mkGleamPackage,
  version,
}:
let
  # A package's sources, without its Nix files and builds.
  sources =
    dir:
    lib.fileset.difference dir (
      lib.fileset.unions [
        (dir + "/checks.nix")
        (dir + "/default.nix")
        (dir + "/gleam.nix")
        (lib.fileset.maybeMissing (dir + "/_build"))
        (lib.fileset.maybeMissing (dir + "/build"))
      ]
    );
in
mkGleamPackage (finalAttrs: {
  pname = "protovalidate-gleam";
  inherit version;

  # With cel_expr, Gleam's path dependency; rebar3's link to it stays out.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.difference (sources ./.) (
        lib.fileset.unions [
          ./_checkouts
          ./conformance.nix
          ./gleam_deps.py
        ]
      ))
      (sources ../cel_expr)
    ];
  };
  # sourceRoot, not gleamRoot, so that flake-release finds gleam.toml there.
  sourceRoot = "${finalAttrs.src.name}/protovalidate";

  gleamLibrary = true;
  # protovalidate needs Erlang/OTP 29.
  beamPackages = beamMinimal29Packages;

  meta = {
    description = "protovalidate for Erlang, Elixir and Gleam, built by Gleam";
    license = lib.licenses.mit;
    homepage = "https://trev.zip/llc/protovalidate-erlang/src/branch/main/protovalidate";
  };
})
