# The cel_expr Hex package: CEL for Erlang, which protovalidate depends on. It needs only OTP.
{
  lib,
  beamMinimal29Packages,
  callPackage,
  runCommand,
  protobuf,
  # cel-conformance, CEL's conformance tests, which the checks run
  celConformance,
  # time zones for the tests, as systems keep them in /usr/share/zoneinfo
  tzdata,
}:
let
  inherit (beamMinimal29Packages) buildRebar3;

  # The FileDescriptorSet of cel-conformance's protos, whose messages the conformance tests
  # use.
  celConformanceDescriptors =
    runCommand "cel-conformance-descriptors.binpb" { nativeBuildInputs = [ protobuf ]; }
      ''
        protoc --include_imports --descriptor_set_out=$out -I ${celConformance}/proto \
          ${celConformance}/proto/cel/expr/conformance/proto2/*.proto \
          ${celConformance}/proto/cel/expr/conformance/proto3/*.proto
      '';
in
(buildRebar3 {
  name = "cel_expr";
  version = "0.1.1";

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

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    export HOME=$(mktemp -d)
    export CEL_CONFORMANCE=${celConformance}
    export CEL_CONFORMANCE_DESCRIPTORS=${celConformanceDescriptors}
    export TZDIR=${tzdata}/share/zoneinfo
    rebar3 eunit
    rebar3 xref
    rebar3 dialyzer
    runHook postCheck
  '';

  meta = {
    description = "Common Expression Language (CEL) for Erlang, Elixir and Gleam";
    license = lib.licenses.mit;
    homepage = "https://trev.zip/llc/protovalidate-erlang/src/branch/main/cel_expr";
    downloadPage = "https://trev.zip/llc/protovalidate-erlang/releases";
    # flake-release releases it to cel_expr/vX.Y.Z only, never to the root's tag (bumper.toml).
    releaseNamespace = baseNameOf ./.;
  };
}).overrideAttrs
  # buildRebar3 sets passthru itself. The development shell points the tests at the descriptors.
  # gleam is the same package built and tested by Gleam, as gleam publish builds it for Hex.
  (
    previous: {
      passthru = previous.passthru // {
        inherit celConformanceDescriptors;
        gleam = callPackage ./gleam.nix { inherit (previous) version; };
      };
    }
  )
