defmodule ChronosWeb.LocalSweeps.View do
  @moduledoc false
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  alias Chronos.RunState.Options
  alias Chronos.Sweep.{Plan, Results}
  alias ChronosWeb.LocalSweeps.{Input, Plot, Store}

  attr(:source, :map, required: true)
  attr(:item, :map, required: true)
  attr(:form, :map, required: true)
  attr(:preview, :map, required: true)
  attr(:recent, :list, required: true)
  attr(:materials, :list, required: true)

  def builder(assigns) do
    {minimum, maximum} = Options.tx_power_range()

    assigns =
      assign(assigns,
        power_sources: Plan.power_sources(assigns.item),
        power_range: "#{minimum} to #{maximum}"
      )

    ~H"""
    <header class="sweep-heading">
      <p class="sweep-kicker">Local studies / <%= @source.name %></p>
      <h1>Parameter sweep</h1>
      <p class="project-muted">Compare a saved case across material, carrier frequency, transmitter power and seeds.</p>
    </header>
    <div class="sweep-builder">
      <section class="sweep-sheet" aria-labelledby="sweep-input-heading">
        <h2 id="sweep-input-heading">Study inputs</h2>
        <p class="project-muted" id="sweep-generation">Saved revision <%= @source.revision %> only. Unsaved edits are not included.</p>
        <form phx-change="case" id="sweep-case-picker" class="sweep-field">
          <label for="sweep-case">Saved case</label>
          <select id="sweep-case" name="case_id">
            <option :for={item <- Input.cases(@source.project)} value={item.id} selected={@item.id == item.id}>
              <%= item.id %> · tick <%= item.settings.tick %>
            </option>
          </select>
        </form>
        <p :if={@item.experiment} id="sweep-saved-policy" class="project-muted">
          This case keeps its saved RF policy: <strong><%= rf_mode(@item.experiment) %></strong>.
          The study changes only the axes below.
        </p>
        <form id="sweep-form" phx-submit="preview" phx-change="edit" class="sweep-fields">
          <div class="sweep-field">
            <label for="sweep-wall">Wall</label>
            <select id="sweep-wall" name="sweep[wall_id]">
              <option value="" selected={@form["wall_id"] == ""}>Do not change a wall</option>
              <option :for={wall <- Input.walls(@item)} value={to_string(wall.id)} selected={to_string(wall.id) == @form["wall_id"]}>
                <%= wall.id %> · <%= wall.material %>
              </option>
            </select>
          </div>
          <fieldset :if={Input.walls(@item) != []}>
            <legend>Materials</legend>
            <p class="project-muted">Select a wall to vary materials. Leave all unchecked to keep the saved material.</p>
            <div class="sweep-choices">
              <label :for={material <- @materials}>
                <input type="checkbox" name="sweep[materials][]" value={to_string(material.id)} checked={to_string(material.id) in @form["materials"]} />
                <%= material.name %>
              </label>
            </div>
          </fieldset>
          <div class="sweep-field">
            <label for="sweep-carriers">Carrier frequencies (Hz)</label>
            <input id="sweep-carriers" name="sweep[carrier_hz]" value={@form["carrier_hz"]} placeholder={@item.settings.carrier_freq_hz} maxlength="512" aria-describedby="sweep-carriers-help" />
            <p id="sweep-carriers-help" class="project-muted">Comma-separated whole numbers, for example 2400000000, 5800000000. Blank keeps the saved carrier.</p>
          </div>
          <div class="sweep-field">
            <label for="sweep-tx-powers">Transmitter powers (dBm)</label>
            <input id="sweep-tx-powers" name="sweep[tx_power_dbm]" value={@form["tx_power_dbm"]} placeholder={if(@power_sources == [], do: @item.settings.tx_power, else: "Keep saved powers")} maxlength="512" aria-describedby="sweep-tx-powers-help"/>
            <p id="sweep-tx-powers-help" class="project-muted">
              Enter comma-separated whole values from <%= @power_range %> dBm. Blank keeps the saved power settings.
              <%= if @power_sources == [], do: "The same setting applies to each transmitter.", else: "Choose the one named transmitter to vary. All others are unchanged." %>
              Relative receiver modes still show linear power, not dBm.
            </p>
          </div>
          <div :if={@power_sources != []} class="sweep-field">
            <label for="sweep-tx-source">Transmitter to vary</label>
            <select id="sweep-tx-source" name="sweep[tx_source_key]">
              <option value="" selected={@form["tx_source_key"] == ""}>Keep all saved powers</option>
              <option :for={source <- @power_sources} value={source.source_key} selected={@form["tx_source_key"] == source.source_key}>
                <%= source.source_key %> (<%= source.transmitter_id %>) · <%= source.saved_dbm %> dBm saved
              </option>
            </select>
          </div>
          <fieldset>
            <legend>Receivers</legend>
            <p class="project-muted">Blank keeps the saved receiver: <%= @item.receiver_id || "none" %>.</p>
            <div class="sweep-choices">
              <label :for={id <- Input.receivers(@item)}>
                <input type="checkbox" name="sweep[receiver_ids][]" value={id} checked={id in @form["receiver_ids"]} /> <%= id %>
              </label>
            </div>
          </fieldset>
          <div class="sweep-field">
            <label for="sweep-ticks">Ticks (0.1 s steps)</label>
            <input id="sweep-ticks" name="sweep[ticks]" value={@form["ticks"]} placeholder={@item.settings.tick} maxlength="512" aria-describedby="sweep-ticks-help" />
            <p id="sweep-ticks-help" class="project-muted">Enter comma-separated ticks at or after <%= @item.settings.tick %>. Blank keeps the saved tick.</p>
          </div>
          <div class="sweep-input-pair">
            <div class="sweep-field">
              <label for="sweep-seeds">Base seeds (integers)</label>
              <input id="sweep-seeds" name="sweep[seeds]" value={@form["seeds"]} placeholder={@item.settings.seed} maxlength="512" aria-describedby="sweep-seeds-help" />
            </div>
            <div class="sweep-field">
              <label for="sweep-repetitions">Repetitions per setting</label>
              <input id="sweep-repetitions" name="sweep[repetitions]" value={@form["repetitions"]} placeholder="1" inputmode="numeric" maxlength="2" aria-describedby="sweep-seeds-help" />
            </div>
          </div>
          <p id="sweep-seeds-help" class="project-muted">Enter comma-separated base seeds, or use one starting seed and a repetition count for consecutive seeds. Blank keeps seed <%= @item.settings.seed %>.</p>
          <button type="submit" class="project-button is-primary">Preview study</button>
        </form>
      </section>
      <aside class="sweep-builder-side">
        <section class="sweep-sheet" aria-labelledby="sweep-preview-heading">
          <h2 id="sweep-preview-heading">Run preview</h2>
          <p :if={!@preview} class="project-muted">Preview to check the number of runs and the cost before starting.</p>
          <div :if={@preview} id="sweep-preview" tabindex="-1" role="region" aria-labelledby="sweep-preview-heading" phx-mounted={JS.focus(to: "#sweep-preview")}>
            <.preview details={@preview.details} />
            <dl class="sweep-facts">
              <div><dt>Saved revision</dt><dd><%= @source.revision %></dd></div>
              <div><dt>Snapshot SHA-256</dt><dd><code><%= @source.snapshot_sha256 %></code></dd></div>
            </dl>
            <p class="project-muted">Cost is counted in operations, not seconds. Only one background case runs at a time.</p>
            <button type="button" class="project-button is-primary" phx-click="start">Start study</button>
          </div>
        </section>
        <section :if={@recent != []} class="sweep-sheet" aria-labelledby="sweep-recent-heading">
          <h2 id="sweep-recent-heading">Saved studies</h2>
          <ul class="project-rows">
            <li :for={study <- @recent}>
              <a href={Store.path(@source.project_id, study.id)}>
                <%= study.metadata["spec"]["case_id"] %> · revision <%= study.metadata["revision"] %> · <code><%= String.slice(study.id, 0, 10) %></code>
              </a>
            </li>
          </ul>
        </section>
      </aside>
    </div>
    """
  end

  attr(:details, :map, required: true)

  defp preview(assigns) do
    ~H"""
    <p class="sweep-count" id="sweep-case-count"><%= @details.case_count %> / <%= @details.estimate.limits.cases %> allowed cases</p>
    <dl class="sweep-facts">
      <div><dt>Case</dt><dd><%= @details.source_case_id %></dd></div>
      <div><dt>Propagation model</dt><dd><%= @details.model_version %></dd></div>
      <div :if={@details[:experiment]}><dt>Saved RF policy</dt><dd><%= rf_mode(@details.experiment.document) %></dd></div>
      <div :if={@details[:experiment]}><dt>Policy SHA-256</dt><dd><code><%= @details.experiment.sha256 %></code></dd></div>
      <div :if={get_in(@details, [:experiment, :document, "source_policy", "serving_source_key"])}><dt>Serving key</dt><dd><%= get_in(@details, [:experiment, :document, "source_policy", "serving_source_key"]) %> (fixed)</dd></div>
      <div><dt>Wall</dt><dd><%= @details.wall_id || "Unchanged" %></dd></div>
      <div><dt>Materials</dt><dd><%= axis(@details.axes.materials) %></dd></div>
      <div><dt>Carrier (Hz)</dt><dd><%= axis(@details.axes.carrier_hz) %></dd></div>
      <div :if={@details[:power_target]}>
        <dt>Transmitter power (dBm)</dt>
        <dd id="sweep-power-axis"><%= axis(@details.axes.tx_power_dbm) %> · <%= power_target(@details.power_target) %> · saved <%= @details.power_target.saved_dbm %> dBm</dd>
      </div>
      <div><dt>Receivers</dt><dd><%= axis(@details.axes.receiver_ids) %></dd></div>
      <div><dt>Ticks (0.1 s)</dt><dd><%= axis(@details.axes.ticks) %></dd></div>
      <div><dt>Base seeds</dt><dd><%= axis(@details.axes.seeds) %></dd></div>
      <div><dt><%= if @details[:experiment], do: "Raw capture", else: "Samples" %></dt><dd id="sweep-capture-cost"><%= @details.estimate.complex_samples %> complex samples<%= if @details[:experiment], do: " (#{@details.estimate.capture_samples_per_case} per case)" %></dd></div>
      <div :if={@details[:experiment]}><dt>DSP render upper bound</dt><dd><%= @details.estimate.dsp_render_sample_bound %> / <%= @details.estimate.limits.dsp_render_samples %> sample operations (<%= @details.estimate.dsp_calls_per_case_bound %> blocks per case)</dd></div>
      <div><dt>World steps</dt><dd><%= @details.estimate.world_tick_steps %> / <%= @details.estimate.limits.world_tick_steps %></dd></div>
      <div><dt>Geometry work</dt><dd><%= @details.estimate.relative_geometry_work %> / <%= @details.estimate.limits.relative_geometry_work %> relative units</dd></div>
    </dl>
    <p class="project-muted"><%= @details.seed_policy %></p>
    <p :if={@details[:studio_setting_overrides] not in [nil, []]} class="project-muted">Per-source gain, phase, modulation, waveform seed and serving identity stay fixed. Only the named power target can override a saved source power. A carrier sweep changes the common carrier.</p>
    <p :if={is_number(@details.wall_reflection_override_db)} class="project-muted">
      This case overrides reflection loss at <%= @details.wall_reflection_override_db %> dB. The material still controls transmission and diffraction.
    </p>
    """
  end

  attr(:job, :map, required: true)
  attr(:view, :map, required: true)
  attr(:selected, :string, required: true)
  attr(:summaries, :list, required: true)

  def ledger(assigns) do
    view = assigns.view
    job = assigns.job
    selected = Enum.find(job.plan.runs, &(&1.id == assigns.selected))
    reference = reference(job.plan, selected, view.rows)

    assigns =
      assign(assigns,
        active: view.status in [:running, :stopping],
        selected_input: selected,
        selected_row: view.rows[assigns.selected],
        reference: reference,
        power_basis: Plot.power_basis(view.rows, job.plan.experiment == nil),
        url: Store.path(job.project_id, job.id),
        details: Plan.preview(job.plan)
      )

    ~H"""
    <header class="sweep-heading">
      <p class="sweep-kicker">Local studies / Frozen revision <%= @job.metadata["revision"] %></p>
      <h1>Parameter sweep</h1>
      <p class="project-muted"><%= @job.plan.source.id %> · <%= @job.metadata["model_version"] %> · Study <code><%= String.slice(@job.id, 0, 10) %></code></p>
    </header>
    <section class="sweep-sheet sweep-progress" aria-labelledby="sweep-progress-heading">
      <div class="project-heading">
        <h2 id="sweep-progress-heading">Progress</h2>
        <div class="project-actions">
          <button :if={@active} phx-click="stop" type="button" class="project-button" disabled={@view.status == :stopping}>Stop after current case</button>
          <button :if={!@active && @view.progress.completed < @view.progress.total} phx-click="resume" type="button" class="project-button is-primary"><%= if @view.status == :ready, do: "Start study", else: "Resume remaining cases" %></button>
          <button :if={!@active && @view.progress.failed > 0} phx-click="retry" type="button" class="project-button">Retry failed cases only</button>
        </div>
      </div>
      <p id="sweep-state" role="status" aria-live="polite" data-state={@view.status}>
        <strong><%= state(@view.status) %></strong> ·
        <span id="sweep-completed"><%= @view.progress.completed %></span> / <%= @view.progress.total %> recorded ·
        <%= @view.progress.succeeded %> succeeded · <%= @view.progress.failed %> failed
      </p>
      <progress aria-label="Cases recorded" max={@view.progress.total} value={@view.progress.completed}><%= @view.progress.completed %> / <%= @view.progress.total %></progress>
      <p :if={@view.message} class="project-warning" id="sweep-run-error" role="alert"><%= @view.message %></p>
      <p :if={@view.status in [:partial, :cancelled]} class="project-muted">Recorded rows are kept. Resume runs only missing cases.</p>
    </section>
    <div class="sweep-results">
      <section class="sweep-sheet" aria-labelledby="sweep-ledger-heading">
        <h2 id="sweep-ledger-heading">Case ledger</h2>
        <div class="sweep-scroll" tabindex="0" role="region" aria-label="Scrollable case ledger">
          <table id="sweep-ledger">
            <caption class="project-screen-reader">Planned cases in fixed replay order</caption>
            <thead><tr><th scope="col">Case</th><th scope="col">Material</th><th scope="col">Carrier (Hz)</th><th :if={@details[:power_target]} scope="col">TX power (dBm)</th><th scope="col">Receiver</th><th scope="col">Tick</th><th scope="col">Base seed</th><th scope="col">State</th><th scope="col">Observed power</th><th scope="col">Block BER</th></tr></thead>
            <tbody>
              <tr :for={run <- @job.plan.runs} id={"sweep-row-#{run.index}"} data-run-id={run.id} data-outcome={outcome(run, @view)} class={if @selected == run.id, do: "is-selected"}>
                <th scope="row"><button type="button" class="project-button" aria-label={"Inspect case #{run.index}"} aria-pressed={to_string(@selected == run.id)} phx-click="select" phx-value-id={run.id}><%= run.index %></button></th>
                <td><%= run.material || "Unchanged" %></td>
                <td><%= run.carrier_hz %></td>
                <td :if={@details[:power_target]}><%= run.tx_power_dbm %></td>
                <td><%= run.receiver_id || "None" %></td>
                <td><%= run.tick %></td>
                <td><%= run.seed %></td>
                <td><%= row_label(outcome(run, @view)) %></td>
                <td><%= power(@view.rows[run.id]) %></td>
                <td><%= ber(@view.rows[run.id]) %></td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="project-muted">BER is a fraction for a finite block. Power carries the unit produced by that case.</p>
      <p :if={@details[:experiment]} class="project-muted">A recorded capture can have failed synchronization. It contributes to capture power, but not to the BER average.</p>
      </section>
      <aside class="sweep-sheet sweep-detail" aria-labelledby="sweep-detail-heading">
        <.detail input={@selected_input} row={@selected_row} reference={@reference} plan={@job.plan} />
      </aside>
    </div>
    <section class="sweep-sheet" aria-labelledby="sweep-summary-heading">
      <h2 id="sweep-summary-heading">Across-seed comparison</h2>
      <p class="project-muted">Grouped by material, carrier, <%= if @details[:power_target], do: "transmitter power, " %>receiver and tick. Power is averaged only in linear renderer units, never dBm. Spread is a descriptive sample standard deviation, not a confidence interval. It needs two or more successful seeds.</p>
      <p :if={@details[:experiment]} class="project-muted">Only scored seeds contribute to BER. Capture count includes failed locks; it does not count evaluated payload symbols.</p>
      <Plot.comparison summaries={@summaries} power_basis={@power_basis} power_target={@details[:power_target]} />
      <h3 id="sweep-table-heading" tabindex="-1">Exact comparison table</h3>
      <div class="sweep-scroll" tabindex="0" role="region" aria-label="Scrollable summary">
        <table id="sweep-summary">
          <caption class="project-screen-reader">All planned groups in the same order as the comparison plots</caption>
          <thead><tr><th scope="col">Group</th><th scope="col">Material</th><th scope="col">Carrier (Hz)</th><th :if={@details[:power_target]} scope="col">TX power (dBm)</th><th scope="col">Receiver</th><th scope="col">Tick</th><th scope="col">Seeds used / planned</th><th scope="col">Samples</th><th scope="col" id="sweep-summary-power-unit">
              Sample power mean / SD
              <span :if={@power_basis.unit} class="project-muted">(<%= @power_basis.unit %>; <%= @power_basis.window %>)</span>
              <span :if={@power_basis.unavailable} class="project-muted">(<%= @power_basis.unavailable %>)</span>
            </th><th scope="col" id="sweep-summary-ber-unit">Block BER mean / SD (fraction of evaluated bits in each scored block)</th><th :if={@details[:experiment]} scope="col">Scored / failed sync</th></tr></thead>
          <tbody>
            <tr :for={{summary, group} <- Enum.with_index(@summaries, 1)} id={"sweep-group-#{group}"}>
              <th scope="row">G<%= group %></th><td><%= summary.material || "Unchanged" %></td><td><%= summary.carrier_hz %></td><td :if={@details[:power_target]}><%= summary.tx_power_dbm %></td><td><%= summary.receiver_id || "None" %></td><td><%= summary.tick %></td>
              <td><%= length(summary.successful_seeds) %> / <%= length(summary.requested_seeds) %><%= if summary.failed_seeds != [], do: " (#{length(summary.failed_seeds)} failed)" %></td>
              <td><%= summary.complex_sample_count %></td>
              <td data-measure="power"><.exact_stats stats={summary.sample_power_linear} withheld={@power_basis.unavailable} /></td>
              <td data-measure="ber"><.exact_stats stats={summary.block_ber} /></td>
              <td :if={@details[:experiment]}><%= summary.block_ber.n %> / <%= length(summary.failed_sync_seeds) %></td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    <section class="sweep-sheet" aria-labelledby="sweep-download-heading">
      <h2 id="sweep-download-heading">Downloads and replay</h2>
      <div class="project-actions sweep-downloads">
        <a :if={@view.progress.completed > 0} class="project-button" href={@url <> "/download/rows.csv"}>Raw rows CSV</a>
        <a :if={@view.progress.completed > 0} class="project-button" href={@url <> "/download/summary.csv"}>Summary CSV</a>
        <a :if={@view.progress.completed > 0} class="project-button" href={@url <> "/download/results.json"}>Results JSON with I/Q</a>
        <a class="project-button" href={@url <> "/download/source.json"}>Frozen project</a>
        <a class="project-button" href={@url <> "/download/spec.json"}>Sweep specification</a>
      </div>
      <details>
        <summary>Exact source and plan</summary>
        <dl class="sweep-facts">
          <div><dt>Saved revision / generation</dt><dd><%= @job.metadata["revision"] %> / <%= @job.metadata["generation"] %></dd></div>
          <div><dt>Snapshot SHA-256</dt><dd><code><%= @job.metadata["snapshot_sha256"] %></code></dd></div>
          <div><dt>Plan ID</dt><dd><code><%= @job.plan.id %></code></dd></div>
        </dl>
        <.preview details={@details} />
      </details>
      <p class="project-muted">Illustrative propagation model, not field calibration. A BER of zero does not establish zero error probability.</p>
    </section>
    """
  end

  attr(:stats, :map, required: true)
  attr(:withheld, :string, default: nil)

  defp exact_stats(assigns) do
    ~H"""
    <span :if={@withheld}><%= @withheld %></span>
    <span :if={!@withheld} data-stat="mean"><%= exact_number(@stats.mean) %></span><span :if={!@withheld}> / </span><span :if={!@withheld} data-stat="sd"><%= exact_number(@stats.sample_sd) %></span>
    """
  end

  defp exact_number(nil), do: "Not recorded"
  defp exact_number(value) when is_float(value), do: Float.to_string(value)
  defp exact_number(value) when is_integer(value), do: Integer.to_string(value)

  attr(:input, :map, required: true)
  attr(:row, :map, required: true)
  attr(:reference, :map, required: true)
  attr(:plan, :map, required: true)

  defp detail(assigns) do
    ~H"""
    <h2 id="sweep-detail-heading">Case <%= @input.index %></h2>
    <dl class="sweep-facts">
      <div><dt>Case ID</dt><dd><code id="sweep-selected-id"><%= @input.id %></code></dd></div>
      <div><dt>Inputs vs saved</dt><dd><%= differences(@plan, @input) %></dd></div>
      <div :if={@plan.power_target}><dt>Transmitter power</dt><dd><%= @input.tx_power_dbm %> dBm · <%= power_target(@plan.power_target) %></dd></div>
      <div :if={@input[:tx_source_key]}><dt>Effective RF policy</dt><dd><code><%= @input.experiment_sha256 %></code></dd></div>
    </dl>
    <p :if={!@row} class="project-muted">No recorded observation yet.</p>
    <p :if={@row && @row["status"] == "error"} id="sweep-selected-error" class="project-warning">
      <strong><%= @row["error"]["field"] %>:</strong> <%= @row["error"]["message"] %>
    </p>
    <dl :if={@row && @row["status"] == "ok"} class="sweep-facts">
      <div><dt>Observed power</dt><dd id="sweep-selected-power" data-unit={unit(@row)} data-value={value(@row, "observed_block_power")}><%= power(@row) %></dd></div>
      <div><dt>Block BER</dt><dd id="sweep-selected-ber"><%= ber(@row) %><%= if is_number(value(@row, "ber")), do: " fraction" %></dd></div>
      <div :if={@plan.experiment}><dt>Receiver model</dt><dd><%= measure(@row, "receiver_model") %></dd></div>
      <div :if={@row["receiver_key"]}><dt>Receiver key</dt><dd><%= @row["receiver_key"] %></dd></div>
      <div :if={@row["serving_source_key"]}><dt>Serving source</dt><dd><%= @row["serving_source_key"] %> (<%= @row["serving_transmitter_id"] %>; fixed)</dd></div>
      <div :if={@plan.experiment}><dt>Synchronization</dt><dd id="sweep-selected-sync"><%= sync(@row) %></dd></div>
      <div :if={@plan.experiment}><dt>Expected SNR</dt><dd><%= ratio(@row, "snr") %></dd></div>
      <div :if={@plan.experiment}><dt>Expected SINR</dt><dd><%= ratio(@row, "sinr") %></dd></div>
      <div :if={@plan.experiment}><dt>Power window</dt><dd><%= power_window(@row) %></dd></div>
      <div><dt>Errors / bits</dt><dd><%= measure(@row, "bit_errors") %> / <%= measure(@row, "bits_evaluated") %></dd></div>
      <div :if={@plan.experiment}><dt>Discarded payload bits</dt><dd><%= measure(@row, "bits_discarded") %></dd></div>
      <div><dt><%= if @plan.experiment, do: "Raw I/Q samples", else: "Complex samples" %></dt><dd id="sweep-selected-samples"><%= measure(@row, "complex_sample_count") %></dd></div>
      <div><dt>Noise seed</dt><dd><%= @row["effective_noise_seed"] %></dd></div>
      <div><dt>Engine</dt><dd><%= if @row["engine_state"] == "not_exercised", do: "Not exercised (zero capture)", else: "#{@row["engine"]["engine"]} #{@row["engine"]["engine_version"]}" %></dd></div>
      <div :if={@reference && @row["id"] != @reference["id"]}>
        <dt>Power vs case <%= @reference["index"] %></dt>
        <dd id="sweep-power-delta" data-reference-id={@reference["id"]} data-value={power_delta(@row, @reference)}><%= comparable_power(@row, @reference) %></dd>
      </div>
      <div>
        <dt>Comparison basis</dt>
        <dd><%= if @reference, do: "Same receiver, tick and base seed", else: "No other recorded case at the same receiver, tick and base seed" %></dd>
      </div>
      <div :if={@reference}>
        <dt>Inputs vs case <%= @reference["index"] %></dt>
        <dd><%= comparison_differences(@reference, @row) %></dd>
      </div>
    </dl>
    """
  end

  defp rf_mode(doc) do
    source =
      case get_in(doc, ["source_policy", "mode"]) do
        "independent" -> "Independent cochannel"
        "synchronized_shared" -> "Synchronized common waveform"
        nil -> nil
      end

    receiver = if doc["receiver_policy"], do: "Trained timing receiver", else: "Raw block"
    [source, receiver] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp ber(row) do
    case value(row, "ber_status") do
      "unsupported" -> "Unsupported"
      "unavailable" -> "Unavailable"
      _ -> measure(row, "ber")
    end
  end

  defp sync(row) do
    case value(row, "sync_status") do
      "failed" -> "Failed (#{value(row, "sync_failure")})"
      "acquired" -> "Acquired"
      "not_supported" -> "Not supported"
      "not_attempted" -> "Not attempted"
    end
  end

  defp ratio(row, field) do
    if is_number(value(row, "#{field}_db")),
      do: "#{measure(row, "#{field}_db")} dB",
      else: ratio_state(value(row, "#{field}_state"))
  end

  defp ratio_state("no_noise"), do: "Unavailable (no noise)"
  defp ratio_state("no_interference_or_noise"), do: "Unavailable (no interference or noise)"
  defp ratio_state("no_signal"), do: "Unavailable (no signal)"

  defp ratio_state("no_desired_signal_in_retained_paths"),
    do: "Unavailable (no desired signal in retained paths)"

  defp ratio_state("unsupported"), do: "Unsupported"
  defp ratio_state(_), do: "Unavailable"

  defp power_window(row) do
    case value(row, "observed_power_window") do
      "nominal_payload_before_correction" -> "Nominal payload, before correction"
      "full_capture_before_correction" -> "Full capture, before correction"
    end
  end

  defp reference(%{runs: runs}, selected, rows) when not is_nil(selected) do
    Enum.find_value(runs, fn run ->
      if run.id != selected.id and run.receiver_id == selected.receiver_id and
           run.tick == selected.tick and run.seed == selected.seed do
        successful(rows[run.id])
      end
    end)
  end

  defp reference(_, _, _), do: nil

  defp successful(%{"status" => "ok"} = row), do: row
  defp successful(_), do: nil

  defp outcome(run, view) do
    cond do
      view.current == run.id -> "running"
      row = view.rows[run.id] -> row["status"]
      view.status in [:partial, :cancelled, :failed] -> "unrecorded"
      true -> "queued"
    end
  end

  defp row_label("running"), do: "Running"
  defp row_label("ok"), do: "Complete"
  defp row_label("error"), do: "Failed"
  defp row_label("unrecorded"), do: "Not recorded"
  defp row_label(_), do: "Queued"

  defp state(:ready), do: "Ready"
  defp state(:running), do: "Running"
  defp state(:stopping), do: "Stopping"
  defp state(:partial), do: "Partial study"
  defp state(:cancelled), do: "Stopped"
  defp state(:failed), do: "Output interrupted"
  defp state(:completed), do: "Complete"
  defp state(:completed_with_errors), do: "Complete with failed cases"

  defp axis([nil]), do: "Unchanged"
  defp axis(values), do: Enum.join(values, ", ")

  defp power(row) do
    if unit(row), do: "#{measure(row, "observed_block_power")} #{unit(row)}", else: "Not recorded"
  end

  defp unit(row), do: get_in(row, ["measurement", "power_unit"])
  defp measure(row, key), do: number(value(row, key))
  defp value(row, key), do: get_in(row, ["measurement", key])

  defp power_delta(row, reference) do
    current = value(row, "observed_block_power")
    base = value(reference, "observed_block_power")

    if unit(row) == unit(reference) and is_number(current) and is_number(base),
      do: current - base
  end

  defp comparable_power(row, reference) do
    unit = unit(row)

    cond do
      unit != unit(reference) ->
        "Incomparable units (#{unit} / #{unit(reference)})"

      delta = power_delta(row, reference) ->
        "#{number(delta)} #{if(unit == "dBm", do: "dB", else: unit)}"

      true ->
        "Unavailable"
    end
  end

  defp number(nil), do: "Not recorded"
  defp number(value) when is_integer(value), do: to_string(value)

  defp number(value) when is_float(value),
    do: :io_lib.format("~.6g", [value]) |> IO.iodata_to_binary()

  defp number(value), do: to_string(value)

  defp power_target(%{source_key: nil}), do: "same setting for each transmitter"
  defp power_target(%{source_key: key, transmitter_id: id}), do: "#{key} (#{id}) only"

  @comparison_axes [
    {"material", "material"},
    {"carrier_hz", "carrier (Hz)"},
    {"tx_power_dbm", "TX power (dBm)"}
  ]
  @source_axes @comparison_axes ++
                 [{"receiver_id", "receiver"}, {"tick", "tick"}, {"seed", "base seed"}]

  defp differences(plan, run),
    do: describe_differences(@source_axes, Results.differences_from_source(plan, run))

  defp comparison_differences(reference, row) do
    differences =
      for {axis, _} <- @comparison_axes,
          reference[axis] !== row[axis],
          into: %{},
          do: {axis, %{"from" => reference[axis], "to" => row[axis]}}

    describe_differences(@comparison_axes, differences)
  end

  defp describe_differences(labels, differences) do
    descriptions =
      for {axis, label} <- labels,
          %{"from" => from, "to" => to} <- [differences[axis]],
          do: "#{label}: #{from || "unchanged"} → #{to || "unchanged"}"

    if descriptions == [], do: "No differences", else: Enum.join(descriptions, "; ")
  end
end
