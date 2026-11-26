//// CEL types, which declare the types of an environment's variables and of
//// its custom functions' overloads (see `cel_expr/env`), so that
//// expressions are type-checked as they compile.

/// A CEL type.
pub type Type {
  Int
  Uint
  Double
  Bool
  String
  Bytes
  /// The type of `null`.
  Null
  /// Any type, checked as the expression is evaluated.
  Dyn
  /// `google.protobuf.Any`.
  Any
  Timestamp
  Duration
  List(element: Type)
  Map(key: Type, value: Type)
  /// A protobuf message type, by full name, such as `example.v1.User`,
  /// which the environment's provider knows.
  Message(name: String)
  /// A protobuf wrapper of a primitive type, such as
  /// `google.protobuf.Int64Value` for `Wrapper(Int)`, which `null` can also
  /// be assigned to.
  Wrapper(Type)
  /// The type of types, whose values are the given type.
  TypeOf(Type)
  /// A type parameter of an overload, by name, which the arguments' types
  /// bind: `List(Param("T"))` to `Param("T")` is a function from a list to
  /// its elements' type.
  Param(name: String)
  /// An abstract type with type parameters, such as `optional_type(int)`.
  Opaque(name: String, parameters: List(Type))
}

/// The optional extension's `optional_type` of a type.
pub fn optional(of type_: Type) -> Type {
  Opaque("optional_type", [type_])
}
