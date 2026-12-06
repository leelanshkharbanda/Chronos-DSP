defmodule Chronos.ExportPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Chronos.Export

  @formula_prefixes ["=", "+", "-", "@", "\t", "\r"]
  @metrics_header "tick,time_s,rx_id,path_count,received_power,ber"

  property "escape_field neutralizes arbitrary binaries starting with formula prefixes" do
    check all(
            prefix <- StreamData.member_of(@formula_prefixes),
            rest <- StreamData.string(:printable, max_length: 32)
          ) do
      escaped = Export.escape_field(prefix <> rest)

      unquoted =
        if String.starts_with?(escaped, "\"") do
          escaped |> String.slice(1..-2//1) |> String.replace("\"\"", "\"")
        else
          escaped
        end

      assert String.starts_with?(unquoted, "'" <> prefix)
    end
  end

  property "version 2 keeps the version 1 legacy prefix positionally" do
    check all(metrics <- StreamData.list_of(metric(), max_length: 5)) do
      v1 = Export.metrics_csv(metrics)
      v2 = Export.metrics_csv(metrics, 2)

      assert String.starts_with?(v2, @metrics_header <> ",")

      [v1_header | v1_rows] = String.split(v1, "\n", trim: true)
      [v2_header | v2_rows] = String.split(v2, "\n", trim: true)

      assert String.starts_with?(v2_header, v1_header)
      assert length(v1_rows) == length(v2_rows)

      for {v1_row, v2_row} <- Enum.zip(v1_rows, v2_rows) do
        assert String.starts_with?(v2_row, v1_row <> ",")
      end
    end
  end

  defp metric do
    StreamData.fixed_map(%{
      tick: StreamData.integer(0..100_000),
      time_s: StreamData.float(min: 0.0),
      rx_id: StreamData.string(:alphanumeric, max_length: 8),
      path_count: StreamData.integer(0..100),
      received_power: StreamData.float(),
      ber: StreamData.float(min: 0.0, max: 1.0),
      link_budget_mode: StreamData.member_of(["normalized", "physical", "absolute"]),
      fspl_db: StreamData.float(min: 0.0),
      tx_gain_dbi: StreamData.float(min: -10.0, max: 30.0),
      rx_gain_dbi: StreamData.float(min: -10.0, max: 30.0)
    })
  end
end
