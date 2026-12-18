defmodule ChronosWeb.FloorReferenceControls do
  @moduledoc false
  use Phoenix.Component

  alias Chronos.FloorReference

  attr(:reference, :any, required: true)
  attr(:error, :string, default: nil)

  def controls(assigns) do
    assigns =
      assign(assigns,
        max_bytes: FloorReference.max_bytes(),
        max_dim: FloorReference.max_dimension()
      )

    ~H"""
    <details id="world-floor-reference">
      <summary>Scaled floor image</summary>
      <p>Use a local PNG or JPEG, up to 256 KiB and 1536 pixels on each side. The image does not block signals.</p>
      <form id="world-floor-calibration" phx-hook="FloorReferenceFile" data-limit={@max_bytes}
        data-dimension={@max_dim} aria-label="Calibrate floor image">
        <label for="world-floor-file">Choose floor image</label>
        <input id="world-floor-file" type="file" accept="image/png,image/jpeg" required />
        <img id="world-floor-preview" alt="Calibration preview" style="max-width: 100%" hidden />
        <p id="world-floor-note" role="status">Choose an image. Pick two points on the preview or enter their pixel coordinates.</p>
        <label for="world-floor-ax">A · X (px)</label>
        <input id="world-floor-ax" type="number" name="ax" min="0" step="any" required />
        <label for="world-floor-ay">A · Y (px)</label>
        <input id="world-floor-ay" type="number" name="ay" min="0" step="any" required />
        <label for="world-floor-bx">B · X (px)</label>
        <input id="world-floor-bx" type="number" name="bx" min="0" step="any" required />
        <label for="world-floor-by">B · Y (px)</label>
        <input id="world-floor-by" type="number" name="by" min="0" step="any" required />
        <label for="world-floor-length">Distance from A to B (m)</label>
        <input id="world-floor-length" type="number" name="distance" min="0.01" max="10" step="any" required />
        <label for="world-floor-x">Place A at world X (m)</label>
        <input id="world-floor-x" type="number" min="-5" max="5" step="any" name="x" value="0" required />
        <label for="world-floor-y">Place A at world Y (m)</label>
        <input id="world-floor-y" type="number" min="-5" max="5" step="any" name="y" value="0" required />
        <button type="submit" class="button small">Apply scale and image</button>
      </form>
      <p :if={@error} id="world-floor-error" role="alert"><%= @error %></p>
      <p :if={@reference} id="world-floor-active" role="status">Calibrated floor image is on the stage.</p>
      <button :if={@reference} type="button" class="button small" phx-click="remove_floor_reference">Remove floor image</button>
    </details>
    """
  end
end
