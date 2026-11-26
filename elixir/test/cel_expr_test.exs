# cel_expr from Elixir: environments are maps with atom keys, variables and
# activations maps with string keys, and values Elixir's own terms, with
# tuples for the types Elixir has no term for (see :cel_expr_value).
defmodule Fixture.CelExprTest do
  use ExUnit.Case, async: true

  test "compiles and evaluates" do
    {:ok, program} = :cel_expr.compile("size(name) > 0 && name.startsWith('a')")
    assert :cel_expr.eval(program, %{"name" => "abc"}) == {:ok, true}
    assert :cel_expr.eval(program, %{}) == {:error, "no such attribute: name"}
  end

  test "values" do
    {:ok, program} = :cel_expr.compile("[1u, 2.5, b'a', {'k': null}, duration('1s'), 1.0/0.0]")

    assert :cel_expr.eval(program, %{}) ==
             {:ok,
              [
                {:uint, 1},
                2.5,
                {:bytes, "a"},
                %{"k" => :null},
                {:duration, 1_000_000_000},
                :infinity
              ]}
  end

  test "type-checks with declared variables" do
    env = %{variables: %{"name" => :string, "ids" => {:list, :int}}}
    {:ok, program} = :cel_expr.compile("size(name) + ids[0]", env)
    assert :cel_expr.eval(program, %{"name" => "ab", "ids" => [40]}) == {:ok, 42}

    assert {:error, [%{message: message, location: {1, 11}}]} =
             :cel_expr.compile("size(name) > 'a'", env)

    assert message == "found no matching overload for '_>_' applied to '(int, string)'"
  end

  test "formats errors as cel-go does" do
    {:error, [error]} = :cel_expr.compile("a +")

    assert :cel_expr.format_error("a +", error) ==
             "ERROR: <input>:1:4: Syntax error: mismatched input '<EOF>' expecting an expression\n | a +\n | ...^"
  end

  test "custom functions" do
    env = %{
      variables: %{"name" => :string},
      function_types: %{{"shout", :receiver} => [{[:string], :string}]},
      functions: %{
        {"shout", :receiver} => fn
          [""] -> :cel_expr.error("nothing to shout")
          [name] when is_binary(name) -> name <> "!"
        end
      }
    }

    {:ok, program} = :cel_expr.compile("name.shout()", env)
    assert :cel_expr.eval(program, %{"name" => "hi"}) == {:ok, "hi!"}
    assert :cel_expr.eval(program, %{"name" => ""}) == {:error, "nothing to shout"}

    # Arguments a function has no clause for are a missing overload.
    {:ok, unchecked} = :cel_expr.compile("1.shout()", Map.delete(env, :variables))
    assert :cel_expr.eval(unchecked, %{}) == {:error, "no such overload: shout(int)"}
  end

  test "extensions" do
    env = %{extensions: [:strings, :math, :optional], variables: %{"m" => {:map, :string, :int}}}
    {:ok, program} = :cel_expr.compile("m.?a.orValue(math.greatest(1, 2)) + 'x'.size()", env)
    assert :cel_expr.eval(program, %{"m" => %{}}) == {:ok, 3}
  end
end
