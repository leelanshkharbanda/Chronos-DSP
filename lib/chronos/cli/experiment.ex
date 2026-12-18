defmodule Chronos.CLI.Experiment do
  @moduledoc false

  alias Chronos.{CLI, SimServer}
  alias Chronos.Experiment, as: Config
  alias Chronos.CLI.{Result, SourceResult}
  @max_bytes 65_536

  def open(nil, %{experiment: nil}), do: {:ok, nil}

  def open(nil, selected) do
    with {:ok, experiment} <-
           Config.parse(
             selected.experiment,
             selected.checkpoint.world,
             selected.settings.channel_model
           ) do
      {:ok, Map.put(experiment, :embedded, true)}
    end
  end

  def open(_path, %{experiment: experiment}) when not is_nil(experiment) do
    CLI.error(
      :invalid_input,
      "--experiment",
      "The selected case already embeds an RF experiment. Select an unconfigured case to use a sidecar."
    )
  end

  def open(path, selected) do
    with {:ok, bytes} <- read(path), do: from_bytes(bytes, selected)
  end

  def from_bytes(bytes, selected) when is_binary(bytes) and byte_size(bytes) <= @max_bytes do
    with {:ok, doc} <- decode(bytes),
         {:ok, experiment} <-
           Config.parse(doc, selected.checkpoint.world, selected.settings.channel_model) do
      {:ok, Map.put(experiment, :sha256, Config.digest(bytes))}
    end
  end

  defp read(path) do
    with {:ok, %File.Stat{type: :regular}} <- File.stat(path),
         {:ok, data} when is_binary(data) <-
           File.open(path, [:read, :binary], &IO.binread(&1, @max_bytes + 1)) do
      if byte_size(data) <= @max_bytes,
        do: {:ok, data},
        else: CLI.error(:invalid_input, "experiment", "Experiment exceeds the 64 KiB limit.")
    else
      {:ok, %File.Stat{}} ->
        CLI.error(:invalid_input, "experiment", "Expected a regular experiment file.")

      {:ok, :eof} ->
        CLI.error(:invalid_input, "experiment", "Experiment file is empty.")

      {:error, reason} when is_atom(reason) ->
        CLI.error(
          :read_failed,
          "experiment",
          "Could not open experiment: #{:file.format_error(reason)}."
        )

      _ ->
        CLI.error(:read_failed, "experiment", "Could not read experiment.")
    end
  end

  defp decode(bytes) do
    with {:ok, ordered} <- Jason.decode(bytes, objects: :ordered_objects) do
      {:ok, plain(ordered, 0)}
    else
      {:error, _} -> CLI.error(:invalid_input, "experiment", "Expected valid JSON.")
    end
  catch
    :invalid_experiment ->
      CLI.error(:invalid_input, "experiment", "Duplicate fields or excessive JSON nesting.")
  end

  defp plain(_value, depth) when depth > 10, do: throw(:invalid_experiment)

  defp plain(%Jason.OrderedObject{values: pairs}, depth) do
    doc = Map.new(pairs, fn {key, value} -> {key, plain(value, depth + 1)} end)
    if map_size(doc) != length(pairs), do: throw(:invalid_experiment)
    doc
  end

  defp plain(values, depth) when is_list(values), do: Enum.map(values, &plain(&1, depth + 1))
  defp plain(value, _depth), do: value

  def validate_export(%{kind: :sources} = experiment, :samples_csv, ticks) do
    count =
      if experiment.mode == :timing_aligned,
        do: Chronos.Receiver.Packet.capture_length(128),
        else: 128

    # Every CSV row is self-describing. Limit the estimated output before
    # rendering rather than allocating a wide policy × a long sample range.
    policy_width = byte_size(Jason.encode!(experiment.canonical))
    estimated = Range.size(ticks) * count * (2 * policy_width + 1_024)

    if estimated <= 32 * 1024 * 1024,
      do: :ok,
      else:
        CLI.error(
          :invalid_input,
          "range",
          "Source sample CSV could exceed 32 MiB. Use a shorter range or JSON."
        )
  end

  def validate_export(_experiment, _format, _ticks), do: :ok

  def world(pid, tick, receiver) do
    case SimServer.observe_world_project(pid, tick, receiver) do
      {:ok, selected} ->
        {:ok, selected}

      {:error, :unknown_receiver} ->
        CLI.error(:invalid_input, "receiver", "Select a receiver present in the case.")

      {:error, :invalid_tick} ->
        CLI.error(:invalid_input, "tick", "Select a tick at or after the checkpoint.")
    end
  end

  def observe(pid, tick, receiver, experiment) do
    with {:ok, {world, selected, opts}} <- world(pid, tick, receiver) do
      Config.render(experiment, world, selected, opts)
    end
  rescue
    error in [ArgumentError, RuntimeError] ->
      CLI.error(:run_failed, "engine", Exception.message(error))
  end

  def encode(project, digest, selected, frames, format, %{kind: :sources} = experiment) do
    project
    |> SourceResult.new(digest, selected, frames, experiment)
    |> SourceResult.encode(format)
  end

  def encode(project, digest, selected, frames, format, experiment) do
    project
    |> Result.new(digest, selected, frames)
    |> Map.put(:experiment, result_identity(experiment))
    |> Result.encode(format)
  end

  defp result_identity(experiment) do
    identity = %{sha256: experiment.sha256, receiver_policy: experiment.canonical}

    if experiment[:embedded],
      do: Map.put(identity, :digest_basis, "canonical_embedded_experiment_json"),
      else: identity
  end
end
