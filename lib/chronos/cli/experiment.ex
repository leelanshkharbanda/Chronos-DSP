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
    with {:ok, bytes} <- read(path), do: from_bytes(bytes, selected)
  end

  def from_bytes(bytes, selected) when is_binary(bytes) and byte_size(bytes) <= @max_bytes do
    with {:ok, doc} <- decode(bytes),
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
    do: CLI.error(:invalid_input, "experiment", "Enable at least one policy.")

  defp policy(%{"source_policy" => nil, "receiver_policy" => receiver}, _selected) do
    with {:ok, mode} <- receiver_mode(receiver) do
      {:ok, %{kind: :receiver, mode: mode, canonical: receiver}}
    end
  end

  defp policy(%{"source_policy" => source, "receiver_policy" => receiver}, selected) do
    if selected.settings.channel_model == :geometric do
      with {:ok, parsed} <- SourcePolicy.parse(source, selected.checkpoint.world),
           {:ok, mode} <- receiver_mode(receiver),
           :ok <- validate_combination(parsed.mode, mode) do
        {:ok,
         %{
           kind: :sources,
           canonical: SourcePolicy.encode(parsed),
           receiver_policy: receiver,
           mode: mode
         }}
      else
        {:error, %SourcePolicy.Error{field: field, message: message}} ->
          CLI.error(:invalid_input, source_field(field), message)

        error ->
          error
      end
    else
      CLI.error(
        :invalid_input,
        "case.settings.channel_model",
        "Source policy v1 supports only the geometric channel."
      )
    end
  end

  defp receiver_mode(nil), do: {:ok, :block}

  defp receiver_mode(receiver) do
    case ReceiverPolicy.parse(receiver) do
      {:ok, mode} -> {:ok, mode}
      {:error, message} -> CLI.error(:invalid_input, "experiment.receiver_policy", message)
    end
  end

  defp validate_combination(:synchronized_shared, :timing_aligned),
    do:
      CLI.error(
        :invalid_input,
        "experiment.receiver_policy",
        "Timing alignment with source policy v1 requires independent sources."
      )

  defp validate_combination(_source_mode, _receiver_mode), do: :ok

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

  defp render(%{kind: :sources, canonical: canonical, mode: mode}, world, receiver, opts) do
    case SourceExperiment.render(
           world,
           receiver,
           canonical,
           Keyword.put(opts, :receiver_mode, mode)
         ) do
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
