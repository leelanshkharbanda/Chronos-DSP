defmodule Chronos.RunStateTest do
  use ExUnit.Case, async: true

  alias Chronos.{RunState, Scenario, World}

  @max_payload 32 * 1024

  defp custom_state do
    %RunState{
      scenario: "open_field",
      seed: 42,
      tx_power: 17,
      link_budget: :physical,
      tx_gain_dbi: 3.5,
      rx_gain_dbi: -2.0,
      sample_rate: 10_000_000.0,
      noise_power: 0.25,
      noise_figure_db: 12.5,
      bandwidth_hz: 20_000_000.0,
      cable_loss_db: 5.5
    }
  end

  defp edited_world do
    {:ok, moved} =
      Scenario.world("orbit")
      |> World.move_node(:tx1, {0.5, -0.25, 1.0}, {0.0, 0.0, 0.0})
      |> then(fn {:ok, world} ->
        World.move_node(world, :rx1, {3.0, 1.5, 0.5}, {0.1, 0.0, 0.0})
      end)

    World.add_wall(moved, %World.Wall{
      id: "wall_added",
      vertices: [
        {1.0, 0.0, 0.0},
        {1.0, 2.0, 0.0},
        {1.0, 2.0, 2.0},
        {1.0, 0.0, 2.0}
      ],
      normal: {1.0, 0.0, 0.0},
      material: :glass
    })
  end

  test "default state matches the v0.5 simulator defaults" do
    assert %RunState{
             scenario: "orbit",
             seed: 1,
             tx_power: 10,
             link_budget: :absolute,
             sample_rate: 48_000.0,
             noise_power: 0.01,
             noise_figure_db: 40.0,
             bandwidth_hz: 100_000_000.0,
             cable_loss_db: 2.0,
             world: nil
           } = RunState.new()

    assert RunState.new().tx_gain_dbi == 0.0
    assert RunState.new().rx_gain_dbi == 0.0
  end

  test "to_query omits every default field and from_query restores defaults" do
    assert RunState.to_query(%RunState{}) == %{}
    assert RunState.from_query(%{}) == {:ok, %RunState{}}
    assert RunState.from_query(RunState.to_query(%RunState{})) == {:ok, %RunState{}}
  end

  test "to_query omits an unmodified scenario-default world" do
    state = %RunState{world: Scenario.world("orbit")}
    assert RunState.to_query(state) == %{}
  end

  test "a world snapshot records fixed survey bounds in its versioned link and config" do
    world = edited_world()
    bounds = %{min: {-3.0, -3.0}, max: {4.4, 3.0}}
    state = %RunState{world: world, bounds: bounds}
    query = RunState.to_query(state)

    assert query["settings_version"] == "1"
    assert {:ok, linked} = RunState.from_query(query)
    assert {:ok, ^linked} = RunState.from_text(RunState.to_text(state))
    assert linked.bounds == bounds
    assert RunState.session_opts(linked)[:bounds] == bounds

    assert {:ok, legacy} = RunState.from_query(RunState.to_query(%{state | bounds: nil}))
    assert legacy.bounds == nil
    refute Keyword.has_key?(RunState.session_opts(legacy), :bounds)
  end

  test "malformed, degenerate or unbounded world.bounds are rejected" do
    query = RunState.to_query(%RunState{world: edited_world()})
    world = query["world"] |> Base.url_decode64!(padding: false) |> Jason.decode!()

    for invalid <- [
          nil,
          %{"min" => [0, 0], "max" => [0, 2]},
          %{"min" => [0, 0], "max" => [2, -1]},
          %{"min" => [0, 0], "max" => [2, 1.0e-9]},
          %{"min" => [0, 0], "max" => [2, "3"]},
          %{"min" => [0, 0], "max" => [2, 1.0e10]},
          %{"min" => [0, 0], "max" => [2, 3], "extra" => 1}
        ] do
      encoded =
        world
        |> Map.put("bounds", invalid)
        |> Jason.encode!()
        |> Base.url_encode64(padding: false)

      assert {:error, "world.bounds" <> _} = RunState.from_query(%{query | "world" => encoded})

      assert {:error, "world.bounds" <> _} =
               RunState.from_text("settings_version=1\nworld=#{encoded}")
    end
  end

  test "custom render options round-trip through the query map" do
    state = custom_state()
    query = RunState.to_query(state)

    assert query |> Enum.sort() == [
             {"bandwidth_hz", "20000000.0"},
             {"cable_loss_db", "5.5"},
             {"link_budget", "physical"},
             {"model_version", "chronos-propagation-2"},
             {"noise_figure_db", "12.5"},
             {"noise_power", "0.25"},
             {"rx_gain_dbi", "-2.0"},
             {"sample_rate", "10000000.0"},
             {"scenario", "open_field"},
             {"seed", "42"},
             {"tx_gain_dbi", "3.5"},
             {"tx_power", "17"}
           ]

    assert RunState.from_query(query) == {:ok, state}

    # Native (JSON-style) values also decode.
    native = %{
      "scenario" => "open_field",
      "seed" => 42,
      "tx_power" => 17,
      "link_budget" => :physical,
      "tx_gain_dbi" => 3.5,
      "rx_gain_dbi" => -2.0,
      "sample_rate" => 10_000_000.0,
      "noise_power" => 0.25,
      "noise_figure_db" => 12.5,
      "bandwidth_hz" => 20_000_000.0,
      "cable_loss_db" => 5.5
    }

    assert RunState.from_query(native) == {:ok, %{state | model_version: "chronos-propagation-1"}}
  end

  test "partial query maps fall back to defaults for missing fields" do
    assert {:ok, state} = RunState.from_query(%{"seed" => "7", "tx_power" => "3"})
    assert state == %RunState{seed: 7, tx_power: 3, model_version: "chronos-propagation-1"}
  end

  test "unknown params are ignored (Phoenix internals ride along)" do
    assert {:ok, state} =
             RunState.from_query(%{"seed" => "5", "_format" => "html", "tab" => "waves"})

    assert state == %RunState{seed: 5, model_version: "chronos-propagation-1"}
  end

  test "edited world (moved TX/RX + added wall) round-trips through the URL" do
    state = %RunState{world: edited_world()}
    query = RunState.to_query(state)

    assert %{"model_version" => "chronos-propagation-2", "world" => _} = query
    assert query["world"] =~ ~r/\A[A-Za-z0-9_-]+\z/

    assert RunState.from_query(query) == {:ok, state}
  end

  test "edited world survives URI encoding" do
    state = %RunState{seed: 9, world: edited_world()}
    url_query = URI.encode_query(RunState.to_query(state))
    assert url_query =~ "seed=9"

    params = URI.decode_query(url_query)
    assert RunState.from_query(params) == {:ok, state}
  end

  test "an empty-nodes edited world round-trips" do
    state = %RunState{world: %World{time_s: 3.5, nodes: %{}, walls: %{}}}
    assert RunState.from_query(RunState.to_query(state)) == {:ok, state}
  end

  test "to_text spells out every scalar field, sorted, and round-trips" do
    state = custom_state()
    text = RunState.to_text(state)

    assert text =~ "scenario=open_field\n"
    assert text =~ "seed=42\n"
    assert text =~ "link_budget=physical\n"
    assert text =~ "bandwidth_hz=20000000.0\n"

    keys =
      text
      |> String.split("\n", trim: true)
      |> Enum.map(fn line -> String.split(line, "=", parts: 2) |> hd() end)

    assert keys == Enum.sort(keys)
    assert RunState.from_text(text) == {:ok, state}
  end

  test "to_text/from_text round-trips the default state" do
    assert RunState.from_text(RunState.to_text(%RunState{})) == {:ok, %RunState{}}
    assert RunState.from_text("") == {:ok, %RunState{}}
    assert RunState.from_text("  \n# only a comment\n") == {:ok, %RunState{}}
  end

  test "edited world round-trips through plain text" do
    state = %RunState{world: edited_world()}
    text = RunState.to_text(state)
    assert text =~ "world="
    assert RunState.from_text(text) == {:ok, state}

    [_line, rest] = String.split(text, "world=", parts: 2)
    [encoded, _tail] = String.split(rest, "\n", parts: 2)

    assert RunState.from_query(%{"world" => encoded}) ==
             {:ok, %{state | model_version: "chronos-propagation-1"}}
  end

  test "from_text accepts comments, blanks, quoted values and a JSON object" do
    assert {:ok, state} =
             RunState.from_text("""
             # my config
             scenario="orbit"
             seed = 11

             tx_power='20'
             """)

    assert state == %RunState{seed: 11, tx_power: 20, model_version: "chronos-propagation-1"}

    json = Jason.encode!(%{"scenario" => "open_field", "seed" => 3, "tx_power" => 5})

    assert RunState.from_text(json) ==
             {:ok,
              %RunState{
                scenario: "open_field",
                seed: 3,
                tx_power: 5,
                model_version: "chronos-propagation-1"
              }}

    nested_world =
      Jason.encode!(%{
        "seed" => 4,
        "world" => %{
          "name" => "world",
          "nodes" => [
            %{"id" => "tx1", "type" => "tx", "pos" => [0.0, 0.0, 0.0], "vel" => [0.0, 0.0, 0.0]}
          ],
          "walls" => []
        }
      })

    assert {:ok, state} = RunState.from_text(nested_world)
    assert state.seed == 4
    assert %World{} = state.world
  end

  test "malformed scalar params return errors, never raise" do
    bad = [
      %{"scenario" => "nope"},
      %{"scenario" => 42},
      %{"seed" => "abc"},
      %{"seed" => "-1"},
      %{"seed" => "1.5"},
      %{"seed" => "4294967296"},
      %{"seed" => 1.5},
      %{"tx_power" => "31"},
      %{"tx_power" => "-1"},
      %{"tx_power" => "10.5"},
      %{"link_budget" => "bogus"},
      %{"tx_gain_dbi" => "99"},
      %{"tx_gain_dbi" => "abc"},
      %{"sample_rate" => "0"},
      %{"sample_rate" => "NaN"},
      %{"noise_power" => "2"},
      %{"noise_power" => "-0.1"},
      %{"noise_figure_db" => "-1"},
      %{"bandwidth_hz" => "0"},
      %{"cable_loss_db" => "-5"},
      %{"seed" => %{"nested" => "map"}},
      %{"seed" => ["list"]},
      %{"tx_power" => nil}
    ]

    for params <- bad do
      assert {:error, reason} = RunState.from_query(params)
      assert is_binary(reason)
    end

    assert {:error, _reason} = RunState.from_query(nil)
    assert {:error, _reason} = RunState.from_query("seed=1")
    assert {:error, _reason} = RunState.from_query(%{1 => "seed"})
  end

  test "malformed world payloads return errors, never raise" do
    bad_worlds = [
      "!!!not-base64!!!",
      "",
      Base.url_encode64("not json", padding: false),
      Base.url_encode64("[1,2,3]", padding: false),
      Base.url_encode64(~s({"name":"world","nodes":"junk","walls":[]}), padding: false),
      Base.url_encode64(
        ~s({"name":"world","nodes":[{"id":"a","type":"tx","pos":[999999999999.0,0,0],"vel":[0,0,0]}],"walls":[]}),
        padding: false
      ),
      Base.url_encode64(
        ~s({"name":"world","nodes":[{"id":"a","type":"bad","pos":[0,0,0],"vel":[0,0,0]}],"walls":[]}),
        padding: false
      )
    ]

    for world <- bad_worlds do
      assert {:error, reason} = RunState.from_query(%{"world" => world})
      assert is_binary(reason)
    end

    assert {:error, _reason} = RunState.from_query(%{"world" => 123})
    assert {:error, _reason} = RunState.from_query(%{"world" => %{}})
    assert {:error, _reason} = RunState.from_query(%{"world" => nil})
  end

  test "oversized world payloads over 32 KB are rejected" do
    oversized =
      Base.url_encode64(
        Jason.encode!(%{
          "name" => "world",
          "nodes" => [],
          "walls" => [],
          "junk" => String.duplicate("x", @max_payload)
        }),
        padding: false
      )

    assert {:error, reason} = RunState.from_query(%{"world" => oversized})
    assert reason =~ "world payload exceeds"

    # A plain huge string is rejected before decoding too.
    assert {:error, reason} =
             RunState.from_query(%{"world" => String.duplicate("A", @max_payload * 2)})

    assert reason =~ "world payload exceeds"

    assert {:error, _reason} = RunState.from_text("world=#{oversized}\nseed=1\n")
  end

  test "malformed plain-text configs return errors, never raise" do
    bad_texts = [
      "seed",
      "=42",
      "seed=notanumber\n",
      "scenario=nope\n",
      "{not json",
      "[1,2,3]",
      "world=!!!\n",
      "tx_power=99\n"
    ]

    for text <- bad_texts do
      assert {:error, reason} = RunState.from_text(text)
      assert is_binary(reason)
    end

    assert {:error, _reason} = RunState.from_text(nil)
    assert {:error, _reason} = RunState.from_text(42)
    assert {:error, _reason} = RunState.from_text(<<255, 254>>)
  end

  test "a versioned config records the selected tick and explicit statistical model" do
    assert {:ok, state} =
             RunState.from_text("""
             settings_version=1
             scenario=open_field
             tick=7
             channel_model=statistical:pedestrian_a
             carrier_freq_hz=60000000000
             delay_scale=3.5
             modulation=qam16
             seed=95
             """)

    assert %RunState{
             tick: 7,
             seed: 95,
             channel_model: {:statistical, :pedestrian_a},
             bandwidth_hz: 100_000_000.0,
             noise_figure_db: 40.0,
             carrier_freq_hz: 60_000_000_000,
             delay_scale: 3.5,
             modulation: :qam16
           } = state

    config = RunState.to_text(state)
    assert config =~ "tick=7
"
    assert config =~ "channel_model=statistical:pedestrian_a
"
    assert {:ok, ^state} = RunState.from_text(config)
    assert {:ok, ^state} = RunState.from_query(RunState.to_query(state))

    assert %{
             settings_version: 1,
             values: %{tick: 7, seed: 95, channel_model: "statistical:pedestrian_a"},
             units: %{carrier_freq_hz: "Hz", tx_power: "dBm", delay_scale: "ratio"}
           } = RunState.effective_settings(state)
  end

  test "new configs reject unknown fields, invalid values and unsupported model combinations" do
    for {params, field} <- [
          {%{"config" => %{"seed" => 95}}, "config"},
          {%{"tick" => -1}, "tick"},
          {%{"carrier_freq_hz" => 12}, "carrier_freq_hz"},
          {%{"carrier_freq_hz" => 2_400_000_000.0}, "carrier_freq_hz"},
          {%{"channel_model" => "statistical:unknown"}, "channel_model"},
          {%{"delay_scale" => 2.0}, "delay_scale"},
          {%{"settings_version" => 2}, "settings_version"}
        ] do
      assert {:error, reason} = params |> Jason.encode!() |> RunState.from_text()
      assert reason =~ field
    end

    assert {:ok, %RunState{seed: 5}} =
             RunState.from_query(%{"seed" => "5", "config" => "ignored"})
  end

  test "JSON, CSV and streaming retain their named absolute-noise compatibility defaults" do
    params = %{"sample_rate" => 10_000_000, "noise_power" => 0.1}

    assert {:ok, %RunState{noise_figure_db: 5.0, bandwidth_hz: 10_000_000.0}} =
             RunState.resolve_settings(params, :legacy_json)

    assert {:ok, %RunState{noise_figure_db: 40.0, bandwidth_hz: 10_000_000.0}} =
             RunState.resolve_settings(params, :legacy_stream)

    for profile <- [:legacy_csv, :studio] do
      assert {:ok, %RunState{noise_figure_db: 40.0, bandwidth_hz: 100_000_000.0}} =
               RunState.resolve_settings(params, profile)
    end
  end

  test "query encoding is deterministic" do
    state = %RunState{seed: 2, scenario: "statistical_tdl", world: edited_world()}
    assert RunState.to_query(state) == RunState.to_query(state)
    assert URI.encode_query(RunState.to_query(state)) =~ "scenario=statistical_tdl"
  end
end
