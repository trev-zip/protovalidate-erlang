# cel_expr's checks, which the flake names cel_expr-<name>.
{
  buf,
  erlfmt,
  gleam,
  protobuf,
  self,
  stdenv,
}:
let
  packages = self.packages.${stdenv.hostPlatform.system};
in
# The package itself runs eunit, xref and dialyzer, which the flake checks as package_<name>.
{
  lint = {
    src = packages.cel_expr;
    packages = [
      erlfmt
      gleam
    ];
    script = ''
      erlfmt --check rebar.config 'src/**/*.{erl,hrl,app.src}' 'test/**/*.{erl,hrl}'
      gleam format --check src test
    '';
  };

  # The package's tests, the conformance tests among them, with matches() run on RE2, through the
  # re2 package.
  re2 = packages.cel_expr.overrideAttrs {
    preCheck = ''
      export ERL_LIBS=${packages.erlang-re2}/lib/erlang/lib
      export CEL_EXPR_REGEX=re2
    '';
  };

  # cel_expr as Gleam builds and publishes it: the binding's tests.
  gleam = packages.cel_expr.gleam;

  # The tests' descriptors are what test/proto/generate.sh makes of its protos, which are
  # formatted.
  fixtures = {
    root = ./test/proto;
    packages = [
      buf
      protobuf
    ];
    script = ''
      bash generate.sh "$TMPDIR/fixtures.binpb"
      cmp fixtures.binpb "$TMPDIR/fixtures.binpb"
      buf format --diff --exit-code .
    '';
  };
}
