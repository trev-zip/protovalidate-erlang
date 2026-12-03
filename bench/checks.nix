# The benchmarks' checks, which the flake names bench-<name>.
{
  buf,
  erlfmt,
  go,
  self,
  stdenv,
}:
let
  packages = self.packages.${stdenv.hostPlatform.system};
in
{
  # A few short samples of each benchmark, which fail if the sides disagree on a result, or a
  # message is valid when its case says it is not, or the other way around.
  run = {
    packages = [ packages.bench ];
    script = ''
      bench -quick
    '';
  };

  lint = {
    root = ./.;
    packages = [
      buf
      erlfmt
      go
    ];
    script = ''
      erlfmt --check 'erlang/*.erl'
      unformatted=$(gofmt -l go)
      if [ -n "$unformatted" ]; then
        echo "not formatted with gofmt: $unformatted" >&2
        exit 1
      fi
      buf format --diff --exit-code proto
    '';
  };
}
