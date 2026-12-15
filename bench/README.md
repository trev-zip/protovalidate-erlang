# bench

benchmarks of `protovalidate` and `cel_expr`, beside [protovalidate-go](https://github.com/bufbuild/protovalidate-go) and [cel-go](https://github.com/google/cel-go) on the same messages and expressions

```sh
nix run .#bench                    # both sides, compared in a Markdown table
nix run .#bench -- -quick          # a few short samples of each, to check that they run
nix run .#bench -- -filter validate/
```

on the benchmark host, copy the build there (with `--no-check-sigs` when it was built locally rather than substituted) and run it on a core of its own:

```sh
bench=$(nix build --no-link --print-out-paths .#bench)
nix copy -s --no-check-sigs --to ssh-ng://bench "$bench"
ssh bench "bench-run -- $bench/bin/bench"
```

## what is measured

- `new`: a validator of the descriptors (`protovalidate:new/2`, `protovalidate.New()`)
- `compile/TYPE`: compiling a message type's rules (`protovalidate:compile/2`). protovalidate-go compiles a type's rules when a validator is made with it, or first sees it, so its time is making a validator with the type (`WithMessageDescriptors`) less making one without, clamped at zero
- `validate/CASE`: validating a message, valid or not, of a shape of rules ([`proto/bench.proto`](proto/bench.proto)): standard rules on scalars, nested messages, repeated and map fields, custom CEL rules, well-known string formats, and no rules. Erlang validates the encoded message, decoding what the rules read; Go is timed validating the decoded message (`Go`), decoding and validating it (`Go, decoding`, which the ratio compares with), and validating it with the standard rules evaluated as CEL rather than natively (`Go, CEL rules`, `WithDisableNativeRules`), as `protovalidate` evaluates them
- `cel_compile/NAME`, `cel_eval/NAME`: parsing, checking and planning, then evaluating, the expressions of [`cel.tsv`](cel.tsv)

each side runs on one scheduler (`erl +S 1:1`) or thread (`GOMAXPROCS=1`). a benchmark is calibrated to 20 ms samples, of which it takes 25, and its median time per operation is shown. the comparison fails, marking the result with `!`, when the sides disagree on what they check: whether a message is valid and how many violations it has, or what an expression gives. the messages are what Go makes of [`go/cases.go`](go/cases.go), which both sides read from their encodings

## the sides

`bench-erlang` and `bench-go` run one side each, writing a line per benchmark: its name, the implementation, the median and fastest times in nanoseconds, and what it checks

```sh
bench-erlang -filter 'validate/scalars' -regex re2   # matches() on RE2
bench-erlang -profile call_time -filter validate/scalars_valid
```

`-profile call_time`, `call_count` or `call_memory` runs the benchmarks under [`tprof`](https://www.erlang.org/doc/apps/tools/tprof.html) instead of timing them. each benchmark builds what it measures in the process it runs in: compiled rules share much of their terms, which copying them into another process would undo

## files

- [`proto/bench.proto`](proto/bench.proto): the messages and their rules
- [`go/cases.go`](go/cases.go): the messages validated, valid or not
- [`cel.tsv`](cel.tsv): the CEL expressions, and the variables they're evaluated with
- [`erlang/protovalidate_bench.erl`](erlang/protovalidate_bench.erl): the Erlang side
- [`go`](go): the Go side, which writes the messages and compares the results
- [`default.nix`](default.nix): the `bench` package. its Go module's dependencies are `go/gomod2nix.toml`'s: after changing `go/go.mod`, update `go/go.sum` and `go/gomod2nix.toml` with `nix run .#update-go-deps`, as Renovate does
