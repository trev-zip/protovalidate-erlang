//// CEL values, as expressions take them from activations and constants and
//// give them as results.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/option.{type Option}

/// A CEL value. Ints are int64s and uints from 0 to 2^64 - 1, as CEL has
/// them; a value out of its type's range fails the expression that uses it.
pub type Value {
  Null
  Bool(Bool)
  Int(Int)
  Uint(Int)
  Double(Float)
  /// The doubles a Gleam `Float` cannot hold.
  Nan
  Infinity
  NegativeInfinity
  String(String)
  Bytes(BitArray)
  List(List(Value))
  /// A map, whose keys are ints, uints, bools or strings.
  Map(Dict(Value, Value))
  /// A `google.protobuf.Timestamp`: nanoseconds since the Unix epoch.
  Timestamp(nanoseconds: Int)
  /// A `google.protobuf.Duration`, in nanoseconds.
  Duration(nanoseconds: Int)
  /// A type, by name, such as `int` or `example.v1.User`.
  Type(name: String)
  /// A protobuf message of the type named `type_name`, which only its
  /// provider reads: see `cel_expr/pb` to make one from its encoding, and to
  /// encode one.
  Message(type_name: String, raw: Dynamic)
  /// A value of the optional extension's `optional_type`.
  Optional(Option(Value))
  /// A value of a type this binding does not model, such as the network
  /// extension's `net.IP` and `net.CIDR`, kept as it is.
  Opaque(type_name: String, value: Dynamic)
}

/// The name of a value's type, as CEL's `type()` gives it.
@external(erlang, "cel_expr_gleam_ffi", "type_name")
pub fn type_name(value: Value) -> String
