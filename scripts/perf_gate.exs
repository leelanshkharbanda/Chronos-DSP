# Performance regression gate for issue #22.
#
# Run with: mix run scripts/perf_gate.exs
#
# Zero-dependency smoke gate: measures the key frame, path, scene-list,
# stepping, and NIF numbers and exits non-zero when a threshold is exceeded.
# Thresholds are documented in docs/design/performance.md and are deliberately
# generous (laptops and shared CI runners vary); they are regression alarms,
# not UX limits. Local numbers are indicative - the pinned CI toolchain is the
# authority.
#
# NIF throughput checks are skipped (not failed) when the NIF is not built, so
# the gate also runs on the Elixir reference fallback.

alias Chronos.Channel
alias Chronos.DSP
alias Chronos.Modem
alias Chronos.Packing
alias Chronos.Scenario
alias Chronos.SceneStore
alias Chronos.Sim
alias Chronos.SimFrame
alias Chronos.World

# Thresholds (microseconds, samples/sec). Keep in sync with
# docs/design/performance.md - sourced from the #25 research baseline with
# headroom, except where the research doc says to tighten after a fix.
defmodule PerfGate.Thresholds do
  @moduledoc false

  def all do
    %{
      from_world_orbit_us: 1_000,
      metrics_and_dsp_orbit_us: 900,
      metrics_orbit_us: 450,
      # metrics_and_dsp - metrics: the DSP snapshot (FFT spectrum + packing).
      # ~61 us after the radix-2 FFT; the naive DFT was ~239 us.
      dsp_snapshot_us: 150,
      paths_for_rx_us: 100,
      # The research doc says to tighten this toward 2 ms once a list cache lands.
      scene_list_n100_us: 2_000,
      stepped_100k_us: 50_000,
      nif_samples_per_sec: 4_000_000,
      nif_render_p95_us: 300
    }
  end
end

prev_log_level = Logger.level()
Logger.configure(level: :warning)

defmodule PerfGate do
  @moduledoc false

  def stats(times_us) do
    sorted = Enum.sort(times_us)
    n = length(sorted)

    %{
      n: n,
      min: hd(sorted),
      median: Enum.at(sorted, div(n, 2)),
      mean: Enum.sum(sorted) / n,
      p95: Enum.at(sorted, max(0, ceil(0.95 * n) - 1)),
      max: List.last(sorted)
    }
  end

  def bench(warmup, iters, fun) do
    if warmup > 0, do: Enum.each(1..warmup, fn _ -> fun.() end)

    times =
      Enum.map(1..iters, fn _ ->
        {us, _result} = :timer.tc(fun)
        us
      end)

    stats(times)
  end

  def header do
    IO.puts(
      :io_lib.format("~-6s ~-42s ~10s ~10s ~6s", [
        "result",
        "measurement",
        "value",
        "limit",
        "unit"
      ])
    )
  end

  def check(label, value, threshold, unit, direction \\ :at_most) do
    ok =
      case direction do
        :at_most -> value <= threshold
        :at_least -> value >= threshold
      end

    IO.puts(
      :io_lib.format("~-6s ~-42s ~10.1f ~10.1f ~6s", [
        if(ok, do: "PASS", else: "FAIL"),
        label,
        value / 1,
        threshold / 1,
        unit
      ])
    )

    unless ok, do: Process.put(:perf_gate_failed, true)
    ok
  end

  # Mirrors ChronosWeb.ExportController.step_ticks/2 (private): each tick
  # advances the scenario by 0.1 s.
  def step_ticks(world, _scenario, 0), do: world

  def step_ticks(world, scenario, count) do
    Enum.reduce(1..count, world, fn _tick, current ->
      Scenario.step(current, scenario, 0.1)
    end)
  end

  def scene_fixture(i) do
    %{
      "name" => :io_lib.format("scene-~3..0b", [i]) |> to_string(),
      "description" => "perf gate fixture #{i}",
      "nodes" => [
        %{"id" => "tx1", "type" => "tx", "pos" => [0.0, 0.0, 0.0], "vel" => [0.0, 0.0, 0.0]},
        %{"id" => "rx1", "type" => "rx", "pos" => [10.0, 0.0, 0.0], "vel" => [0.0, 0.0, 0.0]}
      ],
      "walls" => [
        %{
          "id" => "w1",
          "vertices" => [
            [-1.0, -2.0, -1.0],
            [-1.0, 2.0, -1.0],
            [-1.0, 2.0, 1.0],
            [-1.0, -2.0, 1.0]
          ],
          "normal" => [1.0, 0.0, 0.0],
          "material" => "brick"
        }
      ]
    }
  end
end

IO.puts("Chronos performance gate (#22)")

IO.puts(
  "Elixir #{System.version()} / OTP #{System.otp_release()} / schedulers #{System.schedulers_online()}"
)

IO.puts("NIF loaded: #{DSP.nif_loaded?()}")
t = PerfGate.Thresholds.all()

IO.puts("All timings in microseconds unless noted. Median after warmup.\n")

PerfGate.header()

# -- 1. Frame render latency (orbit, t = 1.0 s, 1 tx / 1 rx / 2 walls) --------
world = PerfGate.step_ticks(Scenario.world("orbit"), "orbit", 10)
opts = [tick: 10, seed: 1]
rx = world |> World.nodes_by_type(:rx) |> Enum.sort_by(&to_string(&1.id)) |> hd()

from_world = PerfGate.bench(5, 50, fn -> SimFrame.from_world(world, opts) end)

PerfGate.check(
  "SimFrame.from_world/2 orbit median",
  from_world.median,
  t.from_world_orbit_us,
  "us"
)

metrics_dsp = PerfGate.bench(5, 50, fn -> SimFrame.metrics_and_dsp(world, opts) end)

PerfGate.check(
  "SimFrame.metrics_and_dsp/2 orbit median",
  metrics_dsp.median,
  t.metrics_and_dsp_orbit_us,
  "us"
)

metrics = PerfGate.bench(5, 50, fn -> SimFrame.metrics(world, opts) end)
PerfGate.check("SimFrame.metrics/2 orbit median", metrics.median, t.metrics_orbit_us, "us")

PerfGate.check(
  "DSP snapshot (metrics_and_dsp - metrics)",
  max(metrics_dsp.median - metrics.median, 0),
  t.dsp_snapshot_us,
  "us"
)

paths = PerfGate.bench(5, 50, fn -> Channel.paths_for_rx(world, rx.id, max_paths: 64) end)
PerfGate.check("Channel.paths_for_rx orbit median", paths.median, t.paths_for_rx_us, "us")

# -- 2. SceneStore.list/0 at the 100-scene cap --------------------------------
dir = Path.join(System.tmp_dir!(), "chronos-perf-gate-#{:erlang.unique_integer([:positive])}")
File.mkdir_p!(dir)
prev_dir = Application.get_env(:chronos, :scene_dir)
Application.put_env(:chronos, :scene_dir, dir)

try do
  for i <- 1..100 do
    {:ok, _scene} = SceneStore.create(PerfGate.scene_fixture(i))
  end

  scene_list = PerfGate.bench(2, 10, fn -> SceneStore.list() end)

  PerfGate.check(
    "SceneStore.list/0 N=100 median (warm)",
    scene_list.median,
    t.scene_list_n100_us,
    "us"
  )
after
  Application.put_env(:chronos, :scene_dir, prev_dir)
  File.rm_rf!(dir)
end

# -- 3. Export stepping, 100k ticks -------------------------------------------
stepped =
  PerfGate.bench(0, 1, fn -> PerfGate.step_ticks(Scenario.world("orbit"), "orbit", 100_000) end)

PerfGate.check("stepped_world 100k ticks", stepped.median, t.stepped_100k_us, "us")

# -- 4. NIF throughput and per-render latency --------------------------------
if DSP.nif_loaded?() do
  world =
    World.new()
    |> World.add_node(%World.Node{
      id: :tx1,
      type: :tx,
      pos: {0.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })
    |> World.add_node(%World.Node{
      id: :rx1,
      type: :rx,
      pos: {10.0, 0.0, 0.0},
      vel: {0.0, 0.0, 0.0}
    })

  bits = Enum.take(Stream.cycle([0, 1, 1, 0]), 2048)
  tx_bin = bits |> Modem.qpsk_modulate() |> Packing.pack_complex()
  symbols_per_render = length(bits) |> div(2)
  render_opts = [sample_rate: 48_000.0, speed_of_light: 299_792_458.0, noise_power: 0.0, seed: 1]

  renders = 100

  {bulk_us, _} =
    :timer.tc(fn -> Enum.each(1..renders, fn _ -> Sim.render(world, tx_bin, render_opts) end) end)

  throughput = symbols_per_render * renders / (bulk_us / 1_000_000)

  PerfGate.check("NIF throughput", throughput, t.nif_samples_per_sec, "samples/s", :at_least)

  latency = PerfGate.bench(5, 100, fn -> Sim.render(world, tx_bin, render_opts) end)
  PerfGate.check("NIF per-render p95", latency.p95, t.nif_render_p95_us, "us")
else
  IO.puts("SKIP   NIF throughput / per-render p95      (NIF not built; reference fallback)")
end

Logger.configure(level: prev_log_level)

if Process.get(:perf_gate_failed) do
  IO.puts("\nperf gate: FAILED (one or more thresholds exceeded)")
  System.halt(1)
else
  IO.puts("\nperf gate: all thresholds passed")
end
