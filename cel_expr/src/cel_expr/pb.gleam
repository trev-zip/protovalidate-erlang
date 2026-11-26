//// Protobuf messages, read from their encoding with the descriptors of an
//// encoded `FileDescriptorSet` (`protoc --include_imports
//// --descriptor_set_out`, or `buf build -o`), so that any protobuf
//// library's messages work: a message's fields are indexed in one pass and
//// decoded only when an expression reads them.
////
//// ```gleam
//// let assert Ok(provider) = pb.provider(descriptor_set)
//// let assert Ok(user) = pb.message(provider, "example.v1.User", encoded)
//// let env = env.new() |> env.provider(provider)
//// ```

import cel_expr/value.{type Value}

/// The descriptors of a `FileDescriptorSet`'s types, which give an
/// environment its messages and enums.
pub type Provider

/// A provider of the types in an encoded `FileDescriptorSet`.
@external(erlang, "cel_expr_pb", "provider")
pub fn provider(descriptor_set: BitArray) -> Result(Provider, String)

/// An encoded message of the type `type_name`, as a `value.Message`.
@external(erlang, "cel_expr_pb", "message")
pub fn message(
  provider: Provider,
  type_name: String,
  encoded: BitArray,
) -> Result(Value, String)

/// The encoding of a message a provider made, or an error for any other
/// value.
@external(erlang, "cel_expr_gleam_ffi", "encode")
pub fn encode(message: Value) -> Result(BitArray, Nil)
