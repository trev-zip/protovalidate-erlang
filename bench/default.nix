# The benchmarks of protovalidate and cel_expr, beside protovalidate-go and cel-go on the same
# messages and expressions (see README.md): `bench' runs both and compares them.
{
  lib,
  beamMinimal29Packages,
  protobuf,
  protoc-gen-go,
  runCommand,
  stdenv,
  symlinkJoin,
  trev,
  writeShellApplication,
  cel_expr,
  protovalidate,
  # the re2 package's NIF, for -regex re2
  erlang-re2,
  # protovalidate's source, for buf/validate/validate.proto
  protovalidateSrc,
}:
let
  inherit (beamMinimal29Packages) erlang;

  validateProtos = "${protovalidateSrc}/proto/protovalidate";

  # The messages' Go code, which buf/validate's is protovalidate-go's dependency's, written to
  # go/gen of the benchmarks' directory, the argument. go/gen isn't in the repository, so the
  # update-go-deps app writes it too, as go mod tidy and gomod2nix read the packages' imports.
  generate = writeShellApplication {
    name = "protovalidate-bench-go-generate";
    runtimeInputs = [
      protobuf
      protoc-gen-go
    ];
    text = ''
      protoc -I "$1/proto" -I ${validateProtos} --go_out="$1/go" \
        --go_opt=module=trev.zip/llc/protovalidate-erlang/bench \
        --go_opt='Mbench.proto=trev.zip/llc/protovalidate-erlang/bench/gen/bench/v1;benchv1' \
        --go_opt=Mbuf/validate/validate.proto=buf.build/gen/go/bufbuild/protovalidate/protocolbuffers/go/buf/validate \
        "$1/proto/bench.proto"
    '';
  };

  # protovalidate-go and cel-go's side, which also writes the messages. Its dependencies are
  # go/gomod2nix.toml's, which the update-go-deps app writes.
  go = trev.libs.mkGoModule {
    pname = "protovalidate-bench-go";
    version = "0";

    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./go
        ./proto
      ];
    };
    modRoot = "go";
    modules = ./go/gomod2nix.toml;

    postPatch = ''
      ${lib.getExe generate} .
    '';

    meta.mainProgram = "bench-go";
  };

  # What both sides read: the messages' encodings and the FileDescriptorSet Erlang reads them
  # with, and the CEL expressions.
  data = runCommand "protovalidate-bench-data" { nativeBuildInputs = [ protobuf ]; } ''
    ${lib.getExe go} cases $out
    cp ${./cel.tsv} $out/cel.tsv
    protoc --include_imports --descriptor_set_out=$out/descriptors.binpb \
      -I ${./proto} -I ${validateProtos} bench.proto
  '';

  # protovalidate and cel_expr's side.
  erlangBench = stdenv.mkDerivation {
    pname = "protovalidate-bench-erlang";
    version = "0";

    src = ./erlang;

    nativeBuildInputs = [ erlang ];
    buildPhase = ''
      runHook preBuild
      mkdir ebin
      ERL_LIBS=${libs} erlc +debug_info +warnings_as_errors +warn_missing_spec -o ebin *.erl
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib/erlang/lib/protovalidate_bench-0
      cp -R ebin $out/lib/erlang/lib/protovalidate_bench-0
      runHook postInstall
    '';
  };

  libs = lib.concatMapStringsSep ":" (p: "${p}/lib/erlang/lib") [
    cel_expr
    protovalidate
    erlang-re2
  ];

  # The sides on the benchmarks' data, each on one scheduler or thread, with the options of
  # erlang/protovalidate_bench.erl and go/main.go's run.
  benchErlang = writeShellApplication {
    name = "bench-erlang";
    runtimeInputs = [ erlang ];
    text = ''
      export ERL_LIBS=${libs}:${erlangBench}/lib/erlang/lib
      exec erl +S 1:1 -noshell -run protovalidate_bench main -extra "$@" ${data}
    '';
  };
  benchGo = writeShellApplication {
    name = "bench-go";
    text = ''
      GOMAXPROCS=1 exec ${lib.getExe go} run "$@" ${data}
    '';
  };

  # Both sides, compared.
  bench = writeShellApplication {
    name = "bench";
    runtimeInputs = [
      benchErlang
      benchGo
    ];
    text = ''
      usage() {
        echo "usage: bench [-quick] [-filter RE]" >&2
        exit 2
      }
      args=()
      while [ $# -gt 0 ]; do
        case "$1" in
          -quick) args+=("$1"); shift ;;
          -filter) [ $# -ge 2 ] || usage; args+=("$1" "$2"); shift 2 ;;
          *) usage ;;
        esac
      done

      results=$(mktemp -d)
      trap 'rm -rf "$results"' EXIT
      bench-erlang "''${args[@]}" > "$results/erlang.tsv"
      bench-go "''${args[@]}" > "$results/go.tsv"
      ${lib.getExe go} compare "$results/erlang.tsv" "$results/go.tsv"
    '';
  };
in
symlinkJoin {
  name = "protovalidate-bench";
  paths = [
    bench
    benchErlang
    benchGo
  ];
  passthru = {
    inherit data generate go;
    erlang = erlangBench;
  };
  meta.mainProgram = "bench";
}
