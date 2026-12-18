defmodule Chronos.Sweep.Plan do
  @moduledoc """
  Validates a sweep against one frozen portable checkpoint before rendering.
  Axes run in material, carrier, power (if supplied), receiver, tick and base-seed order.
  """

  alias Chronos.{Experiment, Material, Project, RunState, SimFrame}
  alias Chronos.Receiver.Packet
  alias Chronos.RunState.Options

  @spec_version 1
  @configured_schema_version 2
  @max_dsp_render_samples 262_144
  @max_spec_bytes 16_384
  @max_axis_size 32
  @max_cases 256
  @max_world_ticks 10_000
  @max_geometry_work 1_000_000
  @fields ~w(version case_id wall_id materials carrier_hz tx_power_dbm tx_source_key receiver_ids ticks seeds)
  @seed_policy "Explicit base seeds reused across every combination; the renderer adds the selected tick for noise. Compare like ticks and seeds. No independence is assumed across ticks or receivers."

  @enforce_keys [
    :id,
    :project_sha256,
    :project_schema_version,
    :source,
    :wall,
    :axes,
    :estimate,
    :runs
  ]
  defstruct @enforce_keys ++ [:experiment, :power_target]

  @doc "Maximum size of an encoded sweep specification."
  def max_spec_bytes, do: @max_spec_bytes

  @doc "Decodes one bounded sweep specification, rejecting repeated object keys."
  def decode_spec(bytes) when is_binary(bytes) and byte_size(bytes) <= @max_spec_bytes do
    with {:ok, %Jason.OrderedObject{values: entries}} <-
           Jason.decode(bytes, objects: :ordered_objects),
         map = Map.new(entries),
         true <- length(entries) == map_size(map) do
      {:ok, map}
    else
      _ -> invalid("sweep", "Expected a JSON object with no repeated fields.")
    end
  end

  def decode_spec(_),
    do: invalid("sweep", "Use a JSON sweep specification of at most #{@max_spec_bytes} bytes.")

  @doc "Creates a deterministic plan. Omitted axes keep their saved values."
  def new(%Project{} = project, spec) when is_map(spec) do
    with :ok <- validate_fields(spec),
         {:ok, source} <- Project.case_for(project, spec["case_id"]),
         {:ok, experiment} <- parse_experiment(source),
         {:ok, project_bytes} <- Project.encode(project),
         {:ok, wall} <- selected_wall(source, spec),
         {:ok, {power_target, power_axis}} <- power_axis(source, spec),
         {:ok, axes} <- axes(source, wall, spec),
         axes = if(power_target, do: Map.put(axes, :tx_power_dbm, power_axis), else: axes),
         {:ok, estimate} <- estimate(source, axes, experiment) do
      project_sha256 =
        project_bytes
        |> Jason.decode!(objects: :ordered_objects)
        |> sorted_json()
        |> Jason.encode!()
        |> sha256()

      id =
        sha256(
          Jason.encode!(
            [
              schema_version(experiment),
              project_sha256,
              source.id,
              wall && to_string(wall.id),
              axes.materials,
              axes.carrier_hz,
              axes.receiver_ids,
              axes.ticks,
              axes.seeds
            ] ++ power_plan_identity(power_target, power_axis)
          )
        )

      power_digests =
        for power <- power_axis, power_target && power_target.source_key, into: %{} do
          document = source_power_document(experiment.document, power_target.source_key, power)
          {power, Experiment.digest(Jason.encode!(document))}
        end

      runs =
        for material <- axes.materials,
            carrier_hz <- axes.carrier_hz,
            power <- power_axis,
            receiver_id <- axes.receiver_ids,
            tick <- axes.ticks,
            seed <- axes.seeds do
          %{
            material: material,
            carrier_hz: carrier_hz,
            receiver_id: receiver_id,
            tick: tick,
            seed: seed
          }
          |> Map.merge(run_identity(experiment, receiver_id))
          |> put_power_identity(power_target, power, power_digests[power])
        end

      runs =
        Enum.with_index(runs, 1)
        |> Enum.map(fn {run, index} -> Map.merge(run, %{index: index, id: "#{id}:#{index}"}) end)

      {:ok,
       %__MODULE__{
         id: id,
         project_sha256: project_sha256,
         project_schema_version: Project.schema_version(project),
         source: source,
         experiment: experiment,
         power_target: power_target,
         wall: wall,
         axes: axes,
         estimate: estimate,
         runs: runs
       }}
    end
  end

  def new(_, _), do: invalid("sweep", "Choose a valid project and sweep specification.")

  defp parse_experiment(%{experiment: nil}), do: {:ok, nil}

  defp parse_experiment(source),
    do:
      Experiment.parse(source.experiment, source.checkpoint.world, source.settings.channel_model)

  @doc false
  def schema_version(%__MODULE__{experiment: experiment}), do: schema_version(experiment)
  def schema_version(nil), do: 1
  def schema_version(%{}), do: @configured_schema_version

  @doc "Receiver node IDs eligible for the case, preserving source-policy bindings."
  def receiver_ids(%{experiment: %{"source_policy" => %{"receivers" => bound}}}) do
    Enum.map(bound, &Map.fetch!(&1, "node_id"))
  end

  def receiver_ids(source) do
    for {id, %{type: :rx}} <- source.checkpoint.world.nodes, do: to_string(id)
  end

  @doc "Transmitter choices for a per-source policy; the ordinary case uses shared power."
  def power_sources(%{experiment: %{"source_policy" => %{"sources" => sources}}}) do
    Enum.map(
      sources,
      &%{source_key: &1["key"], transmitter_id: &1["node_id"], saved_dbm: &1["tx_power_dbm"]}
    )
  end

  def power_sources(_), do: []

  defp power_axis(source, spec) do
    case Map.fetch(spec, "tx_power_dbm") do
      :error ->
        if Map.has_key?(spec, "tx_source_key"),
          do: invalid("tx_source_key", "Choose power values when selecting a transmitter."),
          else: {:ok, {nil, [nil]}}

      {:ok, _} ->
        {minimum, maximum} = Options.tx_power_range()
        message = "Use whole dBm values from #{minimum} to #{maximum}."

        with {:ok, target} <- power_target(source, spec, power_sources(source)),
             {:ok, values} <-
               axis(
                 spec,
                 "tx_power_dbm",
                 nil,
                 &match?({:ok, _}, Options.validate_tx_power(&1)),
                 message
               ) do
          {:ok, {target, values}}
        end
    end
  end

  defp power_target(source, spec, []) do
    cond do
      Map.has_key?(spec, "tx_source_key") ->
        invalid("tx_source_key", "This case uses one power setting for all transmitters.")

      Enum.any?(source.checkpoint.world.nodes, fn {_id, node} -> node.type == :tx end) ->
        {:ok, %{source_key: nil, transmitter_id: nil, saved_dbm: source.settings.tx_power}}

      true ->
        invalid("tx_power_dbm", "This case has no transmitter to vary.")
    end
  end

  defp power_target(_source, spec, targets) do
    case Enum.find(targets, &(&1.source_key == spec["tx_source_key"])) do
      nil -> invalid("tx_source_key", "Choose one stable source key from this saved RF policy.")
      target -> {:ok, target}
    end
  end

  defp power_plan_identity(nil, _powers), do: []
  defp power_plan_identity(target, powers), do: [["tx_power_dbm", target.source_key, powers]]

  defp put_power_identity(run, nil, _power, _digest), do: run

  defp put_power_identity(run, target, power, digest) do
    run = Map.merge(run, %{tx_power_dbm: power, tx_source_key: target.source_key})
    if digest, do: Map.put(run, :experiment_sha256, digest), else: run
  end

  @doc false
  def source_power_document(document, source_key, power) do
    update_in(document, ["source_policy", "sources"], fn sources ->
      Enum.map(sources, fn
        %{"key" => ^source_key} = source -> Map.put(source, "tx_power_dbm", power)
        other -> other
      end)
    end)
  end

  defp run_identity(nil, _receiver), do: %{}

  defp run_identity(experiment, receiver) do
    source = experiment.document["source_policy"]
    receiver_binding = source && Enum.find(source["receivers"], &(&1["node_id"] == receiver))
    serving = source && Enum.find(source["sources"], &(&1["key"] == source["serving_source_key"]))

    %{
      experiment_sha256: experiment.sha256,
      receiver_key: receiver_binding && receiver_binding["key"],
      serving_source_key: serving && serving["key"],
      serving_transmitter_id: serving && serving["node_id"],
      capture_sample_bound: capture_samples(experiment)
    }
  end

  @doc "Reports explicit dimensions, estimated work and the seed policy without simulation."
  def preview(%__MODULE__{} = plan) do
    %{
      schema_version: schema_version(plan),
      plan_id: plan.id,
      project_sha256: plan.project_sha256,
      source_case_id: plan.source.id,
      source_checkpoint_tick: plan.source.settings.tick,
      source_receiver_id: plan.source.receiver_id,
      source_seed: plan.source.settings.seed,
      source_carrier_hz: plan.source.settings.carrier_freq_hz,
      wall_id: plan.wall && to_string(plan.wall.id),
      source_material: plan.wall && to_string(plan.wall.material),
      wall_reflection_override_db: plan.wall && plan.wall.attenuation_db,
      model_version: plan.source.settings.model_version,
      effective_settings: RunState.effective_settings(plan.source.settings),
      case_count: length(plan.runs),
      estimate: plan.estimate,
      axes: plan.axes,
      units: %{carrier_hz: "Hz", ticks: "0.1 s steps", seeds: "integer"},
      seed_policy: seed_policy(plan.experiment)
    }
    |> add_experiment(plan)
    |> add_power_target(plan.power_target)
  end

  defp add_power_target(preview, nil), do: preview

  defp add_power_target(preview, target),
    do:
      preview
      |> Map.put(:power_target, target)
      |> put_in([:units, :tx_power_dbm], Options.units().tx_power)

  defp add_experiment(preview, %{experiment: nil}), do: preview

  defp add_experiment(preview, plan) do
    experiment = plan.experiment

    Map.merge(preview, %{
      project_schema_version: plan.project_schema_version,
      experiment: %{
        sha256: experiment.sha256,
        digest_basis: "canonical_embedded_experiment_json",
        document: experiment.document
      },
      sample_amplitude_unit: "renderer_amplitude",
      studio_setting_overrides:
        if(experiment.kind == :sources, do: ~w(tx_power tx_gain_dbi modulation), else: [])
    })
  end

  defp seed_policy(%{
         kind: :sources,
         document: %{"source_policy" => %{"mode" => "synchronized_shared"}}
       }),
       do:
         "Base seed and tick select receiver-keyed noise. The shared waveform combines them with the saved common seed and fixed shared stream identity. Compare like ticks and seeds."

  defp seed_policy(%{kind: :sources}),
    do:
      "Base seed and tick are combined with stable source and receiver keys. Saved per-source waveform seeds are not replaced. Compare like ticks and seeds; do not pool across receivers."

  defp seed_policy(_), do: @seed_policy

  @doc false
  def invalid(field, message),
    do: {:error, %{code: :invalid_input, field: field, message: message}}

  defp validate_fields(spec) do
    cond do
      Enum.any?(Map.keys(spec), &(&1 not in @fields)) ->
        invalid("sweep", "Unknown sweep fields. Use only #{Enum.join(@fields, ", ")}.")

      spec["version"] !== @spec_version ->
        {:error,
         %{
           code: :incompatible_version,
           field: "version",
           message: "Expected sweep specification version #{@spec_version}."
         }}

      Map.has_key?(spec, "case_id") and not valid_id?(spec["case_id"]) ->
        invalid("case_id", "Expected a nonempty project case ID of at most 256 bytes.")

      true ->
        :ok
    end
  end

  defp selected_wall(source, spec) do
    case Map.fetch(spec, "wall_id") do
      :error ->
        if Map.has_key?(spec, "materials"),
          do: invalid("wall_id", "Choose which checkpoint wall the material axis changes."),
          else: {:ok, nil}

      {:ok, id} ->
        world = source.checkpoint.world

        with true <- source.settings.channel_model == :geometric,
             true <- valid_id?(id),
             wall when not is_nil(wall) <-
               Enum.find(Map.values(world.walls), &(to_string(&1.id) == id)) do
          {:ok, wall}
        else
          _ -> invalid("wall_id", "Choose an existing wall in a geometric channel case.")
        end
    end
  end

  defp axes(source, wall, spec) do
    settings = source.settings
    saved_material = wall && to_string(wall.material)

    receiver_ids = receiver_ids(source)

    with {:ok, materials} <-
           axis(
             spec,
             "materials",
             saved_material,
             &(valid_id?(&1) and Material.fetch(&1) != nil),
             "Use catalogue material IDs."
           ),
         {:ok, carriers} <-
           axis(
             spec,
             "carrier_hz",
             settings.carrier_freq_hz,
             &valid_carrier?/1,
             "Use a supported carrier in integer Hz."
           ),
         {:ok, receivers} <-
           axis(
             spec,
             "receiver_ids",
             source.receiver_id,
             &(&1 in receiver_ids),
             "Use exact receiver node IDs bound to this case, not physical keys."
           ),
         {:ok, ticks} <-
           axis(
             spec,
             "ticks",
             settings.tick,
             &(is_integer(&1) and &1 in settings.tick..RunState.max_tick()),
             "Use integer ticks from the saved tick #{settings.tick} through #{RunState.max_tick()}."
           ),
         {:ok, seeds} <-
           axis(
             spec,
             "seeds",
             settings.seed,
             &match?({:ok, _}, Options.validate_seed_value(&1)),
             "Use integer base seeds from 0 through 4294967295."
           ),
         :ok <- check_selected_receivers(source, receivers, receiver_ids) do
      {:ok,
       %{
         materials: materials,
         carrier_hz: carriers,
         receiver_ids: receivers,
         ticks: ticks,
         seeds: seeds
       }}
    end
  end

  defp check_selected_receivers(%{experiment: nil}, _selected, _available), do: :ok

  defp check_selected_receivers(_source, selected, available) do
    if Enum.all?(selected, &(&1 in available)),
      do: :ok,
      else: invalid("receiver_ids", "Select a receiver explicitly bound to this RF experiment.")
  end

  defp axis(spec, key, default, validate, message) do
    case Map.fetch(spec, key) do
      :error ->
        {:ok, [default]}

      {:ok, values} ->
        if is_list(values) and length(values) in 1..@max_axis_size and
             length(Enum.uniq(values)) == length(values) and Enum.all?(values, validate) do
          {:ok, values}
        else
          invalid(key, "Enter 1 to #{@max_axis_size} distinct values. " <> message)
        end
    end
  end

  defp valid_carrier?(hz), do: match?({:ok, _}, Options.validate_carrier_freq(hz))

  defp valid_id?(id), do: is_binary(id) and byte_size(id) in 1..256 and String.valid?(id)

  defp estimate(source, axes, experiment) do
    world = source.checkpoint.world
    settings = source.settings
    case_count = axes |> Map.values() |> Enum.map(&length/1) |> Enum.product()
    cases_per_tick = div(case_count, length(axes.ticks))
    tick_steps = Enum.sum(Enum.map(axes.ticks, &(&1 - settings.tick))) * cases_per_tick
    walls = map_size(world.walls)
    nodes = map_size(world.nodes)
    vertices = Enum.sum(Enum.map(Map.values(world.walls), &length(&1.vertices)))
    transmitters = Enum.count(world.nodes, fn {_, node} -> node.type == :tx end)

    # A relative screening estimate, not a runtime measurement. Candidate reflection
    # orders multiply, and each candidate may inspect the scene's wall polygons.
    source_mode? = match?(%{kind: :sources}, experiment)
    geometry_passes = if source_mode?, do: 2, else: 1
    capture = capture_samples(experiment)
    dsp_render_sample_bound = case_count * capture * render_calls(experiment)

    geometry_work =
      case_count * max(1, transmitters) * geometry_passes * (1 + vertices) *
        (1 + reflection_sequences(walls, settings.max_bounces))

    cond do
      case_count > @max_cases ->
        invalid("axes", "This plan has #{case_count} cases. Reduce it to at most #{@max_cases}.")

      tick_steps > @max_world_ticks ->
        invalid(
          "ticks",
          "This plan advances #{tick_steps} world steps. The limit is #{@max_world_ticks}."
        )

      nodes > 16 or walls > 12 or vertices > 96 ->
        invalid(
          "scene",
          "Sweeps currently allow at most 16 nodes, 12 walls and 96 wall vertices."
        )

      geometry_work > @max_geometry_work ->
        invalid(
          "scene",
          "Estimated geometry work exceeds the sweep budget. Reduce the case count or reflection depth."
        )

      experiment && dsp_render_sample_bound > @max_dsp_render_samples ->
        invalid(
          "axes",
          "Configured DSP render sample bound exceeds #{@max_dsp_render_samples}. Reduce cases or source count."
        )

      true ->
        {:ok,
         %{
           receiver_blocks: case_count,
           complex_samples: case_count * capture,
           world_tick_steps: tick_steps,
           relative_geometry_work: geometry_work,
           limits: %{
             cases: @max_cases,
             world_tick_steps: @max_world_ticks,
             relative_geometry_work: @max_geometry_work
           }
         }
         |> add_render_cost(experiment, capture, dsp_render_sample_bound)}
    end
  end

  defp capture_samples(%{mode: :timing_aligned}),
    do: Packet.capture_length(SimFrame.sample_count())

  defp capture_samples(_), do: SimFrame.sample_count()

  # One clean DSP call per independent waveform (or one shared wave), plus a
  # separately generated noise block. Empty paths or zero noise can skip calls.
  defp render_calls(%{
         kind: :sources,
         document: %{"source_policy" => %{"mode" => "independent", "sources" => sources}}
       }),
       do: length(sources) + 1

  defp render_calls(%{kind: :sources}), do: 2
  defp render_calls(_), do: 1

  defp add_render_cost(cost, nil, _capture, _bound), do: cost

  defp add_render_cost(cost, experiment, capture, bound) do
    cost
    |> Map.merge(%{
      capture_samples_per_case: capture,
      dsp_calls_per_case_bound: render_calls(experiment),
      dsp_render_sample_bound: bound
    })
    |> put_in([:limits, :dsp_render_samples], @max_dsp_render_samples)
  end

  defp reflection_sequences(walls, bounces) when walls > 0 and bounces > 0 do
    {sum, _} =
      Enum.reduce(1..min(walls, bounces), {0, 1}, fn order, {sum, previous} ->
        next = previous * (walls - order + 1)
        {sum + next, next}
      end)

    sum
  end

  defp reflection_sequences(_, _), do: 0

  defp sorted_json(%Jason.OrderedObject{values: entries}) do
    %Jason.OrderedObject{
      values:
        entries |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(fn {k, v} -> {k, sorted_json(v)} end)
    }
  end

  defp sorted_json(values) when is_list(values), do: Enum.map(values, &sorted_json/1)
  defp sorted_json(value), do: value

  defp sha256(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
end
