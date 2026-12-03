//// Checking protobuf messages against the `buf.validate` rules of their
//// descriptors. Messages are checked in their encoded form, described by
//// a `FileDescriptorSet` that includes `buf/validate/validate.proto`
//// (`protoc --include_imports --descriptor_set_out`, or `buf build -o`), so
//// any protobuf library's messages can be checked. A message type's rules
//// are compiled once, and checking a message decodes only the fields its
//// rules read:
////
//// ```gleam
//// let assert Ok(validator) = validator.new(descriptor_set)
//// let assert Ok(users) = validator.compile(validator, "example.v1.User")
//// case validator.validate(users, encoded) {
////   Ok(Nil) -> "valid"
////   Error(validator.Invalid([violation, ..])) -> violation.to_string(violation)
////   Error(_) -> "rules that cannot be checked"
//// }
//// ```
////
//// Patterns run on OTP's `re` unless a validator says otherwise: as they
//// often match what a peer sends, `new_with_regex(descriptor_set, env.Re2)`
//// runs them on RE2, in time linear in what they match, through the `re2`
//// package, which an application that wants it depends on.

import cel_expr/env.{type Regex}
import cel_expr/pb.{type Provider}
import protovalidate/violation.{type Violation}

/// The rules of the types in a `FileDescriptorSet`.
pub type Validator

/// The compiled rules of a message type, and of the types it contains.
pub type Compiled

/// Why a message failed its check.
pub type Error {
  /// It broke these rules.
  Invalid(List(Violation))
  /// A rule it reached cannot be compiled, such as a CEL expression that
  /// does not parse.
  Compilation(String)
  /// A rule failed to evaluate, or the message does not decode.
  Runtime(String)
}

/// A validator of the types in an encoded `FileDescriptorSet`.
@external(erlang, "protovalidate", "new")
pub fn new(descriptor_set: BitArray) -> Result(Validator, String)

/// A validator of the types in an encoded `FileDescriptorSet`, whose
/// patterns run on `regex`. `env.Re2` needs the `re2` package, without
/// which this fails.
@external(erlang, "protovalidate_gleam_ffi", "new_with_regex")
pub fn new_with_regex(
  descriptor_set: BitArray,
  regex: Regex,
) -> Result(Validator, String)

/// A validator of a provider's types, which shares its descriptors with
/// the CEL environments it gives messages to.
@external(erlang, "protovalidate_gleam_ffi", "from_provider")
pub fn from_provider(provider: Provider) -> Validator

/// A validator of a provider's types, whose patterns run on `regex`, as
/// `new_with_regex`'s do.
@external(erlang, "protovalidate_gleam_ffi", "new_with_regex")
pub fn from_provider_with_regex(
  provider: Provider,
  regex: Regex,
) -> Result(Validator, String)

/// Compiles the rules of the message type `type_name`, such as
/// `example.v1.User`, and of the types it contains.
@external(erlang, "protovalidate", "compile")
pub fn compile(
  validator: Validator,
  type_name: String,
) -> Result(Compiled, String)

/// Whether a compiled type has any rules to check, its own or those of the
/// types it contains. Without any, `validate` passes every message without
/// decoding it, so a caller can skip checking the type's messages
/// altogether. A rule that cannot be compiled is a rule to check, as it
/// fails the messages that reach it.
@external(erlang, "protovalidate", "has_rules")
pub fn has_rules(compiled: Compiled) -> Bool

/// Checks an encoded message of a compiled type.
@external(erlang, "protovalidate_gleam_ffi", "validate")
pub fn validate(compiled: Compiled, encoded: BitArray) -> Result(Nil, Error)
