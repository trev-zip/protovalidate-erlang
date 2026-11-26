# Elixir projects call cel_expr's and protovalidate's Erlang modules
# directly. This project checks that they work from Elixir, with test.sh.
# The applications come from ERL_LIBS, not Hex, so that it builds offline.
defmodule Fixture.MixProject do
  use Mix.Project

  def project do
    [
      app: :fixture,
      version: "0.0.0",
      elixir: "~> 1.18",
      elixirc_options: [warnings_as_errors: true],
      deps: []
    ]
  end

  def application do
    [extra_applications: [:cel_expr, :protovalidate]]
  end
end
