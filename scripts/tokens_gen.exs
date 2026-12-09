defmodule Chronos.Tokens do
  @moduledoc """
  Single-source palette generator for the Chronos-DSP UI.

  `scripts/tokens.json` is the only place palette values are authored. This
  module expands it into the four surfaces the UI consumes:

    * `priv/static/app.css`           - CSS custom properties on `:root`
    * `priv/static/js/shared.js`      - Canvas 2D palette (`COLORS`)
    * `priv/static/js/three_scene.js` - three.js palette (`SCENE3D_COLORS`)
    * `priv/static/js/dsp_charts.js`  - ECharts theme (`ECHARTS_THEME`)

  Each surface carries a generated region delimited by marker comments; only
  that region is rewritten and the rest of the file stays hand-maintained.

  * `mix tokens` regenerates every surface.
  * `mix run scripts/gen_tokens.exs --check` fails when a surface has drifted;
    `test/format/token_sync_test.exs` runs the same check in CI.
  """

  @tokens_json "scripts/tokens.json"

  @surfaces [
    %{path: "priv/static/app.css", kind: :css},
    %{path: "priv/static/js/shared.js", kind: :shared_js},
    %{path: "priv/static/js/three_scene.js", kind: :three_js},
    %{path: "priv/static/js/dsp_charts.js", kind: :echarts_js}
  ]

  # Canvas 2D palette keys consumed by sim_canvas.js and dsp_charts.js.
  # Every colour sim_canvas paints outside a generated block (label backplates,
  # hover rings, drag cue, badge, shadows) is exposed here so no hex/rgba
  # literal is hand-authored in the consumer files.
  @shared_keys [
    {"background", "bg.canvas"},
    {"deep", "bg.deep"},
    {"grid", "slate.a09"},
    {"gridStrong", "slate.a18"},
    {"wallFill", "slate.a22"},
    {"wallStroke", "slateLight.a85"},
    {"shadow", "slate.a35"},
    {"los", "accent.primary"},
    {"reflection", "accent.warm"},
    {"diffraction", "series.alt"},
    {"transmission", "series.pink"},
    {"statistical", "series.sky"},
    {"tx", "accent.primary"},
    {"rx", "accent.warm"},
    {"text", "text.canvas"},
    {"muted", "text.dim"},
    {"panel", "surface.overlay"},
    {"overlayBackdrop", "overlay.a85"},
    {"backdrop", "bg.a72"},
    {"backdropStrong", "bg.a92"},
    {"backdropMid", "bg.a88"},
    {"hoverStroke", "cyan.a85"},
    {"dragStroke", "primary.a70"},
    {"badgeStroke", "cyan.a40"},
    {"badgeText", "text.skyPale"},
    {"white", "base.white"}
  ]

  # three.js palette keys, emitted as numeric 0xRRGGBB literals.
  @three_keys [
    {"background", "bg.canvas"},
    {"grid", "border.subtle"},
    {"gridStrong", "border.slate"},
    {"wall", "neutral.slate"},
    {"wallEdge", "neutral.slateLight"},
    {"tx", "accent.primary"},
    {"rx", "accent.warm"},
    {"los", "accent.primary"},
    {"reflection", "accent.warm"},
    {"diffraction", "series.alt"},
    {"transmission", "series.pink"},
    {"statistical", "series.sky"}
  ]

  @doc """
  CLI entry point: regenerates on write, verifies on `--check`.
  """
  def main(argv) do
    root = File.cwd!()

    if "--check" in argv do
      case drift(root) do
        [] ->
          IO.puts("tokens: all generated surfaces are in sync with #{@tokens_json}")

        drift ->
          Enum.each(drift, fn {path, _expected, _actual} ->
            IO.puts("tokens: #{path} is out of date")
          end)

          IO.puts("tokens: run `mix tokens` to regenerate")
          System.halt(1)
      end
    else
      Enum.each(render_all(root), fn {path, content} ->
        File.write!(Path.join(root, path), content)
        IO.puts("tokens: wrote #{path}")
      end)
    end
  end

  @doc """
  Returns `{path, expected_content}` for every generated surface.
  """
  def render_all(root) do
    resolved = root |> load_tokens() |> resolve()

    Enum.map(@surfaces, fn %{path: path, kind: kind} ->
      content = File.read!(Path.join(root, path))
      body = render_body(kind, resolved)
      {path, replace_region!(content, start_marker(kind), end_marker(kind), body)}
    end)
  end

  @doc """
  Returns `{path, expected, actual}` for every surface that differs from what
  the token file generates. Empty means everything is in sync.
  """
  def drift(root) do
    root
    |> render_all()
    |> Enum.flat_map(fn {path, expected} ->
      actual = File.read!(Path.join(root, path))
      if actual == expected, do: [], else: [{path, expected, actual}]
    end)
  end

  @doc """
  Returns `{path, line_number, line}` for every palette literal (hex colour or
  `rgb()`/`rgba()` call) that lives outside a generated region.
  """
  def stray_literals(root) do
    ~r/#[0-9a-fA-F]{3,8}\b|rgba?\(/

    Enum.flat_map(@surfaces, fn %{path: path, kind: kind} ->
      start_marker = start_marker(kind)
      end_marker = end_marker(kind)

      root
      |> Path.join(path)
      |> File.read!()
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce({:outside, []}, fn {line, number}, {state, acc} ->
        cond do
          state == :outside and String.contains?(line, start_marker) ->
            {:inside, acc}

          state == :inside and String.contains?(line, end_marker) ->
            {:outside, acc}

          state == :inside ->
            {:inside, acc}

          Regex.match?(~r/#[0-9a-fA-F]{3,8}\b|rgba?\(/, line) ->
            {:outside, [{path, number, line} | acc]}

          true ->
            {:outside, acc}
        end
      end)
      |> elem(1)
      |> Enum.reverse()
    end)
  end

  @doc """
  Reads and decodes the token file.
  """
  def load_tokens(root) do
    root |> Path.join(@tokens_json) |> File.read!() |> Jason.decode!()
  end

  @doc """
  Expands `alphas` entries into `rgba()` strings against their base colour.
  """
  def resolve(%{"colors" => colors, "alphas" => alphas}) do
    resolved_alphas =
      Map.new(alphas, fn {name, [base, alpha]} ->
        {name, rgba(Map.fetch!(colors, base), alpha)}
      end)

    %{colors: colors, alphas: resolved_alphas}
  end

  defp render_body(:css, resolved) do
    colors =
      resolved.colors
      |> Enum.sort()
      |> Enum.map(fn {name, hex} -> "--#{kebab(name)}: #{hex};" end)

    alphas =
      resolved.alphas
      |> Enum.sort()
      |> Enum.map(fn {name, value} -> "--#{kebab(name)}: #{value};" end)

    Enum.join(colors ++ alphas, "\n")
  end

  defp render_body(:shared_js, resolved) do
    body =
      @shared_keys
      |> Enum.map(fn {key, token} -> "  #{key}: \"#{lookup!(resolved, token)}\"" end)
      |> Enum.join(",\n")

    "export const COLORS = {\n#{body}\n};"
  end

  defp render_body(:three_js, resolved) do
    body =
      @three_keys
      |> Enum.map(fn {key, token} -> "  #{key}: #{hex_number(lookup!(resolved, token))}" end)
      |> Enum.join(",\n")

    "const SCENE3D_COLORS = {\n#{body}\n};"
  end

  defp render_body(:echarts_js, resolved) do
    color = fn token -> lookup!(resolved, token) end

    """
    export const ECHARTS_THEME = {
      backgroundColor: "transparent",
      textStyle: {
        color: "#{color.("text.canvas")}",
        fontFamily: "ui-monospace, SFMono-Regular, monospace"
      },
      axis: {
        line: "#{color.("slate.a18")}",
        label: "#{color.("text.dim")}",
        splitLine: "#{color.("slate.a09")}"
      },
      tooltip: {
        backgroundColor: "#{color.("surface.tooltip")}",
        borderColor: "#{color.("border.tooltip")}",
        textStyle: { color: "#{color.("text.canvas")}", fontSize: 11 }
      },
      series: {
        constellation: "#{color.("accent.primary")}",
        waveform: "#{color.("accent.primary")}",
        spectrum: "#{color.("series.indigo")}",
        ber: "#{color.("accent.warm")}"
      },
      area: {
        constellation: "#{color.("cyan.a10")}",
        waveform: "#{color.("cyan.a10")}",
        spectrum: "#{color.("indigo.a10")}",
        ber: "#{color.("orange.a12")}"
      }
    };
    """
    |> String.trim_trailing()
  end

  defp start_marker(:css), do: "/* <generated: tokens> */"
  defp start_marker(_js), do: "// <generated: tokens>"
  defp end_marker(:css), do: "/* </generated: tokens> */"
  defp end_marker(_js), do: "// </generated: tokens>"

  defp replace_region!(content, start_marker, end_marker, body) do
    pattern = ~r/#{Regex.escape(start_marker)}.*?#{Regex.escape(end_marker)}/s

    case Regex.run(pattern, content, return: :index) do
      [{start, length}] ->
        region = binary_part(content, start, length)
        indent = line_indent(content, start)
        body = indent_lines(body, indent)
        # The start marker keeps the indentation already present in the file;
        # everything inside the region is rewritten with that same indent.
        replacement = start_marker <> "\n" <> body <> "\n" <> indent <> end_marker
        String.replace(content, region, replacement, global: false)

      nil ->
        raise "tokens: missing generated region #{start_marker} ... #{end_marker}"
    end
  end

  # Leading whitespace of the line containing `index`, so regeneration keeps
  # the marker comments at their original indentation.
  defp line_indent(content, index) do
    prefix = binary_part(content, 0, index)
    line = prefix |> String.split("\n") |> List.last()
    String.slice(line, 0, byte_size(line) - byte_size(String.trim_leading(line)))
  end

  defp indent_lines(body, ""), do: body

  defp indent_lines(body, indent) do
    body
    |> String.split("\n")
    |> Enum.map_join("\n", fn
      "" -> ""
      line -> indent <> line
    end)
  end

  defp lookup!(resolved, token) do
    Map.get(resolved.colors, token) || Map.get(resolved.alphas, token) ||
      raise "tokens: unknown token #{inspect(token)}"
  end

  defp rgba(hex, alpha) do
    {r, g, b} = rgb(hex)
    "rgba(#{r}, #{g}, #{b}, #{format_alpha(alpha)})"
  end

  defp hex_number(hex) do
    "0x" <> (hex |> String.trim_leading("#") |> String.downcase())
  end

  defp rgb(hex) do
    <<r::binary-size(2), g::binary-size(2), b::binary-size(2)>> =
      hex |> String.trim_leading("#") |> String.downcase()

    {String.to_integer(r, 16), String.to_integer(g, 16), String.to_integer(b, 16)}
  end

  defp format_alpha(alpha) when is_integer(alpha), do: format_alpha(alpha * 1.0)

  defp format_alpha(alpha) do
    alpha
    |> :erlang.float_to_binary([:compact, decimals: 4])
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
  end

  defp kebab(name) do
    name
    |> String.replace(~r/([a-z0-9])([A-Z])/, "\\1-\\2")
    |> String.replace(".", "-")
    |> String.downcase()
  end
end
