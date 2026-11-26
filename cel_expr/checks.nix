# cel_expr's checks, which the flake names cel_expr-<name>.
{
  buf,
  erlfmt,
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
    packages = [ erlfmt ];
    script = ''
      erlfmt --check rebar.config 'src/**/*.{erl,hrl,app.src}' 'test/**/*.{erl,hrl}'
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
      bash generate.sh "$TMPDIR/fixtures.binpb"
      cmp fixtures.binpb "$TMPDIR/fixtures.binpb"
      buf format --diff --exit-code .
    '';
  };
}
