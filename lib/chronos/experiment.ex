defmodule Chronos.Experiment do
  @moduledoc "Validates an explicit RF experiment for both portable projects and sidecars."

  alias Chronos.{DSP, SimFrame, SourceExperiment, SourcePolicy}
  alias Chronos.Project.Error
  alias Chronos.Receiver.Policy, as: ReceiverPolicy

  @format "chronos-experiment"
  @version 1

  def document(source_policy, receiver_policy) do
    %{
      "format" => @format,
      "version" => @version,
      "source_policy" => source_policy,
      "receiver_policy" => receiver_policy
    }
  end

  def parse(doc, world, channel_model) do
    with :ok <- validate_header(doc),
         {:ok, experiment} <- policy(doc, world, channel_model) do
      canonical_doc =
        case experiment.kind do
          :sources -> document(experiment.canonical, experiment.receiver_policy)
          :receiver -> document(nil, experiment.canonical)
        end

      fulfilled =
        experiment
        |> Map.put(:document, canonical_doc)
        |> Map.put(:sha256, digest(Jason.encode!(canonical_doc)))

      {:ok, fulfilled}
    end
  end

  def digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp error(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}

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
      else: error(:incompatible_version, "experiment.version", "Use experiment version 1.")
  end

  defp validate_header(_),
    do:
      error(
        :invalid_input,
        "experiment",
        "Expected format, version, source_policy and receiver_policy."
      )

  defp policy(%{"source_policy" => nil, "receiver_policy" => nil}, _world, _channel_model),
    do: error(:invalid_input, "experiment", "Enable at least one policy.")

  defp policy(%{"source_policy" => nil, "receiver_policy" => receiver}, _world, _channel_model) do
    with {:ok, mode} <- receiver_mode(receiver) do
      {:ok, %{kind: :receiver, mode: mode, canonical: receiver}}
    end
  end

  defp policy(%{"source_policy" => source, "receiver_policy" => receiver}, world, channel_model) do
    if channel_model == :geometric do
      with {:ok, parsed} <- SourcePolicy.parse(source, world),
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
          error(:invalid_input, source_field(field), message)

        error ->
          error
      end
    else
      error(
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
      {:error, message} -> error(:invalid_input, "experiment.receiver_policy", message)
    end
  end

  defp validate_combination(:synchronized_shared, :timing_aligned),
    do:
      error(
        :invalid_input,
        "experiment.receiver_policy",
        "Timing alignment with source policy v1 requires independent sources."
      )

  defp validate_combination(_source_mode, _receiver_mode), do: :ok

  defp source_field("source_policy"), do: "experiment.source_policy"
  defp source_field(field), do: "experiment.source_policy." <> field

  @doc "Portable checkpoint evidence, separate from the legacy geometry preview."
  def evidence(%{kind: :sources} = experiment, observation) do
    engine =
      case observation.engine do
        "mixed" -> %{"engine" => "mixed"}
        name -> DSP.provenance(name)
      end

    %{
      "sha256" => experiment.sha256,
      "tick" => observation.tick,
      "time_s" => observation.time_s,
      "receiver_id" => observation.receiver_id,
      "receiver_key" => observation.receiver_key,
      "serving_transmitter_id" => observation.serving_transmitter_id,
      "run_seed" => observation.run_seed,
      "noise_seed" => observation.noise_seed,
      "sample_rate_hz" => observation.sample_rate_hz,
      "sample_count" => observation.sample_count,
      "raw_samples" => Enum.map(observation.samples, &Tuple.to_list/1),
      "aligned_samples" => Enum.map(observation.aligned_samples, &Tuple.to_list/1),
      "engine" => engine,
      "metrics" => observation.metrics,
      "receiver_report" => observation.receiver_report,
      "dsp_paths" =>
        Map.take(observation.dsp_path_set, [:count, :cap, :truncation, :omitted_count]),
      "display_paths" =>
        Map.take(observation.display.path_set, [:count, :cap, :truncation, :omitted_count])
    }
    |> Jason.encode!()
    |> Jason.decode!()
  end

  def evidence(%{kind: :receiver}, _observation), do: nil

  def render(
        %{kind: :sources, canonical: canonical, mode: mode} = experiment,
        world,
        receiver,
        opts
      ) do
    opts =
      if experiment[:embedded],
        do: Keyword.put(opts, :include_aligned_symbols, true),
        else: opts

    case SourceExperiment.render(
           world,
           receiver,
           canonical,
           Keyword.put(opts, :receiver_mode, mode)
         ) do
      {:ok, observation} ->
        {:ok, Map.put(observation, :time_s, world.time_s)}

      {:error, %SourcePolicy.Error{field: field, message: message}} ->
        error(:invalid_input, source_field(field), message)
    end
  end

  def render(%{kind: :receiver, mode: mode}, world, _receiver, opts) do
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
end
