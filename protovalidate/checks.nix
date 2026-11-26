# protovalidate's checks, which the flake names protovalidate-<name>.
{
  beamMinimal29Packages,
  buf,
  erlfmt,
  gleam,
  protobuf,
  python3,
  self,
  stdenv,
  # protovalidate's source, for buf/validate/validate.proto
  protovalidateSrc,
}:
let
  packages = self.packages.${stdenv.hostPlatform.system};
in
# The package itself runs eunit, xref and dialyzer, which the flake checks as package_<name>.
{
  lint = {
    src = packages.protovalidate;
    packages = [
      erlfmt
      gleam
    ];
    script = ''
      erlfmt --check rebar.config 'src/**/*.{erl,hrl,app.src}' 'test/**/*.{erl,hrl}'
      gleam format --check src test
    '';
  };

  # protovalidate as Gleam builds and publishes it: the binding's tests.
  gleam = packages.protovalidate.gleam;

  # protovalidate's Gleam dependencies are what sync-gleam-deps makes of cel_expr's.
  gleam-deps = {
    root = ../.;
    files = [
      ./gleam_deps.py
      ./gleam.toml
      ./manifest.toml
      ../cel_expr/gleam.toml
      ../cel_expr/manifest.toml
    ];
    packages = [ python3 ];
    script = ''
      python3 -I protovalidate/gleam_deps.py check
    '';
  };

  # protovalidate's conformance tests, with exact violation messages and compilation errors told
  # from runtime ones.
  conformance = {
    root = ../.;
    files = [
      ./.
      ../cel_expr
    ];
    packages = [
      beamMinimal29Packages.erlang
      beamMinimal29Packages.rebar3
      packages.protovalidate-conformance
    ];
    script = ''
      export HOME=$(mktemp -d)
      cd protovalidate
      rebar3 as test compile
      lib=$PWD/_build/test
      printf '#!/bin/sh\nexec erl -noshell -pa %s -pa %s -pa %s -run protovalidate_conformance main\n' \
        "$lib/lib/protovalidate/ebin" "$lib/lib/protovalidate/test" "$lib/checkouts/cel_expr/ebin" > executor
      chmod +x executor
      protovalidate-conformance --strict_message --strict_error --timeout 600s ./executor
    '';
  };

  # The tests' descriptors are what test/proto/generate.sh makes of its protos, which are
  # formatted.
  fixtures = {
    root = ./test/proto;
    packages = [
      buf
      protobuf
    ];
    script = ''
      PROTOVALIDATE=${protovalidateSrc} bash generate.sh "$TMPDIR/fixtures.binpb"
      cmp fixtures.binpb "$TMPDIR/fixtures.binpb"
      buf format --diff --exit-code .
    '';
  };
}
