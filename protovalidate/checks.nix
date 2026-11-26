# protovalidate's checks, which the flake names protovalidate-<name>.
{
  erlfmt,
  self,
  stdenv,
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
}
