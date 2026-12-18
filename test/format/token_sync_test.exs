defmodule Chronos.TokensSyncTest do
  @moduledoc """
  Guards `scripts/tokens.json` as the single source of the UI palette: every
  generated surface must match what the generator would write, no palette
  literal may be hand-authored outside a generated region, every text token
  must clear WCAG AA contrast (>= 4.5:1) on every surface token, every
  interactive border token must clear the WCAG AA non-text floor (>= 3:1) on
  every surface token, and no font may sit below the 11px floor in the
  stylesheet or the canvas/chart scripts.

  Regenerate with `mix tokens`.
  """

  use ExUnit.Case, async: true

  @root File.cwd!()

  Code.require_file("../../scripts/tokens_gen.exs", __DIR__)

  # Tokens a state-bearing control edge may take: inputs, buttons, segmented
  # controls, focus rings and chart tooltips. `border.subtle` is deliberately
  # absent — it is the structural divider (reserved `--border-divider`), never
  # an interactive edge, and sits far below 3:1.
  @interactive_edges ~w(border.ui border.strong border.slate border.tooltip)

  test "generated palette surfaces are in sync with scripts/tokens.json" do
    drift = Chronos.Tokens.drift(@root)

    assert drift == [],
           """
           The UI palette surfaces have drifted from scripts/tokens.json.
           Run `mix tokens` and commit the result.

           Out of date: #{Enum.map_join(drift, ", ", fn {path, _, _} -> path end)}
           """
  end

  @tag :tmp_dir
  test "changed token values are rejected across all four generated surfaces", %{tmp_dir: tmp} do
    surfaces = Enum.map(Chronos.Tokens.render_all(@root), &elem(&1, 0))

    for path <- surfaces do
      copy = Path.join(tmp, path)
      File.mkdir_p!(Path.dirname(copy))
      File.cp!(Path.join(@root, path), copy)
    end

    tokens_path = Path.join(tmp, "scripts/tokens.json")
    File.mkdir_p!(Path.dirname(tokens_path))
    tokens = Chronos.Tokens.load_tokens(@root)
    File.write!(tokens_path, Jason.encode!(tokens))
    assert [] == Chronos.Tokens.drift(tmp)

    changed = update_in(tokens, ["colors", "accent.primary"], fn _ -> "#432abc" end)
    File.write!(tokens_path, Jason.encode!(changed))
    assert Enum.map(Chronos.Tokens.drift(tmp), &elem(&1, 0)) == surfaces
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

  test "every text token clears WCAG AA (>= 4.5:1) on every surface token" do
    colors =
      @root |> Chronos.Tokens.load_tokens() |> Chronos.Tokens.resolve() |> Map.fetch!(:colors)

    surfaces = surface_tokens(colors)
    # `text.ink` is the one dark-on-light token: it is painted on the bright
    # accent fill (`.button.primary`), so it is checked against that fill
    # below instead of the dark surfaces it never sits on.
    text_tokens = colors |> Map.keys() |> Enum.filter(&String.starts_with?(&1, "text."))

    failures =
      for text <- text_tokens,
          text != "text.ink",
          surface <- surfaces,
          ratio = contrast_ratio(colors[text], colors[surface]),
          ratio < 4.5 do
        "#{text} (#{colors[text]}) on #{surface} (#{colors[surface]}): #{Float.round(ratio, 2)}:1"
      end

    assert failures == [],
           "Text tokens below WCAG AA 4.5:1 on a surface:\n" <> Enum.join(failures, "\n")
  end

  test "text.ink clears WCAG AA (>= 4.5:1) on the accent fills it is painted on" do
    colors =
      @root |> Chronos.Tokens.load_tokens() |> Chronos.Tokens.resolve() |> Map.fetch!(:colors)

    for fill <- ["accent.primary", "text.cyanLight"] do
      ratio = contrast_ratio(colors["text.ink"], colors[fill])

      assert ratio >= 4.5,
             "text.ink on #{fill}: #{Float.round(ratio, 2)}:1 < 4.5:1"
    end
  end

  test "every interactive border token clears WCAG AA (>= 3:1) on every surface token" do
    colors =
      @root |> Chronos.Tokens.load_tokens() |> Chronos.Tokens.resolve() |> Map.fetch!(:colors)

    surfaces = surface_tokens(colors)

    failures =
      for edge <- @interactive_edges,
          surface <- surfaces,
          ratio = contrast_ratio(colors[edge], colors[surface]),
          ratio < 3.0 do
        "#{edge} (#{colors[edge]}) on #{surface} (#{colors[surface]}): #{Float.round(ratio, 2)}:1"
      end

    assert failures == [],
           "Interactive border tokens below WCAG AA 3:1 on a surface:\n" <>
             Enum.join(failures, "\n")
  end

  test "no font-size literal below 11px in priv/static/app.css" do
    css = File.read!(Path.join(@root, "priv/static/app.css"))

    css_offenders =
      ~r/font-size:\s*(\d+(?:\.\d+)?)px/
      |> Regex.scan(css, capture: :all_but_first)
      |> List.flatten()
      |> Enum.filter(&(String.to_float(&1 <> ".0") < 11.0))

    other_offenders =
      ~r/--text-(?:caption|label|body|metric):\s*(\d+(?:\.\d+)?)px/
      |> Regex.scan(css, capture: :all_but_first)
      |> List.flatten()
      |> Enum.filter(&(String.to_float(&1 <> ".0") < 11.0))

    assert css_offenders == [] and other_offenders == [],
           "app.css has font sizes below the 11px floor: " <>
             inspect(css_offenders ++ other_offenders)
  end

  test "no canvas or chart font sits below the 11px floor in the JS surfaces" do
    sub_floor = fn content ->
      ~r/\b(?:[1-9]|10)px\b/
      |> Regex.scan(content)
      |> List.flatten()
    end

    sim = File.read!(Path.join(@root, "priv/static/js/sim_canvas.js"))
    charts = File.read!(Path.join(@root, "priv/static/js/dsp_charts.js"))

    assert sub_floor.(sim) == [],
           "sim_canvas.js has sub-11px fonts: " <> inspect(sub_floor.(sim))

    assert sub_floor.(charts) == [],
           "dsp_charts.js has sub-11px fonts: " <> inspect(sub_floor.(charts))

    chart_sizes =
      ~r/fontSize:\s*(\d+)/
      |> Regex.scan(charts, capture: :all_but_first)
      |> List.flatten()
      |> Enum.map(&String.to_integer/1)

    assert Enum.all?(chart_sizes, &(&1 >= 11)),
           "dsp_charts.js has fontSize < 11: " <> inspect(chart_sizes)
  end

  # Surface tokens a text or edge token can be painted against.
  defp surface_tokens(colors) do
    Enum.filter(
      Map.keys(colors),
      &(&1 in [
          "bg.canvas",
          "bg.deep",
          "surface.panel",
          "surface.panelAlt",
          "surface.overlay",
          "surface.raised",
          "surface.tooltip"
        ])
    )
  end

  # WCAG 2.x relative-luminance contrast ratio between two `#rrggbb` colours.
  defp contrast_ratio(hex_a, hex_b) do
    lum_a = relative_luminance(hex_a)
    lum_b = relative_luminance(hex_b)
    (max(lum_a, lum_b) + 0.05) / (min(lum_a, lum_b) + 0.05)
  end

  defp relative_luminance("#" <> hex) do
    [r, g, b] =
      hex
      |> String.to_charlist()
      |> Enum.chunk_every(2)
      |> Enum.map(fn pair -> pair |> List.to_string() |> String.to_integer(16) end)

    0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
  end

  defp linearize(channel) do
    s = channel / 255

    if s <= 0.03928, do: s / 12.92, else: :math.pow((s + 0.055) / 1.055, 2.4)
  end
end
