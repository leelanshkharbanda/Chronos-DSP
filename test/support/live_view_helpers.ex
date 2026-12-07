defmodule ChronosWeb.LiveViewHelpers do
  @moduledoc """
  Helpers shared by the simulation LiveView tests: reading socket assigns,
  draining pushed frames, and pausing the simulation before asserting.
  """

  @doc "Returns the LiveView's socket assigns."
  def assigns(view), do: :sys.get_state(view.pid).socket.assigns

  @doc "Clicks the simulation toggle and drains the frames it pushes."
  def pause_and_drain(view) do
    Phoenix.LiveViewTest.render_click(view, "toggle")
    drain_frames(view)
  end

  @doc """
  Receives pushed `sim_frame` events until none are queued.

  `timeout` is how long to wait for the next frame once the queue looks empty;
  the default 0 drains only frames already delivered.
  """
  def drain_frames(view, timeout \\ 0) do
    %{proxy: {ref, _topic, _pid}} = view

    receive do
      {^ref, {:push_event, "sim_frame", _payload}} -> drain_frames(view, timeout)
    after
      timeout -> :ok
    end
  end
end
