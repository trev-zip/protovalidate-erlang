//// Environments: what an expression is compiled with (see
//// `cel_expr/program`). An environment that declares variables type-checks
//// the expressions it compiles, so that one that refers to anything
//// undeclared, or calls a function with the wrong types, fails to compile
//// rather than to evaluate:
////
//// ```gleam
//// let env =
////   env.new()
////   |> env.variable("name", types.String)
////   |> env.extensions([env.Strings])
//// let assert Ok(program) = program.compile("name.upperAscii()", env)
//// ```

import cel_expr/pb.{type Provider}
import cel_expr/types.{type Type}
import cel_expr/value.{type Value}
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}

/// An extension library, as cel-go has them at their latest versions,
/// with the macros and syntax they bring.
pub type Extension {
  /// `cel.bind`, and `cel.@block`.
  Bindings
  /// Two-variable comprehensions: `all`, `exists` and `existsOne` with two
  /// variables, and `transformList`, `transformMap` and
  /// `transformMapEntry`.
  Comprehensions
  /// `base64.encode` and `base64.decode`.
  Encoders
  /// `slice`, `flatten`, `sort`, `sortBy`, `lists.range`, `reverse`,
  /// `distinct`, `hasOnly`, `hasAny`, `hasAll` and `hasExactly`.
  Lists
  /// `math.greatest`, `math.least`, rounding, `math.abs`, `math.sign`,
  /// `math.sqrt`, and bitwise operations.
  Math
  /// `net.IP` and `net.CIDR`.
  Network
  /// Optional types, with their syntax: `a.?b`, `a[?b]`, `[?x]` and
  /// `{?k: v}`.
  Optional
  /// `proto.getExt` and `proto.hasExt`.
  Protos
  /// `regex.extract`, `regex.extractAll` and `regex.replace`, on what
  /// `regex` says runs `matches`. It needs `Optional` too: without it,
  /// compiling fails.
  Regex
  /// `sets.contains`, `sets.equivalent` and `sets.intersects`.
  Sets
  /// The strings extension: `charAt`, `indexOf`, `format`, `split` and the
  /// rest.
  Strings
}

/// What runs `matches` and the regex extension, whose patterns have RE2's
/// syntax.
pub type Regex {
  /// OTP's `re`, the default, which refuses patterns it would run with
  /// another meaning than RE2's, such as lookarounds and backreferences,
  /// and fails matches that backtrack too far.
  Re
  /// RE2 itself, with its exact meaning and in time linear in the subject,
  /// through the NIF of the `re2` package, which an application that wants
  /// it depends on. Without it, compiling fails.
  Re2
}

/// How a function is called: `f(x)`, or `x.f()`, whose receiver is its
/// first argument.
pub type Style {
  Global
  Receiver
}

/// An overload of a custom function: its arguments' types, a receiver's
/// first, and its result's type.
pub type Overload {
  Overload(arguments: List(Type), result: Type)
}

/// A custom function's implementation: its arguments' values, a
/// receiver's first, give its result, or an error that fails the
/// expression with its message.
pub type Implementation =
  fn(List(Value)) -> Result(Value, String)

/// An environment.
pub opaque type Env {
  Env(
    container: Option(String),
    variables: Option(Dict(String, Type)),
    constants: Dict(String, Value),
    extensions: List(Extension),
    provider: Option(Provider),
    functions: List(#(String, Style, List(Overload), Implementation)),
    regex: Regex,
  )
}

/// An environment with the standard library and nothing else, which does
/// not type-check.
pub fn new() -> Env {
  Env(
    container: None,
    variables: None,
    constants: dict.new(),
    extensions: [],
    provider: None,
    functions: [],
    regex: Re,
  )
}

/// Declares a variable's type, which type-checks the expressions the
/// environment compiles.
pub fn variable(env: Env, name: String, type_: Type) -> Env {
  let variables = option.unwrap(env.variables, dict.new())
  Env(..env, variables: Some(dict.insert(variables, name, type_)))
}

/// Type-checks the expressions the environment compiles, even if it
/// declares no variables.
pub fn checked(env: Env) -> Env {
  Env(..env, variables: Some(option.unwrap(env.variables, dict.new())))
}

/// Binds a variable to a value known when an expression is compiled, which
/// compiling folds into it. A checked environment declares it with
/// `variable` too.
pub fn constant(env: Env, name: String, value: Value) -> Env {
  Env(..env, constants: dict.insert(env.constants, name, value))
}

/// The protobuf package that names of messages and enums are resolved in.
pub fn container(env: Env, container: String) -> Env {
  Env(..env, container: Some(container))
}

/// The provider of the protobuf messages expressions read and make.
pub fn provider(env: Env, provider: Provider) -> Env {
  Env(..env, provider: Some(provider))
}

/// What runs `matches` and the regex extension: `Re` unless this says
/// otherwise.
pub fn regex(env: Env, regex: Regex) -> Env {
  Env(..env, regex: regex)
}

/// Adds extension libraries.
pub fn extensions(env: Env, extensions: List(Extension)) -> Env {
  Env(..env, extensions: list.append(env.extensions, extensions))
}

/// Adds a custom function, or replaces a standard one, of the given name
/// and style, with its overloads for a checked environment, which needs
/// them to compile calls of it.
pub fn function(
  env: Env,
  name: String,
  style: Style,
  overloads: List(Overload),
  implementation: Implementation,
) -> Env {
  Env(
    ..env,
    functions: list.append(env.functions, [
      #(name, style, overloads, implementation),
    ]),
  )
}
