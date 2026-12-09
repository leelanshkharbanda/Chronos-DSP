defmodule Chronos.Export do
  @moduledoc """
  CSV export helpers for simulation results.
  """

  @metrics_header_v1 "tick,time_s,rx_id,path_count,received_power,ber"
  @metrics_header_v2 @metrics_header_v1 <>
                       ",link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi"
  @metrics_header_v3 @metrics_header_v2 <> ",rx_power_dbm,noise_power_dbm,snr_db"
  @metrics_versions [1, 2, 3]
  @samples_header "index,re,im"

  @doc """
  Formats simulation metric maps as CSV.

  `version` selects the column contract. Version `1` (the default) is the
  legacy column set, byte-identical to the original export. Version `2`
  appends the link-budget columns
  `link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi` after the legacy ones,
  so a consumer can still read the version 1 prefix positionally. Unknown
  versions raise `ArgumentError`.

  Rows are emitted in input order. Missing ticks and times default to zero,
  a missing receiver id is emitted as an empty field, and missing link-budget
  fields default to an empty mode and zero decibels.
  """
  @spec metrics_csv(list(map()), 1 | 2 | 3) :: String.t()
  def metrics_csv(metrics, version \\ 1) when is_list(metrics) do
    header = metrics_header(version)

    rows =
      Enum.map(metrics, fn metric ->
        [metrics_row(metric), version_fields(metric, version), "\n"]
      end)

    IO.iodata_to_binary([header, "\n", rows])
  end

  defp metrics_header(1), do: @metrics_header_v1
  defp metrics_header(2), do: @metrics_header_v2
  defp metrics_header(3), do: @metrics_header_v3

  defp metrics_header(version) do
    raise ArgumentError,
          "unsupported metrics CSV version: #{inspect(version)}; expected one of " <>
            Enum.join(@metrics_versions, ", ")
  end

  defp metrics_row(metric) do
    tick = metric_value(metric, :tick, 0)
    time_s = metric_value(metric, :time_s, 0.0)
    rx_id = metric_value(metric, :rx_id, nil)
    path_count = metric_value(metric, :path_count, 0)
    received_power = metric_value(metric, :received_power, 0.0)
    ber = metric_value(metric, :ber, 0.0)

    [
      format_number(tick, 6),
      ",",
      format_number(time_s, 6),
      ",",
      escape_field(rx_id),
      ",",
      format_number(path_count, 6),
      ",",
      format_number(received_power, 6),
      ",",
      format_number(ber, 12)
    ]
  end

  defp version_fields(_metric, 1), do: []

  defp version_fields(metric, 2) do
    [
      ",",
      escape_field(metric_value(metric, :link_budget_mode, nil)),
      ",",
      format_number(metric_value(metric, :fspl_db, 0.0), 6),
      ",",
      format_number(metric_value(metric, :tx_gain_dbi, 0.0), 6),
      ",",
      format_number(metric_value(metric, :rx_gain_dbi, 0.0), 6)
    ]
  end

  defp version_fields(metric, 3) do
    {rx_power_dbm, noise_power_dbm, snr_db} = v3_power_fields(metric)

    version_fields(metric, 2) ++
      [
        ",",
        escape_field(rx_power_dbm),
        ",",
        escape_field(noise_power_dbm),
        ",",
        escape_field(snr_db)
      ]
  end

  defp v3_power_fields(metric) do
    mode = metric_value(metric, :link_budget_mode, nil)
    received_power = Map.get(metric, :received_power)
    noise_power_dbm = Map.get(metric, :noise_power_dbm)

    if mode == "absolute" and is_number(received_power) and received_power > 0 and
         is_number(noise_power_dbm) do
      rx_dbm = 10.0 + 10.0 * :math.log10(received_power)
      {rx_dbm, noise_power_dbm, rx_dbm - noise_power_dbm}
    else
      {"", "", ""}
    end
  end

  @doc """
  Formats complex receiver samples as CSV.

  The sample index is zero-based and both components use six decimal places.
  """
  @spec samples_csv(list({float(), float()})) :: String.t()
  def samples_csv(samples) when is_list(samples) do
    rows =
      samples
      |> Enum.with_index()
      |> Enum.map(fn {{re, im}, index} ->
        [
          Integer.to_string(index),
          ",",
          format_number(re, 6),
          ",",
          format_number(im, 6),
          "\n"
        ]
      end)

    IO.iodata_to_binary([@samples_header, "\n", rows])
  end

  @doc """
  Escapes one value for use as a CSV field.

  Strings only need quoting when they contain a comma, quote, or line break.
  Embedded quotes are doubled as required by RFC 4180. Leading spreadsheet
  formula characters (`=`, `+`, `-`, `@`, tab, CR) are prefixed with an
  apostrophe so a spreadsheet cannot evaluate the field as a formula.

  Numeric fields are formatted separately and keep their sign.
  """
  @spec escape_field(term()) :: String.t()
  def escape_field(nil), do: ""

  def escape_field(value) when is_binary(value) do
    value = neutralize_formula(value)

    if String.contains?(value, [",", "\"", "\n", "\r"]) do
      "\"" <> String.replace(value, "\"", "\"\"") <> "\""
    else
      value
    end
  end

  def escape_field(value) when is_number(value), do: to_string(value)
  def escape_field(value) when is_atom(value), do: value |> Atom.to_string() |> escape_field()

  def escape_field(value) when is_list(value) do
    text =
      try do
        List.to_string(value)
      rescue
        ArgumentError -> inspect(value)
      end

    escape_field(text)
  end

  def escape_field(value), do: value |> inspect() |> escape_field()

  defp neutralize_formula(<<first, _::binary>> = value)
       when first in [?=, ?+, ?-, ?@, ?\t, ?\r],
       do: "'" <> value

  defp neutralize_formula(value), do: value

  defp metric_value(metric, key, default) do
    case Map.get(metric, key, default) do
      nil -> default
      value -> value
    end
  end

  defp format_number(value, decimals) when is_integer(value) do
    :erlang.float_to_binary(value * 1.0, decimals: decimals)
  end

  defp format_number(value, decimals) when is_float(value) do
    :erlang.float_to_binary(value, decimals: decimals)
  end

  defp format_number(value, _decimals), do: escape_field(value)
end
