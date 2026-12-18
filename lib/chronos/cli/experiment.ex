defmodule Chronos.CLI.Experiment do
  @moduledoc false

  alias Chronos.{CLI, SimFrame, SimServer, SourceExperiment, SourcePolicy}
  alias Chronos.CLI.{Result, SourceResult}
  alias Chronos.Receiver.Policy, as: ReceiverPolicy

  @format "chronos-experiment"
  @version 1
  @max_bytes 65_536

  def open(nil, _selected), do: {:ok, nil}

  def open(path, selected) do
    with {:ok, bytes} <- read(path),
         {:ok, doc} <- decode(bytes),
         :ok <- validate_header(doc),
         {:ok, experiment} <- policy(doc, selected) do
      digest = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
      {:ok, Map.put(experiment, :sha256, digest)}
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

  defp validate_header(
         %{
           "format" => @format,
           "version" => version,
           "source_policy" => _,
           "receiver_policy" => _
         } = doc
       )
       when map_size(doc) == 4 do
    if version === @version,
      do: :ok,
      else: CLI.error(:incompatible_version, "experiment.version", "Use experiment version 1.")
  end

  defp validate_header(_),
    do:
      CLI.error(
        :invalid_input,
        "experiment",
        "Expected format, version, source_policy and receiver_policy."
      )

  defp policy(%{"source_policy" => nil, "receiver_policy" => nil}, _selected),
    do: CLI.error(:invalid_input, "experiment", "Enable exactly one policy.")

  defp policy(%{"source_policy" => source, "receiver_policy" => receiver}, _selected)
       when not is_nil(source) and not is_nil(receiver),
       do:
         CLI.error(
           :invalid_input,
           "experiment.receiver_policy",
           "Timing alignment with explicit source policies is not supported by this revision."
         )

  defp policy(%{"source_policy" => source, "receiver_policy" => nil}, selected) do
    if selected.settings.channel_model == :geometric do
      with {:ok, parsed} <- SourcePolicy.parse(source, selected.checkpoint.world) do
        {:ok, %{kind: :sources, canonical: SourcePolicy.encode(parsed)}}
      else
        {:error, %SourcePolicy.Error{field: field, message: message}} ->
          CLI.error(:invalid_input, source_field(field), message)
      end
    else
      CLI.error(
        :invalid_input,
        "case.settings.channel_model",
        "Source policy v1 supports only the geometric channel."
      )
    end
  end

  defp policy(%{"source_policy" => nil, "receiver_policy" => receiver}, _selected) do
    case ReceiverPolicy.parse(receiver) do
      {:ok, mode} -> {:ok, %{kind: :receiver, mode: mode, canonical: receiver}}
      {:error, message} -> CLI.error(:invalid_input, "experiment.receiver_policy", message)
    end
  end

  defp source_field("source_policy"), do: "experiment.source_policy"
  defp source_field(field), do: "experiment.source_policy." <> field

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
      render(experiment, world, selected, opts)
    end
  rescue
    error in [ArgumentError, RuntimeError] ->
      CLI.error(:run_failed, "engine", Exception.message(error))
  end

  defp render(%{kind: :sources, canonical: canonical}, world, receiver, opts) do
    case SourceExperiment.render(world, receiver, canonical, opts) do
      {:ok, observation} ->
        {:ok, Map.put(observation, :time_s, world.time_s)}

      {:error, %SourcePolicy.Error{field: field, message: message}} ->
        CLI.error(:invalid_input, source_field(field), message)
    end
  end

  defp render(%{kind: :receiver, mode: mode}, world, _receiver, opts) do
    {frame, samples} = SimFrame.frame_and_samples(world, Keyword.put(opts, :receiver_mode, mode))

    frame =
      frame
      |> Map.put(:sample_rate, Keyword.fetch!(opts, :sample_rate))
      |> Map.put(
        :effective_seed,
        SimFrame.effective_seed(Keyword.fetch!(opts, :seed), Keyword.fetch!(opts, :tick))
      )

    {:ok, %{frame: frame, samples: samples}}
  end

  def encode(project, digest, selected, frames, format, %{kind: :sources} = experiment) do
    project
    |> SourceResult.new(digest, selected, frames, experiment)
    |> SourceResult.encode(format)
  end

  def encode(project, digest, selected, frames, format, experiment) do
    project
    |> Result.new(digest, selected, frames)
    |> Map.put(:experiment, %{sha256: experiment.sha256, receiver_policy: experiment.canonical})
    |> Result.encode(format)
  end
end
