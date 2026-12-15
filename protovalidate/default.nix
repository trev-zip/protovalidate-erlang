# The protovalidate Hex package: protovalidate for Erlang, on cel_expr.
{
  lib,
  beamMinimal29Packages,
  callPackage,
  # The cel_expr package next door (../cel_expr), a dependency rebar3 takes from _checkouts.
  cel_expr,
}:
let
  inherit (beamMinimal29Packages) buildRebar3;
in
(buildRebar3 (finalAttrs: {
  name = "protovalidate";
  version = "0.2.1";

  # Rooted at the repository, with cel_expr's gleam.toml: when flake-release publishes protovalidate
  # without cel_expr, it reads the version of the path dependency on cel_expr from there and requires
  # it from Hex.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.difference ./. (
        lib.fileset.unions [
          ./checks.nix
          ./default.nix
          ./gleam.nix
          # protovalidate's conformance harness, which the checks run
          ./conformance
          (lib.fileset.maybeMissing ./_build)
          (lib.fileset.maybeMissing ./build)
          # links for local builds; the build copies what they link
          ./_checkouts
        ]
      ))
      ../cel_expr/gleam.toml
    ];
  };
  sourceRoot = "${finalAttrs.src.name}/protovalidate";

  beamDeps = [ cel_expr ];

  doCheck = true;
  # rebar3 takes cel_expr from _checkouts instead of fetching it.
  checkPhase = ''
    runHook preCheck
    export HOME=$(mktemp -d)
    mkdir -p _checkouts
    cp -R ${cel_expr.src} _checkouts/cel_expr
    chmod -R u+w _checkouts
    rebar3 eunit
    rebar3 xref
    rebar3 dialyzer
    runHook postCheck
  '';

  meta = {
    description = "protovalidate for Erlang, Elixir and Gleam: protobuf message validation with CEL rules";
    license = lib.licenses.mit;
    homepage = "https://trev.zip/llc/protovalidate-erlang/src/branch/main/protovalidate";
    downloadPage = "https://trev.zip/llc/protovalidate-erlang/releases";
    # flake-release releases it to protovalidate/vX.Y.Z only, never to the root's tag (bumper.toml).
    releaseNamespace = baseNameOf ./.;
  };
})).overrideAttrs
  # buildRebar3 sets passthru itself. gleam is the same package built and tested by Gleam, as gleam
  # publish builds it for Hex.
  (
    previous: {
      passthru = previous.passthru // {
        gleam = callPackage ./gleam.nix { inherit (previous) version; };
      };
    }
  )
