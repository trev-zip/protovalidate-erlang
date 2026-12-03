# The re2 Hex package (https://hex.pm/packages/re2), whose NIF cel_expr's re2 regex backend runs
# on, for the checks that test that backend. cel_expr does not depend on it: an application that
# wants the backend does. Its rebar3 build clones and builds RE2 itself, which a sandbox cannot,
# so this builds its NIF against nixpkgs' RE2 into an OTP library directory, for ERL_LIBS.
{
  lib,
  stdenv,
  beamMinimal29Packages,
  pkg-config,
  re2,
}:
let
  inherit (beamMinimal29Packages) erlang fetchHex;
in
stdenv.mkDerivation (finalAttrs: {
  pname = "erlang-re2";
  # renovate: datasource=hex depName=re2
  version = "1.9.8";

  # Hex's checksum of the release, which a Renovate update leaves to be updated by hand: the
  # "Checksum" on https://hex.pm/packages/re2/<version>, or `outer_checksum` in a manifest.toml.
  src = fetchHex {
    pkg = "re2";
    inherit (finalAttrs) version;
    sha256 = "3aa83a5c50f88cf1578642020e1e63918053911882045e4981e489e3dd74b7e8";
  };

  nativeBuildInputs = [
    erlang
    pkg-config
  ];
  buildInputs = [ re2 ];

  # RE2 needs C++17, where the package's own build asks for C++11.
  buildPhase = ''
    runHook preBuild
    erts=$(erl -noshell -eval 'io:format("~s/erts-~s/include", [code:root_dir(), erlang:system_info(version)]), halt().')
    mkdir -p ebin priv
    $CXX -std=c++17 -O2 -fPIC -shared -Wall -Wextra -I"$erts" \
      $(pkg-config --cflags re2) c_src/re2_nif.cc -o priv/re2_nif.so $(pkg-config --libs re2) \
      ${lib.optionalString stdenv.hostPlatform.isDarwin "-undefined dynamic_lookup"}
    erlc -o ebin src/re2.erl
    cp src/re2.app.src ebin/re2.app
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    erl -noshell -pa ebin -eval '
      {ok, Regex} = re2:compile(<<"^(a|a)*$">>),
      nomatch = re2:match(<<(binary:copy(<<"a">>, 100))/binary, "b">>, Regex, [{capture, none}]),
      halt().'
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    dir=$out/lib/erlang/lib/re2-${finalAttrs.version}
    mkdir -p $dir
    cp -R ebin priv $dir
    runHook postInstall
  '';

  meta = {
    description = "Erlang NIF bindings for the RE2 regular expression library";
    license = lib.licenses.bsd3;
    homepage = "https://github.com/dukesoferl/re2";
  };
})
