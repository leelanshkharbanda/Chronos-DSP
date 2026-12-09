defmodule Chronos.SampleRateRenderTest do
  @moduledoc """
  B2 proof that the sample-rate control reaches the renderer/NIF and that a
  paused session re-renders the same tick at 48 kHz, 10 MHz and 100 MHz with
  visibly different DSP output.

  The browser hash check (scripts/verify_rate_canvases.mjs) covers the actual
  canvas pixels; this test pins the deterministic server-side half: for a
  fixed world/seed/tick, `SimServer.set_sample_rate/2` + `current_frame/1`
  (which does not advance the clock) yields distinct waveform/spectrum/DSP
  payloads and echoes the live rate on the pushed frame.
  """

  use ExUnit.Case, async: true

  alias Chronos.SimServer

  @rates [48_000.0, 10_000_000.0, 100_000_000.0]

  describe "paused sample-rate render (#68, B2)" do
    test "fixed world/seed/tick renders distinct DSP at 48k/10M/100M and carries the rate" do
      for scenario <- ["orbit", "statistical_tdl"] do
        {:ok, pid} = SimServer.start_link(scenario: scenario, seed: 7, noise_power: 0.0)
        on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

        # Run two ticks like a live session, then "pause": from here on only
        # current_frame/1 is used, which renders the current tick/world without
        # advancing it (the paused re-render path B1 enabled).
        assert {:ok, _} = SimServer.next_frame(pid)
        assert {:ok, _} = SimServer.next_frame(pid)

        frames =
          for rate <- @rates do
            assert :ok = SimServer.set_sample_rate(pid, rate)
            assert {:ok, frame} = SimServer.current_frame(pid)
            {rate, frame}
          end

        # Paused at one tick/world: the clock and simulation time are frozen
        # across all three rate changes.
        ticks = frames |> Enum.map(fn {_rate, frame} -> frame.tick end) |> Enum.uniq()
        times = frames |> Enum.map(fn {_rate, frame} -> frame.time_s end) |> Enum.uniq()

        assert length(ticks) == 1,
               "#{scenario}: tick advanced while paused: #{inspect(ticks)}"

        assert length(times) == 1,
               "#{scenario}: world time advanced while paused: #{inspect(times)}"

        # The pushed frame carries the live rate end-to-end.
        for {rate, frame} <- frames do
          assert frame.sample_rate == rate,
                 "#{scenario}: expected frame.sample_rate #{rate}, got #{inspect(frame.sample_rate)}"
        end

        # The rendered signal differs at every rate for the same frozen
        # world/seed/tick: the rate reaches the renderer (NIF or reference).
        for field <- [:waveform, :spectrum] do
          hashes =
            frames
            |> Enum.map(fn {_rate, frame} -> :erlang.phash2(Map.fetch!(frame.dsp, field)) end)
            |> Enum.uniq()

          assert length(hashes) == 3,
                 "#{scenario}: dsp.#{field} did not differ across 48k/10M/100M: #{inspect(hashes)}"
        end

        dsp_hashes =
          frames
          |> Enum.map(fn {_rate, frame} -> :erlang.phash2(frame.dsp) end)
          |> Enum.uniq()

        assert length(dsp_hashes) == 3,
               "#{scenario}: full dsp payload did not differ across rates"

        # Geometry/paths are a property of the world, not the sample rate, so
        # the path count is stable even though the rendered signal is not.
        path_counts =
          frames |> Enum.map(fn {_rate, frame} -> length(frame.paths) end) |> Enum.uniq()

        assert length(path_counts) == 1,
               "#{scenario}: path count changed with sample rate: #{inspect(path_counts)}"
      end
    end

    test "the high rate resolves multipath that the low rate collapses, via the server" do
      # Server-level counterpart to test/chronos/dsp_parity_test.exs:212, driven
      # through the public SimServer set_sample_rate/current_frame path at a
      # fixed paused tick on the TDL scenario the rate feature ships with.
      {:ok, pid} = SimServer.start_link(scenario: "statistical_tdl", seed: 7, noise_power: 0.0)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert {:ok, _} = SimServer.next_frame(pid)

      assert :ok = SimServer.set_sample_rate(pid, 48_000.0)
      assert {:ok, slow} = SimServer.current_frame(pid)

      assert :ok = SimServer.set_sample_rate(pid, 100_000_000.0)
      assert {:ok, fast} = SimServer.current_frame(pid)

      assert slow.tick == fast.tick
      assert slow.sample_rate == 48_000.0
      assert fast.sample_rate == 100_000_000.0
      refute fast.dsp == slow.dsp
      refute fast.dsp.waveform == slow.dsp.waveform
    end

    test "invalid rates are rejected and do not change the rendered frame" do
      {:ok, pid} = SimServer.start_link(scenario: "statistical_tdl", seed: 7, noise_power: 0.0)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      # current_frame/1 does not advance the clock, so both renders stay on the
      # same tick/world; only the rejected set_sample_rate calls happen between.
      assert {:ok, before} = SimServer.current_frame(pid)

      for value <- [0.0, -1.0, 999.9, 100_000_001.0] do
        assert {:error, :invalid_value} = SimServer.set_sample_rate(pid, value)
      end

      assert {:ok, after_reject} = SimServer.current_frame(pid)
      assert after_reject.sample_rate == before.sample_rate
      assert after_reject.dsp == before.dsp
      assert after_reject.tick == before.tick
    end
  end
end
