# The cel_expr Hex package: CEL for Erlang, which protovalidate depends on. It needs only OTP.
{
  lib,
  beamMinimal29Packages,
}:
let
  inherit (beamMinimal29Packages) buildRebar3;
in
buildRebar3 {
  name = "cel_expr";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.difference ./. (
      lib.fileset.unions [
        ./checks.nix
        ./default.nix
        (lib.fileset.maybeMissing ./_build)
      ]
    );
  };

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    export HOME=$(mktemp -d)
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
  };
}
