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
(buildRebar3 {
  name = "protovalidate";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.difference ./. (
      lib.fileset.unions [
        ./checks.nix
        ./default.nix
        ./gleam.nix
        ./gleam_deps.py
        (lib.fileset.maybeMissing ./_build)
        (lib.fileset.maybeMissing ./build)
        # links for local builds; the build copies what they link
        ./_checkouts
      ]
    );
  };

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
  };
}).overrideAttrs
  # buildRebar3 sets passthru itself. gleam is the same package built and tested by Gleam, as gleam
  # publish builds it for Hex.
  (
    previous: {
      passthru = previous.passthru // {
        gleam = callPackage ./gleam.nix { inherit (previous) version; };
      };
    }
  )
