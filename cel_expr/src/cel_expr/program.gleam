//// Compiling CEL expressions in an environment (see `cel_expr/env`), once,
//// and evaluating them against activations, the values of their
//// variables:
////
//// ```gleam
//// let env = env.new() |> env.variable("name", types.String)
//// let assert Ok(program) =
////   program.compile("size(name) > 0 && name.startsWith('a')", env)
//// let assert Ok(value.Bool(True)) =
////   program.eval(program, dict.from_list([#("name", value.String("abc"))]))
//// ```

import cel_expr/env.{type Env}
import cel_expr/value.{type Value}
import gleam/dict.{type Dict}
import gleam/option.{type Option}

/// A compiled expression.
pub type Program

/// An error that stops an expression from compiling: a syntax error, or,
/// in a checked environment, a type error. Its location is its line, from
/// 1, and its column, from 0, in code points, or `None` for an error about
/// the whole expression.
pub type CompileError {
  CompileError(message: String, location: Option(#(Int, Int)))
}

/// Compiles an expression, which is type-checked if the environment
/// declares variables. The errors are in source order.
@external(erlang, "cel_expr_gleam_ffi", "compile")
pub fn compile(source: String, env: Env) -> Result(Program, List(CompileError))

/// Evaluates a compiled expression with the values of its variables, or
/// gives the message of the error it fails with.
@external(erlang, "cel_expr_gleam_ffi", "eval")
pub fn eval(
  program: Program,
  activation: Dict(String, Value),
) -> Result(Value, String)

/// An error of the expression `source` as cel-go displays it: its location
/// and message, and the line it is on with a caret below the column.
///
/// ```text
/// ERROR: <input>:1:4: Syntax error: mismatched input '<EOF>' expecting an expression
///  | a +
///  | ...^
/// ```
@external(erlang, "cel_expr_gleam_ffi", "format_error")
pub fn format_error(source: String, error: CompileError) -> String
