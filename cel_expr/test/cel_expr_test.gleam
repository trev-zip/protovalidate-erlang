//// The Gleam binding: compiling in environments, checked and unchecked,
//// evaluating with activations, every kind of value both ways, custom
//// functions, extensions, regular expression backends, protobuf messages,
//// and errors.

import cel_expr/env
import cel_expr/pb
import cel_expr/program
import cel_expr/types
import cel_expr/value.{type Value}
import gleam/dict
import gleam/dynamic.{type Dynamic}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should

/// Runs this module's tests. gleeunit.main() would run every module in
/// test/, the eunit tests too, which rebar3 runs.
pub fn main() -> Nil {
  run_tests()
}

@external(erlang, "cel_expr_gleam_test_ffi", "run_tests")
fn run_tests() -> Nil

fn eval(source: String, env: env.Env, activation: List(#(String, Value))) {
  let assert Ok(program) = program.compile(source, env)
  program.eval(program, dict.from_list(activation))
}

pub fn unchecked_test() {
  eval("size(name) > 0 && name.startsWith('a')", env.new(), [
    #("name", value.String("abc")),
  ])
  |> should.equal(Ok(value.Bool(True)))

  eval("name", env.new(), [])
  |> should.equal(Error("no such attribute: name"))
}

pub fn checked_test() {
  let env = env.new() |> env.variable("name", types.String)
  eval("size(name)", env, [#("name", value.String("héllo"))])
  |> should.equal(Ok(value.Int(5)))

  let assert Error([error]) = program.compile("size(name) > 'a'", env)
  error.message
  |> should.equal(
    "found no matching overload for '_>_' applied to '(int, string)'",
  )
  error.location |> should.equal(Some(#(1, 11)))

  // Checking finds the undeclared without variables too.
  let assert Error([_]) = program.compile("x", env.new() |> env.checked)
}

pub fn syntax_error_test() {
  let assert Error([error]) = program.compile("a +", env.new())
  program.format_error("a +", error)
  |> should.equal(
    "ERROR: <input>:1:4: Syntax error: mismatched input '<EOF>' expecting an expression\n | a +\n | ...^",
  )
}

/// Each value survives the trip into an expression and back.
pub fn round_trip_test() {
  let values = [
    value.Null,
    value.Bool(False),
    value.Int(-9_223_372_036_854_775_808),
    value.Uint(18_446_744_073_709_551_615),
    value.Double(1.5),
    value.Nan,
    value.Infinity,
    value.NegativeInfinity,
    value.String("ü"),
    value.Bytes(<<0, 255>>),
    value.List([value.Int(1), value.String("a")]),
    value.Map(
      dict.from_list([
        #(value.String("k"), value.List([])),
        #(value.Uint(1), value.Null),
      ]),
    ),
    value.Timestamp(1_000_000_000),
    value.Duration(-1),
    value.Type("int"),
    value.Optional(Some(value.Int(1))),
    value.Optional(None),
  ]
  let env = env.new() |> env.extensions([env.Optional])
  values
  |> list.each(fn(v) { eval("x", env, [#("x", v)]) |> should.equal(Ok(v)) })
}

pub fn results_test() {
  eval("[1u, 2.0, b'a', duration('1s'), timestamp(0), type(1)]", env.new(), [])
  |> should.equal(
    Ok(
      value.List([
        value.Uint(1),
        value.Double(2.0),
        value.Bytes(<<"a":utf8>>),
        value.Duration(1_000_000_000),
        value.Timestamp(0),
        value.Type("int"),
      ]),
    ),
  )
  eval("-1.0/0.0", env.new(), []) |> should.equal(Ok(value.NegativeInfinity))
  eval("{'a': [true]}", env.new(), [])
  |> should.equal(
    Ok(
      value.Map(
        dict.from_list([#(value.String("a"), value.List([value.Bool(True)]))]),
      ),
    ),
  )
}

pub fn constant_test() {
  let env = env.new() |> env.constant("limit", value.Int(3))
  eval("limit * 2", env, []) |> should.equal(Ok(value.Int(6)))
}

pub fn function_test() {
  let shout = fn(args) {
    case args {
      [value.String(s)] -> Ok(value.String(s <> "!"))
      _ -> Error("shout takes a string")
    }
  }
  let env =
    env.new()
    |> env.variable("name", types.String)
    |> env.function(
      "shout",
      env.Receiver,
      [env.Overload([types.String], types.String)],
      shout,
    )
  eval("name.shout()", env, [#("name", value.String("hi"))])
  |> should.equal(Ok(value.String("hi!")))

  // Unchecked, a call the function refuses fails with its message.
  let unchecked = env.new() |> env.function("shout", env.Global, [], shout)
  eval("shout(1)", unchecked, []) |> should.equal(Error("shout takes a string"))
}

pub fn extensions_test() {
  let env =
    env.new()
    |> env.checked
    |> env.extensions([env.Strings, env.Math, env.Network])
  eval("'abc'.upperAscii() + string(math.greatest(1, 2))", env, [])
  |> should.equal(Ok(value.String("ABC2")))

  let assert Ok(value.Opaque("net.IP", _) as ip) =
    eval("ip('192.168.0.1')", env, [])
  value.type_name(ip) |> should.equal("net.IP")
  eval("string(x)", env |> env.variable("x", types.Dyn), [#("x", ip)])
  |> should.equal(Ok(value.String("192.168.0.1")))

  let assert Error(_) =
    program.compile("'a'.upperAscii()", env.new() |> env.checked)
}

pub fn regex_test() {
  eval("'abc'.matches('^a.c$')", env.new() |> env.regex(env.Re), [])
  |> should.equal(Ok(value.Bool(True)))

  // RE2 runs through the re2 package, which only some builds have: without
  // it, compiling fails.
  let re2 = env.new() |> env.regex(env.Re2)
  case program.compile("'abc'.matches('^a.c$')", re2) {
    Ok(program) ->
      program.eval(program, dict.new()) |> should.equal(Ok(value.Bool(True)))
    Error([error]) ->
      error.message
      |> string.starts_with("the re2 regex backend needs the re2 package")
      |> should.be_true
    Error(_) -> should.fail()
  }
}

pub fn regex_extension_test() {
  let env =
    env.new() |> env.checked |> env.extensions([env.Optional, env.Regex])
  eval("regex.extract('id:12', 'id:([0-9]+)')", env, [])
  |> should.equal(Ok(value.Optional(Some(value.String("12")))))
  eval("regex.replace('a-b', '(a)-(b)', r'\\2-\\1')", env, [])
  |> should.equal(Ok(value.String("b-a")))
}

@external(erlang, "file", "read_file")
fn read_file(path: String) -> Result(BitArray, Dynamic)

pub fn message_test() {
  let assert Ok(descriptors) = read_file("test/proto/fixtures.binpb")
  let assert Ok(provider) = pb.provider(descriptors)
  let env =
    env.new()
    |> env.provider(provider)
    |> env.container("fixture.proto3")
  let assert Ok(made) = eval("Scalars{int32: 7, strings: ['a', 'b']}", env, [])
  let assert value.Message("fixture.proto3.Scalars", _) = made
  let assert Ok(encoded) = pb.encode(made)

  let assert Ok(read) = pb.message(provider, "fixture.proto3.Scalars", encoded)
  let checked =
    env |> env.variable("m", types.Message("fixture.proto3.Scalars"))
  eval("m.int32 + size(m.strings)", checked, [#("m", read)])
  |> should.equal(Ok(value.Int(9)))

  pb.encode(value.Int(1)) |> should.equal(Error(Nil))
  let assert Error(_) = pb.message(provider, "fixture.proto3.Nope", encoded)
  let assert Error(_) = pb.provider(<<1, 2, 3>>)
}
