//// Violations: the rules a message broke, as `buf.validate.Violation`
//// describes them. The types match TrevRPC's `trevrpc/violations`, so a
//// violation here is one there too.
////
//// Unset fields are their zero values: an empty string or list, `False`, 0
//// or `None`.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

/// A broken rule: the path of the field it applies to (empty for a rule on
/// the message itself), the path of the rule within `buf.validate`'s rules,
/// its ID, a message saying what broke it, and, for a rule on a map field,
/// whether it applies to the key rather than the value.
pub type Violation {
  Violation(
    field: List(FieldPathElement),
    rule: List(FieldPathElement),
    rule_id: String,
    message: String,
    for_key: Bool,
  )
}

/// One step of a field path: a field, with the index or key of a repeated
/// or map field's item.
pub type FieldPathElement {
  FieldPathElement(
    field_number: Int,
    field_name: String,
    field_type: Option(FieldType),
    key_type: Option(FieldType),
    value_type: Option(FieldType),
    subscript: Option(Subscript),
  )
}

/// A `google.protobuf.FieldDescriptorProto.Type`.
pub type FieldType {
  TypeDouble
  TypeFloat
  TypeInt64
  TypeUint64
  TypeInt32
  TypeFixed64
  TypeFixed32
  TypeBool
  TypeString
  TypeGroup
  TypeMessage
  TypeBytes
  TypeUint32
  TypeEnum
  TypeSfixed32
  TypeSfixed64
  TypeSint32
  TypeSint64
  /// A value the type does not define.
  UnknownType(Int)
}

/// The item of a repeated or map field a path element names.
pub type Subscript {
  Index(Int)
  BoolKey(Bool)
  IntKey(Int)
  UintKey(Int)
  StringKey(String)
}

/// A violation as protovalidate prints it: its field path, then its
/// message, or its rule ID in brackets when it has no message, such as
/// `tags[1]: must be at most 3 characters`.
pub fn to_string(violation: Violation) -> String {
  let path = case field_path(violation.field) {
    "" -> ""
    path -> path <> ": "
  }
  case violation.message, violation.rule_id {
    "", "" -> path <> "[unknown]"
    "", rule_id -> path <> "[" <> rule_id <> "]"
    message, _ -> path <> message
  }
}

/// A field path as protovalidate prints it, such as `items[0].name`.
pub fn field_path(elements: List(FieldPathElement)) -> String {
  elements
  |> list.map(fn(element) {
    element.field_name <> subscript_string(element.subscript)
  })
  |> string.join(".")
}

fn subscript_string(subscript: Option(Subscript)) -> String {
  case subscript {
    None -> ""
    Some(Index(i)) | Some(IntKey(i)) | Some(UintKey(i)) ->
      "[" <> int.to_string(i) <> "]"
    Some(BoolKey(True)) -> "[true]"
    Some(BoolKey(False)) -> "[false]"
    Some(StringKey(key)) -> "[" <> quote(key) <> "]"
  }
}

/// A string as Go's `strconv.Quote` prints it, which protovalidate uses,
/// except that every code point from U+0080 up counts as printable.
fn quote(s: String) -> String {
  let escaped =
    s
    |> string.to_utf_codepoints
    |> list.map(fn(codepoint) { escape(string.utf_codepoint_to_int(codepoint)) })
    |> string.concat
  "\"" <> escaped <> "\""
}

fn escape(c: Int) -> String {
  case c {
    0x22 -> "\\\""
    0x5C -> "\\\\"
    0x07 -> "\\a"
    0x08 -> "\\b"
    0x0C -> "\\f"
    0x0A -> "\\n"
    0x0D -> "\\r"
    0x09 -> "\\t"
    0x0B -> "\\v"
    _ if c < 0x20 || c == 0x7F -> {
      let hex = string.lowercase(int.to_base16(c))
      "\\x" <> string.pad_start(hex, 2, "0")
    }
    _ -> {
      let assert Ok(codepoint) = string.utf_codepoint(c)
      string.from_utf_codepoints([codepoint])
    }
  }
}
