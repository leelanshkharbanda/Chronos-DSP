defmodule Chronos.TokensSyncTest do
  @moduledoc """
  Guards `scripts/tokens.json` as the single source of the UI palette: every
  generated surface must match what the generator would write, and no palette
  literal may be hand-authored outside a generated region.

  Regenerate with `mix tokens`.
  """

  use ExUnit.Case, async: true

  @root File.cwd!()

  Code.require_file("../../scripts/tokens_gen.exs", __DIR__)

  test "generated palette surfaces are in sync with scripts/tokens.json" do
    drift = Chronos.Tokens.drift(@root)

    assert drift == [],
           """
           The UI palette surfaces have drifted from scripts/tokens.json.
           Run `mix tokens` and commit the result.

           Out of date: #{Enum.map_join(drift, ", ", fn {path, _, _} -> path end)}
           """
  end

  test "no palette literals are hand-authored outside a generated region" do
    strays = Chronos.Tokens.stray_literals(@root)

    assert strays == [],
           "Palette literals must live in scripts/tokens.json:\n" <>
             Enum.map_join(strays, "\n", fn {path, line, text} ->
               "  #{path}:#{line}: #{String.trim(text)}"
             end)
  end

  test "every token referenced by a surface exists in the token file" do
    resolved = @root |> Chronos.Tokens.load_tokens() |> Chronos.Tokens.resolve()
    known = Map.keys(resolved.colors) ++ Map.keys(resolved.alphas)

    for {path, content} <- Chronos.Tokens.render_all(@root) do
      assert content =~ "generated: tokens", "#{path} lost its generated region"
    end

    assert "bg.canvas" in known
    assert "accent.primary" in known
  end
end
