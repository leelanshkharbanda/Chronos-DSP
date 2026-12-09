defmodule Chronos.ExportTest do
  use ExUnit.Case, async: true

  alias Chronos.Export

  @metrics_header "tick,time_s,rx_id,path_count,received_power,ber"
  @metrics_v2_header @metrics_header <>
                       ",link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi"
  @metrics_v3_header @metrics_v2_header <> ",rx_power_dbm,noise_power_dbm,snr_db"

  test "metrics CSV starts with the exact header" do
    assert Export.metrics_csv([], 1) ==
             "tick,time_s,rx_id,path_count,received_power,ber\n"
  end

  test "metrics CSV formats a complete row with BER precision" do
    metric = %{
      tick: 7,
      time_s: 1.25,
      rx_id: "rx1",
      path_count: 3,
      received_power: -12.5,
      ber: 0.000001234567
    }

    assert Export.metrics_csv([metric], 1) ==
             "tick,time_s,rx_id,path_count,received_power,ber\n" <>
               "7.000000,1.250000,rx1,3.000000,-12.500000,0.000001234567\n"
  end

  test "metrics CSV defaults missing timing fields and a nil receiver id" do
    metric = %{path_count: 2, received_power: 0.5, ber: 0.25}

    assert Export.metrics_csv([metric], 1) ==
             "tick,time_s,rx_id,path_count,received_power,ber\n" <>
               "0.000000,0.000000,,2.000000,0.500000,0.250000000000\n"

    assert Export.metrics_csv([Map.put(metric, :rx_id, nil)], 1) =~ ",,"
  end

  test "metrics CSV escapes receiver ids containing CSV delimiters" do
    comma = Export.metrics_csv([%{rx_id: "rx,one"}], 1)
    assert comma =~ ~s(,"rx,one",)

    quote = Export.metrics_csv([%{rx_id: ~s(rx"one)}], 1)
    assert quote =~ ~s(,"rx""one",)
  end

  test "metrics CSV version 1 is the legacy column set" do
    metric = %{
      tick: 7,
      time_s: 1.25,
      rx_id: "rx1",
      path_count: 3,
      received_power: -12.5,
      ber: 0.000001234567
    }

    assert Export.metrics_csv([metric], 1) ==
             "tick,time_s,rx_id,path_count,received_power,ber\n" <>
               "7.000000,1.250000,rx1,3.000000,-12.500000,0.000001234567\n"
  end

  test "metrics CSV version 2 appends the link-budget header" do
    assert Export.metrics_csv([], 2) == @metrics_v2_header <> "\n"
  end

  test "metrics CSV version 2 appends link-budget values to each row" do
    metric = %{
      tick: 7,
      time_s: 1.25,
      rx_id: "rx1",
      path_count: 3,
      received_power: -12.5,
      ber: 0.000001234567,
      link_budget_mode: "physical",
      fspl_db: 81.5,
      tx_gain_dbi: 2.0,
      rx_gain_dbi: -1.5
    }

    assert Export.metrics_csv([metric], 2) ==
             @metrics_v2_header <>
               "\n7.000000,1.250000,rx1,3.000000,-12.500000,0.000001234567," <>
               "physical,81.500000,2.000000,-1.500000\n"
  end

  test "metrics CSV version 2 defaults missing link-budget fields" do
    assert Export.metrics_csv([%{path_count: 2}], 2) ==
             @metrics_v2_header <>
               "\n0.000000,0.000000,,2.000000,0.000000,0.000000000000," <>
               ",0.000000,0.000000,0.000000\n"
  end

  test "metrics CSV version 2 keeps the version 1 row as a positional prefix" do
    metric = %{
      tick: 1,
      time_s: 0.1,
      rx_id: "rx1",
      path_count: 1,
      received_power: 0.5,
      ber: 0.25,
      link_budget_mode: "normalized",
      fspl_db: 60.0,
      tx_gain_dbi: 0.0,
      rx_gain_dbi: 0.0
    }

    [v1_header, v1_row] = String.split(Export.metrics_csv([metric], 1), "\n", trim: true)
    [v2_header, v2_row] = String.split(Export.metrics_csv([metric], 2), "\n", trim: true)

    assert v2_header == v1_header <> ",link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi"
    assert String.starts_with?(v2_row, v1_row <> ",")
  end

  test "metrics CSV version 3 appends the power header" do
    assert Export.metrics_csv([], 3) == @metrics_v3_header <> "\n"
  end

  test "metrics CSV version 3 computes rx power and SNR in absolute mode" do
    metric = %{
      tick: 7,
      time_s: 1.25,
      rx_id: "rx1",
      path_count: 3,
      received_power: 1.0,
      ber: 0.000001234567,
      link_budget_mode: "absolute",
      fspl_db: 81.5,
      tx_gain_dbi: 2.0,
      rx_gain_dbi: -1.5,
      noise_power_dbm: -90.0
    }

    assert Export.metrics_csv([metric], 3) ==
             @metrics_v3_header <>
               "\n7.000000,1.250000,rx1,3.000000,1.000000,0.000001234567," <>
               "absolute,81.500000,2.000000,-1.500000,10.0,-90.0,100.0\n"
  end

  test "metrics CSV version 3 emits empty power fields outside absolute mode" do
    metric = %{
      tick: 7,
      received_power: 1.0,
      link_budget_mode: "normalized",
      noise_power_dbm: -90.0
    }

    [_header, row] = String.split(Export.metrics_csv([metric], 3), "\n", trim: true)
    assert String.ends_with?(row, ",,,")
  end

  test "metrics CSV version 3 emits empty power fields without a noise readout" do
    metric = %{tick: 7, received_power: 1.0, link_budget_mode: "absolute"}

    [_header, row] = String.split(Export.metrics_csv([metric], 3), "\n", trim: true)
    assert String.ends_with?(row, ",,,")
  end

  test "metrics CSV version 3 keeps the version 2 row as a positional prefix" do
    metric = %{
      tick: 1,
      time_s: 0.1,
      rx_id: "rx1",
      path_count: 1,
      received_power: 0.5,
      ber: 0.25,
      link_budget_mode: "absolute",
      fspl_db: 60.0,
      tx_gain_dbi: 0.0,
      rx_gain_dbi: 0.0,
      noise_power_dbm: -80.0
    }

    [v2_header, v2_row] = String.split(Export.metrics_csv([metric], 2), "\n", trim: true)
    [v3_header, v3_row] = String.split(Export.metrics_csv([metric], 3), "\n", trim: true)

    assert v3_header == v2_header <> ",rx_power_dbm,noise_power_dbm,snr_db"
    assert String.starts_with?(v3_row, v2_row <> ",")
  end

  test "metrics CSV rejects an unsupported version" do
    assert_raise ArgumentError, ~r/unsupported metrics CSV version: 4/, fn ->
      Export.metrics_csv([], 4)
    end
  end

  test "samples CSV contains the exact header and one formatted row" do
    assert Export.samples_csv([{1.5, -2.25}]) ==
             "index,re,im\n" <>
               "0,1.500000,-2.250000\n"
  end

  test "samples CSV with no samples contains only its header" do
    assert Export.samples_csv([]) == "index,re,im\n"
  end

  test "escape_field neutralizes spreadsheet formula prefixes" do
    for prefix <- ["=", "+", "-", "@"] do
      assert Export.escape_field(prefix <> "1+1") == "'" <> prefix <> "1+1"
    end

    assert Export.escape_field("\tcmd") == "'\tcmd"
    # CR is also an RFC 4180 quoting trigger, so the neutralized value is quoted.
    assert Export.escape_field("\rcmd") == "\"'\rcmd\""
  end

  test "metrics CSV does not emit a formula in a string field" do
    csv = Export.metrics_csv([%{rx_id: "=1+1"}], 1)
    refute csv =~ ",=1+1,"
    assert csv =~ ",'=1+1,"

    # Numeric fields use format_number/2 and must keep their negative sign.
    assert Export.metrics_csv([%{received_power: -12.5}], 1) =~ "-12.500000"
  end

  test "escape_field quotes and neutralizes formulas across strings, atoms, and lists" do
    assert Export.escape_field("plain") == "plain"
    assert Export.escape_field("one,two") == ~s("one,two")
    assert Export.escape_field(~s(say "hi")) == ~s("say ""hi""")
    assert Export.escape_field(nil) == ""
    assert Export.escape_field(:"=cmd") == "'=cmd"
    assert Export.escape_field(:"foo,bar") == ~s("foo,bar")
    assert Export.escape_field(~c"+1+1") == "'+1+1"
    assert Export.escape_field(-1.5) == "-1.5"
  end
end
