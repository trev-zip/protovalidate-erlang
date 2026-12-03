# protovalidate's checks, which the flake names protovalidate-<name>.
{
  lib,
  beamMinimal29Packages,
  buf,
  erlfmt,
  gleam,
  protobuf,
  self,
  stdenv,
  # protovalidate's source, for buf/validate/validate.proto
  protovalidateSrc,
}:
let
  packages = self.packages.${stdenv.hostPlatform.system};

  # protovalidate's conformance tests, with exact violation messages and compilation errors told
  # from runtime ones, with patterns run on a regex backend: re, or re2 with the re2 package.
  conformanceWith = regex: {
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
      export CEL_EXPR_REGEX=${regex}
      ${lib.optionalString (regex == "re2") "export ERL_LIBS=${re2Libs}"}
      cd protovalidate
      rebar3 as test compile
      lib=$PWD/_build/test
      printf '#!/bin/sh\nexec erl -noshell -pa %s -pa %s -pa %s -run protovalidate_conformance main\n' \
        "$lib/lib/protovalidate/ebin" "$lib/lib/protovalidate/test" "$lib/checkouts/cel_expr/ebin" > executor
      chmod +x executor
      protovalidate-conformance --strict_message --strict_error --timeout 600s ./executor
    '';
  };

  # The re2 package, for ERL_LIBS.
  re2Libs = "${packages.erlang-re2}/lib/erlang/lib";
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

  conformance = conformanceWith "re";

  # The package's tests and the conformance tests with patterns run on RE2.
  re2 = packages.protovalidate.overrideAttrs {
    preCheck = ''
      export ERL_LIBS=${re2Libs}
      export CEL_EXPR_REGEX=re2
    '';
  };
  conformance-re2 = conformanceWith "re2";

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
