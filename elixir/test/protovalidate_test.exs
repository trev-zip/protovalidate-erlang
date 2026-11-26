# protovalidate from Elixir: violations are the maps gpb decodes
# buf.validate.Violation into, with atom keys.
defmodule Fixture.ProtovalidateTest do
  use ExUnit.Case, async: true

  # protovalidate's test fixtures: example.v1.User and friends.
  @descriptors File.read!(Path.expand("../../protovalidate/test/proto/fixtures.binpb", __DIR__))

  setup_all do
    {:ok, provider} = :cel_expr_pb.provider(@descriptors)
    {:ok, validator} = :protovalidate.new(provider)
    {:ok, users} = :protovalidate.compile(validator, "example.v1.User")
    %{provider: provider, users: users}
  end

  # The encoding of the message a CEL message literal makes.
  defp encode(provider, literal) do
    {:ok, program} = :cel_expr.compile(literal, %{provider: provider})
    {:ok, message} = :cel_expr.eval(program, %{})
    :cel_expr_pb.encode(message)
  end

  test "valid", %{provider: provider, users: users} do
    encoded = encode(provider, "example.v1.User{name: 'ada', tags: ['a']}")
    assert :protovalidate.validate(users, encoded) == :ok
  end

  test "violations", %{provider: provider, users: users} do
    encoded = encode(provider, "example.v1.User{name: 'ada', tags: ['ok', 'long']}")

    assert {:error, {:validation, [violation]}} = :protovalidate.validate(users, encoded)

    assert %{
             rule_id: "string.max_len",
             message: "must be at most 3 characters",
             field: %{
               elements: [
                 %{field_name: "tags", field_type: :TYPE_STRING, subscript: {:index, 1}}
               ]
             }
           } = violation
  end

  test "unknown types" do
    {:ok, validator} = :protovalidate.new(@descriptors)
    assert {:error, _} = :protovalidate.compile(validator, "example.v1.Nope")
  end
end
