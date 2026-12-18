defmodule ChronosWeb.SpatialControls do
  @moduledoc false
  use Phoenix.Component

  attr(:nodes, :list, required: true)
  attr(:config, :map, required: true)
  attr(:revision, :integer, default: nil)
  attr(:running, :boolean, required: true)
  attr(:error, :string, default: nil)

  def controls(assigns) do
    assigns =
      assign(assigns,
        receivers: Enum.filter(assigns.nodes, &(&1.type == "rx")),
        transmitters: Enum.filter(assigns.nodes, &(&1.type == "tx"))
      )

    ~H"""
    <details id="spatial-controls" class="panel">
      <summary>Spatial probe</summary>
      <p>Floor estimate at z = 0. Handoff lines show strongest direct sources, not receiver reassignment or interference.</p>
      <form phx-submit="spatial_config" id="spatial-source-form">
        <label for="spatial-source-mode">Source policy</label>
        <select id="spatial-source-mode" name="mode">
          <option value="legacy" selected={@config.mode == "legacy"}>Legacy floor: strongest direct</option>
          <option value="synchronized_shared" selected={@config.mode == "synchronized_shared"}>Synchronized: shared waveform</option>
          <option value="independent" selected={@config.mode == "independent"}>Independent: serving and interferers</option>
        </select>
        <label for="spatial-receiver">Receiver</label>
        <select id="spatial-receiver" name="receiver">
          <option :for={node <- @receivers} value={node.id} selected={node.id == @config.receiver}>
            {node.id}
          </option>
        </select>
        <label for="spatial-serving">Serving transmitter (explicit modes)</label>
        <select id="spatial-serving" name="serving">
          <option :for={node <- @transmitters} value={node.id} selected={node.id == @config.serving}>
            {node.id}
          </option>
        </select>
        <button type="submit" class="button ghost small">Apply source policy</button>
      </form>
      <p :if={@config.mode != "legacy"}>
        Explicit modes use the same configured transmitter power and gain at Apply time, zero phase offsets, and QPSK when Auto is selected. Reapply after changing the transmitter list.
      </p>
      <p :if={@error} role="alert">{@error}</p>
      <form phx-submit="spatial_probe" id="spatial-probe-form">
        <input type="hidden" name="revision" value={@revision} />
        <label for="spatial-x">X (m)</label>
        <input type="number" id="spatial-x" name="x" value="0" step="any" required />
        <label for="spatial-y">Y (m)</label>
        <input type="number" id="spatial-y" name="y" value="0" step="any" required />
        <label for="spatial-z">Z (m)</label>
        <input type="number" id="spatial-z" name="z" value="0" min="-5" max="5" step="any" required />
        <button type="submit" class="button ghost small" disabled={@running}>
          Calculate full receiver at point
        </button>
        <span :if={@running}>Pause to select an exact tick.</span>
      </form>
      <div id="spatial-probe-result" phx-update="ignore" role="status" aria-live="polite"></div>
    </details>
    """
  end
end
