defmodule Chronos.MixProject do
  use Mix.Project

  def project do
    [
      app: :chronos,
      version: "0.4.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      releases: releases(),
      deps: deps(),
      test_coverage: [tool: ExCoveralls]
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Chronos.Application, []}
    ]
  end

  defp releases do
    [
      chronos: [
        include_executables_for: [:unix],
        applications: [runtime_tools: :permanent]
      ]
    ]
  end

  defp deps do
    [
      {:rustler, "~> 0.37"},
      {:phoenix, "~> 1.7"},
      {:phoenix_pubsub, "~> 2.1"},
      {:phoenix_live_view, "~> 0.20"},
      {:phoenix_html, "~> 3.3"},
      {:plug_cowboy, "~> 2.6"},
      {:jason, "~> 1.4"},
      {:hammer, "~> 7.5"},
      {:remote_ip, "~> 1.3"},
      {:telemetry, "~> 1.0"},
      {:floki, ">= 0.30.0", only: :test},
      {:stream_data, "~> 1.1", only: :test},
      {:excoveralls, "~> 0.18", only: :test}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
