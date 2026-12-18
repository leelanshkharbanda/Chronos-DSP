defmodule Chronos.Project do
  @moduledoc """
  A portable experiment: one baseline, ordered variants and a selected case.

  Each case contains a complete simulation checkpoint and observed results.
  Opening never reads the named scene store and never replaces a running
  session. A case can be replayed at its checkpoint or continued forward.
  """

  alias Chronos.{Channel, DSP, Experiment, RunState, SimServer}
  alias Chronos.Project.Codec

  defmodule Case do
    @moduledoc "One checkpoint and its observed output for a selected receiver."
    @enforce_keys [:id, :settings, :receiver_id, :checkpoint, :provenance, :expected]
    defstruct @enforce_keys ++ [:experiment, :experiment_evidence]
  end

  defmodule Error do
    @moduledoc "A project error suitable for a file picker or command-line diagnostic."
    defexception [:code, :field, :message]
  end

  @enforce_keys [:baseline, :variants, :active_variant]
  defstruct @enforce_keys

  @doc "Version of the propagation implementation recorded in the portable file."
  defdelegate model_version(), to: Channel

  @doc "Propagation revision shared by every case in this project."
  def model_version(%__MODULE__{baseline: baseline}), do: baseline.settings.model_version

  @doc "Schema version used for legacy projects without RF experiments."
  defdelegate schema_version(), to: Codec

  @doc "Schema version used when this project is written."
  defdelegate schema_version(project), to: Codec

  @doc "Maximum project file size in bytes."
  defdelegate max_bytes(), to: Codec

  @doc "DSP engine available to this installation, not the one recorded in a file."
  def engine_provenance,
    do: engine_provenance(if(DSP.nif_loaded?(), do: :native, else: :reference))

  @doc "Version metadata for the engine reported by a rendered frame."
  defdelegate engine_provenance(engine), to: DSP, as: :provenance

  @doc "Checked precision of the portable wall exercise on this Mac."
  def precision do
    %{
      "state" => "round-trip binary64 JSON numbers",
      "sample_storage" => "binary32 DSP samples stored as JSON numbers",
      "sample_abs_tolerance" => 1.0e-8,
      "metric_abs_tolerance" => 1.0e-8,
      "sample_power_abs_tolerance" => 1.0e-12,
      "path_point_abs_tolerance_m" => 1.0e-12,
      "path_gain_abs_tolerance" => 1.0e-12,
      "path_delay_abs_tolerance_s" => 1.0e-15,
      "path_doppler_abs_tolerance_hz" => 1.0e-8,
      "csv_sample_decimals" => 6
    }
  end

  @doc "Captures one case atomically, including the effective settings and raw receive block."
  def capture(pid, id, receiver_id \\ nil), do: capture(pid, id, receiver_id, nil)

  @doc "Captures raw stage preview and, when provided, an explicit RF observation at the same tick."
  def capture(pid, id, receiver_id, experiment) do
    with {:ok, {settings, checkpoint, receiver, observation}} <-
           SimServer.capture_project(pid, receiver_id) do
      item = %Case{
        id: id,
        settings: settings,
        receiver_id: to_string(receiver),
        checkpoint: checkpoint,
        provenance: observed_provenance(observation.frame),
        expected: expected(observation)
      }

      with {:ok, item} <- capture_experiment(item, experiment), do: Codec.validate_case(item)
    else
      {:error, why} -> runtime_error(why)
    end
  end

  defp capture_experiment(item, nil), do: {:ok, item}

  defp capture_experiment(item, doc) do
    world = item.checkpoint.world
    opts = RunState.render_opts(item.settings)

    with {:ok, parsed} <- Experiment.parse(doc, world, item.settings.channel_model),
         {:ok, observation} <-
           Experiment.render(Map.put(parsed, :embedded, true), world, item.receiver_id, opts) do
      {:ok,
       %{
         item
         | experiment: parsed.document,
           experiment_evidence: Experiment.evidence(parsed, observation)
       }}
    end
  end

  @doc "Assembles and validates a baseline, ordered variants and active selection."
  def new(%Case{} = baseline, variants, active_variant) when is_list(variants) do
    project = %__MODULE__{baseline: baseline, variants: variants, active_variant: active_variant}

    with {:ok, _encoded} <- encode(project), do: {:ok, project}
  end

  @doc "Encodes a validated project as a portable JSON document."
  defdelegate encode(project), to: Codec

  @doc "Decodes a portable project without starting a session or changing any data."
  defdelegate decode(binary), to: Codec

  @doc "Opens and validates a project file without modifying it."
  defdelegate read(path), to: Codec

  @doc "Reads the project and SHA-256 of the same validated file bytes."
  defdelegate read_with_digest(path), to: Codec

  @doc "Finds a case by exact ID. A nil ID selects the saved active case."
  def case_for(%__MODULE__{} = project, id) do
    requested = id || project.active_variant

    case Enum.find([project.baseline | project.variants], &(&1.id == requested)) do
      nil -> error(:invalid_input, "variant", "No case has that ID.")
      item -> {:ok, item}
    end
  end

  @doc """
  Opens a raw-preview simulation process at a case's checkpoint with the saved
  receiver selected. Use render/3 for a saved RF policy.
  Call close_session/1 when done. The caller's other sessions are unaffected.
  """
  def open_session(project, id \\ nil) do
    with {:ok, item} <- case_for(project, id),
         {:ok, pid} <- SimServer.start_project(item.settings, item.checkpoint, item.receiver_id) do
      {:ok, pid}
    else
      {:error, %Error{}} = failure -> failure
      {:error, why} -> runtime_error(why)
    end
  end

  @doc "Closes a process opened by open_session/2."
  def close_session(pid) do
    GenServer.stop(pid)
  catch
    :exit, :noproc -> :ok
    :exit, {:noproc, _} -> :ok
  end

  @doc """
  Observes a tick in an open project session and leaves it selected.
  For a range, call with increasing ticks on the same session. A tick before
  the current position is unavailable: files do not contain the edit history.
  """
  def observe(pid, tick, receiver_id \\ nil) do
    case SimServer.observe_project(pid, tick, receiver_id) do
      {:ok, observation} -> {:ok, observation}
      {:error, why} -> runtime_error(why)
    end
  end

  @doc "Reruns a selected or later tick in a temporary session, optionally for another receiver."
  def render(project, id \\ nil, opts \\ []) do
    with {:ok, item} <- case_for(project, id),
         {:ok, pid} <- open_session(project, id) do
      try do
        render_case(pid, item, opts)
      after
        close_session(pid)
      end
    end
  end

  defp render_case(pid, %Case{experiment: nil} = item, opts) do
    observe(pid, Keyword.get(opts, :tick, item.settings.tick), Keyword.get(opts, :receiver_id))
  end

  defp render_case(pid, item, opts) do
    tick = Keyword.get(opts, :tick, item.settings.tick)
    receiver = Keyword.get(opts, :receiver_id, item.receiver_id)

    with {:ok, experiment} <-
           Experiment.parse(item.experiment, item.checkpoint.world, item.settings.channel_model),
         {:ok, {world, selected_receiver, render_opts}} <-
           SimServer.observe_world_project(pid, tick, receiver) do
      Experiment.render(
        Map.put(experiment, :embedded, true),
        world,
        selected_receiver,
        render_opts
      )
    else
      {:error, %Error{}} = error -> error
      {:error, reason} -> runtime_error(reason)
    end
  end

  @doc false
  def render_batch_case(%Case{experiment: %{}}, _tick, _receiver_id),
    do:
      error(:invalid_input, "case_id", "Batch sweeps do not run explicit RF experiment policies.")

  def render_batch_case(%Case{} = item, tick, receiver_id) do
    case SimServer.start_batch_project(item.settings, item.checkpoint, receiver_id) do
      {:ok, pid} ->
        try do
          observe(pid, tick, receiver_id)
        catch
          :exit, _ -> runtime_error(:session_stopped)
        after
          close_session(pid)
        end

      {:error, why} ->
        runtime_error(why)
    end
  end

  defp observed_provenance(frame) do
    case get_in(frame, [:metrics, :radio, :engine]) do
      nil -> engine_provenance()
      engine -> engine_provenance(engine)
    end
  end

  defp expected(%{frame: frame, samples: samples}) do
    %{
      "effective_seed" => frame.effective_seed,
      "paths" =>
        Enum.map(frame.paths, fn path ->
          Map.new(path, fn {key, value} -> {Atom.to_string(key), value} end)
        end),
      "samples" => Enum.map(samples, &Tuple.to_list/1),
      "metrics" => %{
        "sample_power_linear" => frame.metrics.received_power,
        "path_sum_dbm" => Map.get(frame.metrics, :received_power_dbm),
        "noise_power_dbm" => Map.get(frame.metrics, :noise_power_dbm),
        "path_count" => frame.metrics.path_count,
        "modulation" => frame.metrics.modulation,
        "ber" => frame.metrics.ber
      }
    }
  end

  defp runtime_error(:invalid_tick),
    do:
      error(
        :invalid_input,
        "tick",
        "Select a tick at or after the checkpoint, up to #{RunState.max_tick()}."
      )

  defp runtime_error(:unknown_receiver),
    do: error(:invalid_input, "receiver_id", "Select an existing receiver in the case.")

  defp runtime_error(why),
    do: error(:render_failed, "case", "Cannot render this case: #{inspect(why)}")

  defp error(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}
end
