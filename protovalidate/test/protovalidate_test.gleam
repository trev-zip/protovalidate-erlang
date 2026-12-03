//// The Gleam binding: compiling a type's rules, checking messages that
//// keep and break them, violations as records and as strings, rules that
//// cannot be checked, and regular expression backends.

import cel_expr/env
import cel_expr/pb.{type Provider}
import cel_expr/program
import gleam/dict
import gleam/dynamic.{type Dynamic}
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import protovalidate/validator
import protovalidate/violation.{FieldPathElement, Violation}

/// Runs this module's tests. gleeunit.main() would run every module in
/// test/, the eunit tests too, which rebar3 runs.
pub fn main() -> Nil {
  run_tests()
}

@external(erlang, "protovalidate_gleam_test_ffi", "run_tests")
fn run_tests() -> Nil

@external(erlang, "file", "read_file")
fn read_file(path: String) -> Result(BitArray, Dynamic)

fn provider() -> Provider {
  let assert Ok(descriptors) = read_file("test/proto/fixtures.binpb")
  let assert Ok(provider) = pb.provider(descriptors)
  provider
}

/// The encoding of the message a CEL message literal makes.
fn encode(provider: Provider, literal: String) -> BitArray {
  let env = env.new() |> env.provider(provider)
  let assert Ok(program) = program.compile(literal, env)
  let assert Ok(message) = program.eval(program, dict.new())
  let assert Ok(encoded) = pb.encode(message)
  encoded
}

fn validate(type_name: String, literal: String) {
  let provider = provider()
  let assert Ok(compiled) =
    validator.compile(validator.from_provider(provider), type_name)
  validator.validate(compiled, encode(provider, literal))
}

pub fn valid_test() {
  validate("example.v1.User", "example.v1.User{name: 'ada', tags: ['a']}")
  |> should.equal(Ok(Nil))
}

pub fn violation_test() {
  let assert Error(validator.Invalid([violation])) =
    validate("example.v1.User", "example.v1.User{name: '', email: 'a@b.c'}")
  violation
  |> should.equal(Violation(
    field: [
      FieldPathElement(
        field_number: 1,
        field_name: "name",
        field_type: Some(violation.TypeString),
        key_type: None,
        value_type: None,
        subscript: None,
      ),
    ],
    rule: [
      FieldPathElement(
        field_number: 14,
        field_name: "string",
        field_type: Some(violation.TypeMessage),
        key_type: None,
        value_type: None,
        subscript: None,
      ),
      FieldPathElement(
        field_number: 2,
        field_name: "min_len",
        field_type: Some(violation.TypeUint64),
        key_type: None,
        value_type: None,
        subscript: None,
      ),
    ],
    rule_id: "string.min_len",
    message: "must be at least 1 characters",
    for_key: False,
  ))
  violation.to_string(violation)
  |> should.equal("name: must be at least 1 characters")
}

pub fn subscript_test() {
  let assert Error(validator.Invalid([tag, score])) =
    validate(
      "example.v1.User",
      "example.v1.User{name: 'ada', tags: ['ok', 'long'], scores: {'a\"\\n': -1}}",
    )
  violation.to_string(tag)
  |> should.equal("tags[1]: must be at most 3 characters")
  let assert [
    FieldPathElement(subscript: Some(violation.StringKey("a\"\n")), ..),
  ] = score.field
  violation.field_path(score.field) |> should.equal("scores[\"a\\\"\\n\"]")
}

pub fn new_test() {
  let assert Ok(descriptors) = read_file("test/proto/fixtures.binpb")
  let assert Ok(validator) = validator.new(descriptors)
  let assert Ok(_) = validator.compile(validator, "example.v1.NoRules")
  let assert Error(_) = validator.compile(validator, "example.v1.Nope")
  let assert Error(_) = validator.new(<<1, 2, 3>>)
}

pub fn has_rules_test() {
  let validator = validator.from_provider(provider())
  let has_rules = fn(type_name) {
    let assert Ok(compiled) = validator.compile(validator, type_name)
    validator.has_rules(compiled)
  }
  has_rules("example.v1.User") |> should.be_true
  has_rules("example.v1.Account") |> should.be_true
  has_rules("example.v1.BadRule") |> should.be_true
  has_rules("example.v1.NoRules") |> should.be_false
  has_rules("example.v1.Bundle") |> should.be_false
}

pub fn compilation_error_test() {
  let assert Error(validator.Compilation(_)) =
    validate("example.v1.BadRule", "example.v1.BadRule{value: 'x'}")
}

pub fn runtime_error_test() {
  let provider = provider()
  let assert Ok(compiled) =
    validator.compile(validator.from_provider(provider), "example.v1.User")
  let assert Error(validator.Runtime(_)) =
    validator.validate(compiled, <<0xFF, 0xFF>>)
}

pub fn regex_test() {
  let provider = provider()
  let assert Ok(descriptors) = read_file("test/proto/fixtures.binpb")
  let assert Ok(validator) = validator.new_with_regex(descriptors, env.Re)
  let assert Ok(compiled) = validator.compile(validator, "example.v1.Words")
  validator.validate(compiled, encode(provider, "example.v1.Words{text: 'a!'}"))
  |> should.not_equal(Ok(Nil))

  // RE2 runs through the re2 package, which only some builds have: without
  // it, there is no validator.
  case validator.from_provider_with_regex(provider, env.Re2) {
    Ok(validator) -> {
      let assert Ok(compiled) = validator.compile(validator, "example.v1.Words")
      validator.validate(
        compiled,
        encode(provider, "example.v1.Words{text: 'some words'}"),
      )
      |> should.equal(Ok(Nil))
    }
    Error(message) ->
      message
      |> string.starts_with("the re2 regex backend needs the re2 package")
      |> should.be_true
  }
}
