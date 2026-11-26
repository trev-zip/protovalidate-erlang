# The Elixir fixture: Mix compiles it with warnings as errors, checks its formatting, and runs its
# tests, which call cel_expr and protovalidate from Elixir.
{
  lib,
  stdenv,
  beamMinimal29Packages,
  cel_expr,
  protovalidate,
}:
let
  inherit (beamMinimal29Packages) elixir;
in
stdenv.mkDerivation (final: {
  pname = "elixir-fixture";
  inherit (protovalidate) version;

  # The fixture, and protovalidate's test descriptors, which its tests read.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ./.formatter.exs
      ./mix.exs
      ./test
      ../protovalidate/test/proto/fixtures.binpb
    ];
  };
  sourceRoot = "${final.src.name}/elixir";

  nativeBuildInputs = [ elixir ];

  env = {
    # The applications, as buildRebar3 installs them.
    ERL_LIBS = lib.concatMapStringsSep ":" (dep: "${dep}/lib/erlang/lib") [
      cel_expr
      protovalidate
    ];
    LANG = "C.UTF-8";
    MIX_ENV = "test";
  };

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export HOME=$(mktemp -d)
    mix format --check-formatted
    mix compile
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    mix test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    touch $out
    runHook postInstall
  '';
})
