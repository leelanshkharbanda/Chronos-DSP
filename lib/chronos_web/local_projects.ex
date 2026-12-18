defmodule ChronosWeb.LocalProjects do
  @moduledoc false
  import Plug.Conn

  alias Chronos.{DSP, Project}
  alias Chronos.Desktop.Session
  alias Chronos.Project.{Case, Error, Store}
  alias ChronosWeb.LocalProjects.Panel

  @id_pattern ~r/\A[0-9a-f]{32}\z/
  @revision_pattern ~r/\A[1-9][0-9]{0,15}\z/
  @revision_max 9_007_199_254_740_991

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = fetch_session(conn)

    if local_request?(conn) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
    else
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(404, "Not found.")
      |> halt()
    end
  end

  def local_request?(%Plug.Conn{} = conn) do
    enabled?(get_session(conn)) and conn.host == "127.0.0.1" and
      conn.port == Session.config().port and conn.remote_ip == {127, 0, 0, 1}
  end

  def enabled?(session) do
    with true <- Session.enabled?(),
         %{project_root: root, instance: instance, port: port}
         when is_binary(root) and is_binary(instance) and port in 1..65_535 <- Session.config(),
         true <- Path.type(root) == :absolute do
      Session.verified?(session) and DSP.nif_loaded?()
    else
      _ -> false
    end
  end

  def store(session) do
    if enabled?(session) do
      Store.open(Session.config().project_root)
    else
      error(:not_found, "project", "Local projects require an authorized Chronos Studio session.")
    end
  end

  def load(%{"project_id" => id}, session) do
    with {:ok, store} <- store(session),
         {:ok, id} <- id(id),
         {:ok, draft} <- Store.open_project(store, id),
         {:ok, item} <- Project.case_for(draft.snapshot.project, nil) do
      {:ok, %{draft: draft, case: item}}
    end
  end

  def load(_, _), do: error(:not_found, "project", "This project is not available.")

  def id(value) when is_binary(value) do
    if Regex.match?(@id_pattern, value) do
      {:ok, value}
    else
      error(:not_found, "project", "This project is not available.")
    end
  end

  def id(_), do: error(:not_found, "project", "This project is not available.")

  def revision(value) when is_binary(value) do
    with true <- Regex.match?(@revision_pattern, value),
         {number, ""} when number <= @revision_max <- Integer.parse(value) do
      {:ok, number}
    else
      _ -> error(:invalid_input, "revision", "Choose a revision shown on this page.")
    end
  end

  def revision(_), do: error(:invalid_input, "revision", "Choose a revision shown on this page.")

  # Explicitly invoked after a validated settings, receiver, or stage edit.
  # Playback and transport changes never visit this seam.
  # A stage edit cannot overwrite the user's last accepted RF observation.
  # The bench asks the user to reacquire or explicitly switch back to the raw preview.
  def note_edit(_previous, %{assigns: %{rf_case: %Case{}}} = updated), do: updated

  def note_edit(
        _previous,
        %{assigns: %{local_project_session: session, sim: pid}} = updated
      )
      when is_map(session) and is_pid(pid) do
    if enabled?(session) do
      case capture(pid) do
        {:ok, item} ->
          Phoenix.LiveView.send_update(Panel, id: "local-project", edited_case: item)

        {:error, %Error{}} ->
          Phoenix.LiveView.send_update(Panel, id: "local-project", capture_error: true)
      end
    end

    updated
  end

  def note_edit(_previous, updated), do: updated

  def capture(pid, receiver \\ nil, experiment \\ nil)

  def capture(pid, receiver, experiment) when is_pid(pid) do
    Project.capture(pid, "captured", receiver, experiment)
  catch
    :exit, _ ->
      error(:render_failed, "project", "The current measurement is no longer available.")
  end

  def capture(_, _, _),
    do: error(:render_failed, "project", "Wait for the measurement before saving.")

  def initial_draft(%Case{} = item) do
    with {:ok, project} <-
           Project.new(%{item | id: "baseline"}, [%{item | id: "working"}], "working") do
      Store.new(project, "Untitled project")
    end
  end

  def update_case(%Project{} = project, %Case{} = item) do
    {:ok, active} = Project.case_for(project, nil)

    cond do
      same_inputs?(active, item) ->
        {:ok, project}

      active.id == project.baseline.id or pinned_rf?(active.id) ->
        add_case(project, item)

      true ->
        variants =
          Enum.map(project.variants, fn variant ->
            if active.id == variant.id, do: %{item | id: active.id}, else: variant
          end)

        {:ok, %{project | variants: variants}}
    end
  end

  def add_case(%Project{} = project, %Case{} = item),
    do: append_case(project, item, "variant", true)

  def pin_rf_case(%Project{} = project, %Case{experiment: %{}, experiment_evidence: %{}} = item) do
    if Enum.any?(project.variants, &(pinned_rf?(&1.id) and same_inputs?(&1, item))),
      do: {:ok, project},
      else: append_case(project, item, "rf-pin", false)
  end

  def pinned_rf?(id), do: Regex.match?(~r/\Arf-pin-[1-9][0-9]*\z/, id)

  defp append_case(project, item, prefix, activate?) do
    ids = MapSet.new([project.baseline.id | Enum.map(project.variants, & &1.id)])

    id =
      Enum.find_value(1..32, fn n ->
        candidate = "#{prefix}-#{n}"
        if !MapSet.member?(ids, candidate), do: candidate
      end)

    if length(project.variants) < 31 do
      active = if activate?, do: id, else: project.active_variant
      {:ok, %{project | variants: project.variants ++ [%{item | id: id}], active_variant: active}}
    else
      error(:invalid_input, "case", "This project already contains the maximum of 32 cases.")
    end
  end

  defp same_inputs?(left, right) do
    left.receiver_id == right.receiver_id and
      left.experiment == right.experiment and
      (is_nil(left.experiment) or left.experiment_evidence == right.experiment_evidence) and
      %{left.settings | tick: 0} == %{right.settings | tick: 0} and
      comparable_world(left.checkpoint.world) == comparable_world(right.checkpoint.world) and
      left.checkpoint.held_nodes == right.checkpoint.held_nodes
  end

  defp comparable_world(world), do: %{world | time_s: 0.0}

  def error(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}
end
