# protovalidate's checks, which the flake names protovalidate-<name>.
{
  beamMinimal29Packages,
  buf,
  erlfmt,
  protobuf,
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
    packages = [ erlfmt ];
    script = ''
      erlfmt --check rebar.config 'src/**/*.{erl,hrl,app.src}' 'test/**/*.{erl,hrl}'
    '';
  };

  # protovalidate's conformance tests, with exact violation messages and compilation errors told
  # from runtime ones, except where that needs a CEL type checker
  # (test/conformance_expected_failures.yaml).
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
      protovalidate-conformance --strict_message --strict_error \
        --expected_failures test/conformance_expected_failures.yaml --timeout 600s ./executor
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
