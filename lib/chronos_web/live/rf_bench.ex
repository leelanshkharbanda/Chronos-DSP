defmodule ChronosWeb.RFBench do
  @moduledoc false
  use Phoenix.Component

  attr(:draft, :map, required: true)
  attr(:case, :any, default: nil)
  attr(:problem, :map, default: nil)
  attr(:bound, :boolean, required: true)
  attr(:stale, :boolean, required: true)
  attr(:running, :boolean, required: true)
  attr(:tick, :integer, required: true)
  attr(:revision, :integer, default: nil)

  def controls(assigns) do
    assigns = assign(assigns, :evidence, assigns.case && assigns.case.experiment_evidence)

    ~H"""
    <section class="rf-bench" aria-labelledby="rf-bench-title">
      <h3 id="rf-bench-title">RF experiment</h3>
      <p>Sample the selected tick without advancing time. The stage and its ordinary plots remain a raw geometry preview.</p>
      <p :if={@case && !@draft} role="status">
        This saved case has a receiver-only policy. Run it with the headless tool, or start an editable source policy below.
      </p>
      <p :if={@stale} id="rf-stale" class="bench-comparison-warning" role="status">
        RF inputs or the stage changed. Run again before saving or pinning the current frame.
      </p>
      <p :if={@running} role="status">Pause the clock before measuring.</p>
      <p :if={@draft && !@bound}>Stage radio IDs changed. Refresh the bindings; existing radios keep their settings.</p>
      <p :if={@draft && (@draft.sources == [] || @draft.receivers == [])}>Add at least one transmitter and one receiver under Scene &amp; Walls.</p>
      <p :if={@problem} id="rf-problem" role="alert" tabindex="-1"><%= @problem.message %></p>
      <.reading :if={@evidence} data={@evidence} stale={@stale} />
      <form
        :if={@draft}
        id="rf-experiment-form"
        phx-change="rf_settings_change"
        phx-submit="rf_measure"
        aria-describedby={if @problem, do: "rf-problem"}
        novalidate
      >
        <input type="hidden" name="rf_revision" value={@revision} />
        <label for="rf-source-mode">Waveform policy</label>
        <select name="mode" id="rf-source-mode">
          <option value="independent" selected={@draft.mode == "independent"}>Independent interfering transmitters</option>
          <option value="synchronized_shared" selected={@draft.mode == "synchronized_shared"}>Synchronized common waveform</option>
        </select>
        <label for="rf-receiver">Physical receiver</label>
        <select id="rf-receiver" name="receiver" aria-invalid={invalid(@problem, "receiver")}>
          <option value="" selected={@draft.receiver == ""}>Choose a receiver</option>
          <option :for={receiver <- @draft.receivers} value={receiver.id} selected={receiver.id == @draft.receiver}><%= receiver.id %></option>
        </select>
        <label for="rf-serving">Serving transmitter</label>
        <select id="rf-serving" name="serving" aria-invalid={invalid(@problem, "serving")}>
          <option value="" selected={@draft.serving == ""}>Choose a serving transmitter</option>
          <option :for={source <- @draft.sources} value={source.key} selected={source.key == @draft.serving}><%= source.id %></option>
        </select>
        <label for="rf-receiver-mode">Receiver processing</label>
        <select id="rf-receiver-mode" name="receiver_mode" aria-invalid={invalid(@problem, "receiver-mode")}>
          <option value="raw" selected={@draft.receiver_mode == "raw"}>Raw I/Q, 128 samples</option>
          <option value="trained" selected={@draft.receiver_mode == "trained"}>Timing-aligned, 336 raw samples</option>
        </select>
        <p :if={@draft.mode == "synchronized_shared"}>
          All sources must use the same modulation. Their paths add as one desired waveform; the serving transmitter is a label, not an automatic handoff. With timing enabled, all sources transmit the same training packet.
        </p>
        <label :if={@draft.mode == "synchronized_shared"} for="rf-shared-seed">Common waveform seed</label>
        <input
          :if={@draft.mode == "synchronized_shared"}
          id="rf-shared-seed"
          name="shared_seed"
          type="number"
          min="0"
          max="4294967295"
          value={@draft.shared_seed}
          aria-invalid={invalid(@problem, "shared-seed")}
        />
        <fieldset :for={source <- @draft.sources} id={"rf-tx-" <> source.key}>
          <legend><%= source.id %></legend>
          <.source_number source={source} field="tx_power_dbm" label="Transmit power (dBm)" min="0" max="30" step="1" problem={@problem} />
          <.source_number source={source} field="tx_gain_dbi" label="Antenna gain (dBi)" min="-10" max="30" step="any" problem={@problem} />
          <.source_number source={source} field="phase_rad" label="Phase offset (rad)" min="-6.283185307179586" max="6.283185307179586" step="any" problem={@problem} />
          <.source_number :if={@draft.mode == "independent"} source={source} field="waveform_seed" label="Waveform seed" min="0" max="4294967295" step="1" problem={@problem} />
          <label for={"rf-" <> source.key <> "-modulation"}>Modulation</label>
          <select id={"rf-" <> source.key <> "-modulation"} name={source_name(source, "modulation")} aria-invalid={invalid(@problem, source.key <> "-modulation")}>
            <option :for={mode <- ~w(bpsk qpsk qam16 qam64)} value={mode} selected={source.values["modulation"] == mode}><%= String.upcase(mode) %></option>
          </select>
        </fieldset>
        <button
          id="rf-measure"
          type="submit"
          class="button primary small"
          disabled={@running || !@bound || is_nil(@revision) || @draft.sources == [] || @draft.receivers == []}
        >Measure tick <%= @tick %></button>
      </form>
      <div class="bench-guide-actions">
        <button :if={!@draft || !@bound} id="rf-bind" type="button" class="button small" phx-click="rf_bind">
          <%= if @draft, do: "Refresh radio bindings", else: "Set up RF experiment" %>
        </button>
        <button :if={@draft || @case} id="rf-clear" type="button" class="button small" phx-click="rf_clear">
          Use raw scene preview instead
        </button>
      </div>
      <p :if={@case && @draft && !@evidence}>This case records a policy but no stored measurement. Measure its tick to see the result.</p>
    </section>
    """
  end

  attr(:source, :map, required: true)
  attr(:field, :string, required: true)
  attr(:label, :string, required: true)
  attr(:min, :string, required: true)
  attr(:max, :string, required: true)
  attr(:step, :string, required: true)
  attr(:problem, :map, default: nil)

  defp source_number(assigns) do
    assigns = assign(assigns, :control, assigns.source.key <> "-" <> assigns.field)

    ~H"""
    <label for={"rf-" <> @control}><%= @label %></label>
    <input
      id={"rf-" <> @control}
      type="number"
      name={source_name(@source, @field)}
      value={@source.values[@field]}
      min={@min}
      max={@max}
      step={@step}
      aria-invalid={invalid(@problem, @control)}
    />
    """
  end

  defp source_name(source, field), do: "sources[#{source.key}][#{field}]"
  defp invalid(%{control: control}, control), do: "true"
  defp invalid(_, _), do: nil

  attr(:data, :map, required: true)
  attr(:stale, :boolean, required: true)

  defp reading(assigns) do
    assigns =
      assign(assigns, metrics: assigns.data["metrics"], report: assigns.data["receiver_report"])

    ~H"""
    <section class="rf-reading" aria-labelledby="rf-reading-title">
      <h4 id="rf-reading-title" tabindex="-1"><%= if @stale, do: "Previous RF measurement", else: "RF measurement" %></h4>
      <p id="rf-reading-id" aria-live="polite">
        Tick <%= @data["tick"] %> (<%= :erlang.float_to_binary(@data["time_s"] * 1.0, decimals: 2) %> s) · receiver <%= @data["receiver_id"] %> · serving <%= @data["serving_transmitter_id"] %> · <%= get_in(@data, ["engine", "engine"]) || "no engine rendered" %>
      </p>
      <dl>
        <dt>Source model</dt><dd id="rf-source-model"><%= @metrics["source_model"] %></dd>
        <dt>Receiver model</dt><dd id="rf-receiver-model"><%= @metrics["receiver_model"] %></dd>
        <dt>SNR estimate</dt><dd id="rf-snr"><%= ratio(@metrics["snr_db"], @metrics["snr_state"]) %></dd>
        <dt>SINR estimate</dt><dd id="rf-sinr"><%= ratio(@metrics["sinr_db"], @metrics["sinr_state"]) %></dd>
      </dl>
      <div :if={@report} id="rf-trial">
        <dl>
          <dt>Timing synchronization</dt><dd id="rf-sync"><%= human(@report["sync_status"]) %><%= if @report["sync_failure"], do: ": #{human(@report["sync_failure"])}" %></dd>
          <dt>Bits evaluated</dt><dd id="rf-evaluated"><%= @report["bits_evaluated"] %></dd>
          <dt>Symbols discarded</dt><dd><%= @report["symbols_discarded"] %></dd>
          <dt>Trials</dt><dd><%= @report["trials"] %></dd>
          <dt>Errors</dt><dd><%= @report["bit_errors"] || "Not evaluated" %></dd>
          <dt>Block BER</dt><dd id="rf-ber"><%= if is_nil(@report["ber"]), do: "Unavailable: no evaluated bits", else: number(@report["ber"]) %></dd>
        </dl>
        <p>One capture cannot establish an error probability.</p>
      </div>
      <p :if={!@report}>Raw block only. No alignment, demodulation or BER was evaluated.</p>
      <.samples id="rf-raw" label="Raw I/Q" unit="renderer amplitude" values={@data["raw_samples"]} />
      <.samples :if={@report} id="rf-aligned" label="Corrected payload I/Q" unit="equalized symbol amplitude" values={@data["aligned_samples"]} />
      <details id="rf-power-detail">
        <summary>Power, paths and provenance</summary>
      <dl>
        <dt>Expected desired signal</dt><dd><%= quantity(@metrics["expected_signal_power"], @metrics["power_unit"]) %></dd>
        <dt>Expected interference</dt><dd><%= quantity(@metrics["expected_interference_power"], @metrics["power_unit"]) %></dd>
        <dt>Expected noise</dt><dd><%= quantity(@metrics["expected_noise_power"], @metrics["power_unit"]) %></dd>
        <dt>Observed raw capture power</dt><dd><%= quantity(@metrics["observed_block_power"], @metrics["power_unit"]) %></dd>
        <dt>DSP paths</dt><dd><%= path_count(@data["dsp_paths"]) %></dd>
        <dt>Display paths</dt><dd><%= path_count(@data["display_paths"]) %></dd>
        <dt>Noise seed</dt><dd><%= @data["noise_seed"] %></dd>
      </dl>
      <p :if={@metrics["full_scene_ratio_state"] != "complete_search"}>Omitted paths may change the full-scene ratios.</p>
      <p>SNR and SINR describe retained paths over the input window, not corrected payload quality. Missing estimates are not zero.</p>
      <p class="rf-identity"><strong>Experiment SHA-256:</strong> <code><%= @data["sha256"] %></code></p>
      </details>
    </section>
    """
  end

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:unit, :string, required: true)
  attr(:values, :list, required: true)

  defp samples(assigns) do
    ~H"""
    <details id={@id}>
      <summary><%= @label %> · <%= length(@values) %> samples</summary>
      <p :if={@values == []}>No corrected payload samples were produced.</p>
      <div :if={@values != []} class="rf-samples" tabindex="0" aria-label={@label <> " table"}>
        <table class="bench-table">
          <caption><%= @label %> · <%= @unit %></caption>
          <thead><tr><th scope="col">Index</th><th scope="col">I</th><th scope="col">Q</th></tr></thead>
          <tbody>
            <tr :for={{[i, q], index} <- Enum.with_index(@values)}>
              <th scope="row"><%= index %></th><td><%= sample_number(i) %></td><td><%= sample_number(q) %></td>
            </tr>
          </tbody>
        </table>
      </div>
    </details>
    """
  end

  defp path_count(%{
         "count" => count,
         "cap" => cap,
         "truncation" => truncation,
         "omitted_count" => omitted
       }),
       do: "#{count}/#{cap} · #{human(truncation)} · #{omitted || "unknown"} omitted"

  defp ratio(nil, state), do: "Unavailable: " <> human(state)
  defp ratio(value, _state), do: quantity(value, "dB")
  defp quantity(nil, _unit), do: "Unavailable"
  defp quantity(value, "relative_linear"), do: "#{number(value)} relative linear"
  defp quantity(value, unit), do: "#{number(value)} #{unit}"
  defp number(value) when value == 0, do: "0"

  defp number(value) when is_float(value) and abs(value) < 0.001,
    do: :erlang.float_to_binary(value, scientific: 5)

  defp number(value) when is_float(value),
    do: :erlang.float_to_binary(value, [{:decimals, 6}, :compact])

  defp number(value), do: to_string(value)
  defp sample_number(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])
  defp sample_number(value), do: to_string(value)
  defp human(value), do: String.replace(value, "_", " ")
end
