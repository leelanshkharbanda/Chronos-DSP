defmodule ChronosWeb.TeachingLabPanel do
  @moduledoc false
  use Phoenix.Component

  alias Chronos.TeachingLabs

  attr(:context, :map, required: true)
  attr(:result, :map, required: true)
  attr(:shown, :boolean, required: true)

  def guide(assigns) do
    %{context: %{lab: lab, run: run}, result: result} = assigns
    [obs] = result["observations"]
    frame = obs["frame"] || %{}
    metrics = frame["metrics"] || obs["metrics"]
    radio = metrics["radio"] || metrics
    paths = (metrics["dsp_path_set"] || obs["dsp_path_set"])["paths"]
    report = metrics["receiver"] || obs["receiver_report"]
    source = result["experiment"] && result["experiment"]["source_policy"]
    receiver = result["experiment"] && result["experiment"]["receiver_policy"]
    capture = get_in(frame, ["dsp", "raw_receiver_capture"])

    assigns =
      assign(assigns,
        lab: lab,
        run: run,
        obs: obs,
        radio: radio,
        paths: paths,
        report: report,
        source: source,
        receiver: receiver,
        capture: capture,
        experiment_schema:
          get_in(TeachingLabs.catalogue(), ["assets", run["experiment"], "schema"]),
        settings: get_in(result, ["case", "settings"]) || result["settings"],
        export_path: "/studio/labs/#{lab["id"]}/replay/#{run["id"]}"
      )

    ~H"""
    <section id="teaching-lab-guide" class="teaching-lab-guide" aria-labelledby="teaching-lab-title" hidden={!@shown}>
      <header>
        <h2 id="teaching-lab-title"><%= @lab["title"] %></h2>
        <a href="/studio/labs" class="button ghost small">All saved labs</a>
      </header>
      <nav aria-label="Saved observations" class="bench-guide-actions">
        <a
          :for={choice <- @lab["runs"]}
          class={["button small", if(choice == @run, do: "primary", else: "ghost")]}
          aria-current={if(choice == @run, do: "page")}
          href={"/studio/labs/#{@lab["id"]}?view=#{choice["id"]}"}
        >
          <%= choice["label"] %>
        </a>
      </nav>
      <p id="teaching-lab-selection">
        <strong>Saved evidence:</strong> <%= @run["case"] %> · tick <%= @obs["tick"] %> · receiver <%= @obs["receiver_id"] %> ·
        <%= @obs["engine"]["engine"] %> · <%= @radio["power_unit"] %>
      </p>
      <p :if={@run["experiment"]} id="teaching-lab-policy" class="bench-comparison-warning">
        Saved policy: <%= (@source && @source["mode"]) || "single-source block" %> /
        <%= (@receiver && @receiver["mode"]) || "no training" %>. The live scene and plots are the raw geometry preview;
        the policy and trained receiver apply only to the saved evidence and its exports here.
      </p>
      <p id="teaching-lab-question"><%= @lab["question"] %></p>
      <details id="teaching-lab-method">
        <summary>Method, prediction and control</summary>
        <p><strong>Assumptions:</strong> <%= @lab["assumptions"] %></p>
        <p><strong>Change:</strong> <%= @lab["change"] %></p>
        <p><strong>Predict:</strong> <%= @lab["expected"] %></p>
        <p><strong>Check the control:</strong> <%= @lab["control"] %></p>
      </details>
      <details id="teaching-lab-readings">
        <summary>Read saved measurements and paths</summary>
        <dl>
          <dt>Expected signal power</dt><dd><%= unit_value(@radio["expected_signal_power"] || @radio["expected_clean_signal_power"], @radio["power_unit"]) %></dd>
          <dt :if={@radio["path_power_sum"]}>Incoherent path power sum</dt><dd :if={@radio["path_power_sum"]}><%= unit_value(@radio["path_power_sum"], @radio["power_unit"]) %></dd>
          <dt :if={@source}>Expected independent interference power</dt><dd :if={@source}><%= unit_value(@radio["expected_interference_power"], @radio["power_unit"]) %></dd>
          <dt>Expected noise power</dt><dd><%= unit_value(@radio["expected_noise_power"], @radio["power_unit"]) %></dd>
          <dt><%= if @capture, do: "Observed nominal payload window power", else: "Observed raw block power" %></dt><dd><%= unit_value(@radio["observed_block_power"], @radio["power_unit"]) %></dd>
          <dt>SNR</dt><dd><%= ratio(@radio["snr_db"] || @radio["estimated_snr_db"], @radio["snr_state"]) %></dd>
          <dt :if={@source}>SINR</dt><dd :if={@source}><%= ratio(@radio["sinr_db"], @radio["sinr_state"]) %></dd>
          <dt :if={@source}>Serving source</dt><dd :if={@source}><%= @source["serving_source_key"] %></dd>
          <dt>Raw I/Q samples retained</dt><dd><%= length((@capture && @capture["samples"]) || @obs["samples"]) %> · renderer amplitude</dd>
        </dl>
        <p :if={@report} id="teaching-lab-receiver-status">
          Receiver <%= @report["receiver_version"] %> · <%= human(@report["sync_status"]) %>.
          <%= if @report["bits_evaluated"] > 0 do %>
            <%= @report["bit_errors"] %> errors in <%= @report["bits_evaluated"] %> evaluated bits in this capture.
          <% else %>
            No BER: <%= human(@report["sync_failure"] || "no_evaluated_bits") %>.
          <% end %>
        </p>
        <ul aria-label="Paths used for the saved measurement">
          <li :for={path <- @paths}>
            <%= path["kind"] %> · <%= path["tx_id"] %> → <%= path["rx_id"] %> ·
            delay <%= number(path["delay_s"]) %> s · gain <%= number(path["gain"]) %> linear ·
            Doppler <%= number(path["doppler_hz"]) %> Hz
          </li>
        </ul>
      </details>
      <details id="teaching-lab-offline">
        <summary>Offline files, commands and provenance</summary>
        <p>Download the project and any policy into the same directory. Run this command with the bundled replay tool:</p>
        <pre><code><%= TeachingLabs.command(@context) %></code></pre>
        <nav class="bench-guide-actions" aria-label="Offline lab files">
          <a href={"/studio/labs/files/" <> @lab["project"]}>Project JSON</a>
          <a :if={@run["experiment"]} href={"/studio/labs/files/" <> @run["experiment"]}>Experiment policy JSON</a>
          <a href={@export_path <> "/json"}>Result JSON</a>
          <a href={@export_path <> "/samples-csv"}>Raw samples CSV</a>
          <a href={@export_path <> "/metrics-csv"}>Metrics CSV</a>
          <a href={@export_path <> "/markdown"}>Markdown report</a>
        </nav>
        <p>
          <%= @lab["model"] %> · project schema <%= @result["project"]["schema_version"] %> ·
          result schema <%= @result["schema_version"] %> · engine version <%= @obs["engine"]["engine_version"] %> ·
          app <%= @obs["engine"]["app_version"] %>.
        </p>
        <p>Project SHA-256: <code><%= @result["project"]["sha256"] %></code></p>
        <p :if={@result["experiment"]}>
          Experiment schema <%= @experiment_schema %> · SHA-256: <code><%= @result["experiment"]["sha256"] %></code>
        </p>
        <pre aria-label="Effective settings and units"><code><%= Jason.encode!(@settings, pretty: true) %></code></pre>
        <pre :if={@source} aria-label="Source policy actually used"><code><%= Jason.encode!(@source, pretty: true) %></code></pre>
        <p>These inputs are immutable. Edits in the live bench do not affect the saved reading or the downloaded files.</p>
      </details>
    </section>
    """
  end

  defp unit_value(nil, _unit), do: "Unavailable"
  defp unit_value(value, unit), do: "#{number(value)} #{unit}"

  defp ratio(nil, state), do: "Unavailable (#{human(state || "no_ratio")})"
  defp ratio(value, _state), do: unit_value(value, "dB")

  defp number(value) when value == 0, do: "0"

  defp number(value) when is_number(value) and abs(value) >= 0.001 and abs(value) < 1.0e6,
    do: :erlang.float_to_binary(value * 1.0, [{:decimals, 6}, :compact])

  defp number(value) when is_number(value),
    do: :erlang.float_to_binary(value * 1.0, [{:scientific, 5}])

  defp number(_), do: "Unavailable"

  defp human(label), do: String.replace(label, "_", " ")
end
