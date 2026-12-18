defmodule Chronos.Project.Codec do
  @moduledoc false

  alias Chronos.{
    Experiment,
    FloorReference,
    Geometry,
    Material,
    Project,
    RunState,
    SimFrame,
    Timestep,
    World
  }

  alias Chronos.Channel.Version
  alias Chronos.Project.{Case, Error}
  alias Chronos.WaypointMotion
  alias Chronos.World.{Node, Wall}

  @format "chronos-project"
  @legacy_version 1
  @version 2
  @max_bytes 8 * 1024 * 1024
  @max_cases 32
  @max_nodes 64
  @max_walls 64
  @coordinate_limit 1.0e9

  # Only the simulator's known internal IDs can be decoded as atoms. External
  # IDs are always strings, even if their spelling matches a built-in ID.
  @internal_ids Map.new(
                  ~w(tx1 rx1 wall_x wall_y corridor_divider corridor_north corridor_east glass_wall concrete_pillar urban_canyon_north urban_canyon_south urban_canyon_corner warehouse_aisle_west warehouse_aisle_east warehouse_partition)a,
                  &{Atom.to_string(&1), &1}
                )

  @geometry_units %{
    "position" => "m",
    "velocity" => "m/s",
    "bounds" => "m",
    "normal" => "direction vector",
    "time" => "s",
    "attenuation" => "dB"
  }

  @result_units %{
    "samples" => "linear complex amplitude",
    "sample_power_linear" => "linear sample power",
    "path_sum_dbm" => "dBm",
    "noise_power_dbm" => "dBm",
    "path_gain" => "linear amplitude",
    "path_delay" => "s",
    "path_doppler" => "Hz",
    "ber" => "ratio",
    "path_count" => "count"
  }

  def schema_version, do: @legacy_version

  def schema_version(%Project{} = project) do
    if Enum.any?([project.baseline | project.variants], &(not is_nil(&1.experiment))),
      do: @version,
      else: @legacy_version
  end

  def max_bytes, do: @max_bytes

  def encode(%Project{} = project) do
    model_version = Project.model_version(project)
    compatible!(Version.supported?(model_version), "model_version")

    require!(
      Enum.all?(project.variants, &(&1.settings.model_version == model_version)),
      "variants",
      "Every case must use the same propagation model as the baseline."
    )

    doc = %{
      "format" => @format,
      "version" => schema_version(project),
      "model_version" => model_version,
      "step_s" => Timestep.dt_seconds(),
      "geometry_units" => @geometry_units,
      "result_units" => @result_units,
      "precision" => Project.precision(),
      "active_variant" => project.active_variant,
      "baseline" => encode_case(project.baseline),
      "variants" => Enum.map(project.variants, &encode_case/1)
    }

    text = Jason.encode!(doc, pretty: true) <> "\n"
    with {:ok, _decoded} <- decode(text), do: {:ok, text}
  rescue
    error in Error ->
      {:error, error}

    _error in [ArgumentError, FunctionClauseError, Jason.EncodeError] ->
      fail_reply(
        :invalid_input,
        "project",
        "Cannot encode the project. Capture valid cases first."
      )
  end

  def validate_case(%Case{} = item) do
    model_version = item.settings.model_version
    compatible!(Version.supported?(model_version), "model_version")

    item
    |> encode_case()
    |> Jason.encode!()
    |> parse_json!()
    |> parse_case!(
      "case",
      model_version,
      if(is_nil(item.experiment), do: @legacy_version, else: @version)
    )

    {:ok, item}
  rescue
    error in Error ->
      {:error, error}

    _error in Jason.EncodeError ->
      fail_reply(:invalid_input, "case", "Case contains a value that cannot be saved as JSON.")
  end

  def decode(binary) when is_binary(binary) and byte_size(binary) <= @max_bytes do
    doc = parse_json!(binary)
    version = version!(doc)

    object!(
      doc,
      ~w(format version model_version step_s geometry_units result_units precision active_variant baseline variants),
      "project"
    )

    model_version = doc["model_version"]
    compatible!(Version.supported?(model_version), "model_version")
    compatible!(doc["step_s"] == Timestep.dt_seconds(), "step_s")

    require!(
      doc["geometry_units"] == @geometry_units,
      "geometry_units",
      "Invalid geometry units."
    )

    require!(doc["result_units"] == @result_units, "result_units", "Invalid result units.")

    require!(
      doc["precision"] == Project.precision(),
      "precision",
      "Invalid precision declaration."
    )

    baseline = parse_case!(doc["baseline"], "baseline", model_version, version)

    variants =
      collect!(
        doc["variants"],
        1,
        @max_cases - 1,
        "variants",
        &parse_case!(&1, &2, model_version, version)
      )

    ids = Enum.map([baseline | variants], & &1.id)
    unique!(ids, "variants")
    active_variant = id!(doc["active_variant"], "active_variant")
    require!(active_variant in ids, "active_variant", "Select a case present in this project.")
    project = %Project{baseline: baseline, variants: variants, active_variant: active_variant}

    require!(
      schema_version(project) === version,
      "version",
      "Version 2 requires at least one case with an RF experiment."
    )

    {:ok, project}
  rescue
    error in Error -> {:error, error}
  end

  def decode(binary) when is_binary(binary),
    do: fail_reply(:invalid_input, "project", "Project exceeds the 8 MiB file limit.")

  def decode(_other), do: fail_reply(:invalid_input, "project", "Expected a JSON document.")

  def read(path) do
    with {:ok, bytes} <- read_bytes(path), do: decode(bytes)
  end

  def read_with_digest(path) do
    with {:ok, bytes} <- read_bytes(path),
         {:ok, project} <- decode(bytes) do
      {:ok,
       %{project: project, sha256: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)}}
    end
  end

  defp read_bytes(path) when is_binary(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, @max_bytes + 1)) do
      {:ok, bytes} when is_binary(bytes) ->
        {:ok, bytes}

      {:ok, :eof} ->
        {:ok, ""}

      {:ok, {:error, reason}} ->
        fail_reply(:read_failed, "project", "Cannot read project: #{inspect(reason)}")

      {:error, reason} ->
        fail_reply(:read_failed, "project", "Cannot open project: #{inspect(reason)}")
    end
  end

  defp read_bytes(_path), do: fail_reply(:invalid_input, "project", "Expected a file path.")

  defp version!(%{"format" => @format, "version" => version}) do
    compatible!(version in [@legacy_version, @version], "version")
    version
  end

  defp version!(_doc), do: invalid!("format", "Expected a versioned Chronos project.")

  defp parse_json!(input) do
    case Jason.decode(input, objects: :ordered_objects) do
      {:ok, doc} -> plain!(doc, 0, "project")
      {:error, _} -> invalid!("project", "Malformed JSON.")
    end
  end

  defp plain!(_value, depth, field) when depth > 16,
    do: invalid!(field, "JSON is nested too deeply.")

  defp plain!(%Jason.OrderedObject{values: pairs}, depth, field) do
    unique!(Enum.map(pairs, &elem(&1, 0)), field)
    Map.new(pairs, fn {key, value} -> {key, plain!(value, depth + 1, field <> "." <> key)} end)
  end

  defp plain!(values, depth, field) when is_list(values),
    do: Enum.map(values, &plain!(&1, depth + 1, field <> "[]"))

  defp plain!(value, _depth, _field), do: value

  defp encode_case(%Case{} = item) do
    doc = %{
      "id" => item.id,
      "settings" =>
        item.settings
        |> RunState.effective_settings()
        |> Map.take([:settings_version, :units, :values]),
      "receiver_id" => item.receiver_id,
      "checkpoint" => encode_checkpoint(item.checkpoint),
      "provenance" => item.provenance,
      "expected" => item.expected
    }

    doc = if is_nil(item.experiment), do: doc, else: Map.put(doc, "experiment", item.experiment)

    if is_nil(item.experiment_evidence),
      do: doc,
      else: Map.put(doc, "experiment_evidence", item.experiment_evidence)
  end

  defp encode_checkpoint(checkpoint) do
    %{
      "world" => encode_world(checkpoint.world),
      "bounds" => encode_bounds(checkpoint.bounds),
      "edited_world" => checkpoint.custom_world,
      "motion" => motion(checkpoint.baseline_custom_world),
      "held_nodes" => Enum.map(checkpoint.held_nodes, &encode_id/1),
      "initial_world" => encode_world(checkpoint.initial_world),
      "initial_bounds" => encode_bounds(checkpoint.initial_bounds),
      "initial_tick" => checkpoint.initial_tick
    }
  end

  defp motion(true), do: "linear"
  defp motion(false), do: "scenario"

  defp encode_world(world) do
    doc = %{
      "time_s" => world.time_s,
      "nodes" => entities(world.nodes, &encode_node/1),
      "walls" => entities(world.walls, &encode_wall/1)
    }

    if world.floor_reference,
      do: Map.put(doc, "floor_reference", world.floor_reference.document),
      else: doc
  end

  defp entities(values, encoder) do
    values |> Map.values() |> Enum.sort_by(&to_string(&1.id)) |> Enum.map(encoder)
  end

  defp encode_node(node) do
    doc = %{
      "id" => encode_id(node.id),
      "type" => node.type,
      "pos" => Tuple.to_list(node.pos),
      "vel" => Tuple.to_list(node.vel)
    }

    if node.waypoints,
      do:
        Map.put(
          doc,
          "waypoints",
          Enum.map(node.waypoints, fn {tick, pos} -> [tick | Tuple.to_list(pos)] end)
        ),
      else: doc
  end

  defp encode_wall(wall),
    do: %{
      "id" => encode_id(wall.id),
      "vertices" => Enum.map(wall.vertices, &Tuple.to_list/1),
      "normal" => Tuple.to_list(wall.normal),
      "material" => wall.material,
      "attenuation_db" => wall.attenuation_db
    }

  defp encode_id(value) when is_atom(value), do: %{"builtin" => Atom.to_string(value)}
  defp encode_id(value) when is_binary(value), do: value

  defp encode_bounds(%{min: min, max: max}),
    do: %{"min" => Tuple.to_list(min), "max" => Tuple.to_list(max)}

  defp parse_case!(item, field, model_version, version) do
    fields = ~w(id settings receiver_id checkpoint provenance expected)

    fields =
      if version == @version,
        do: fields ++ optional(item, "experiment") ++ optional(item, "experiment_evidence"),
        else: fields

    object!(item, fields, field)
    settings = parse_settings!(item["settings"], field <> ".settings")
    settings = %{settings | model_version: model_version}
    checkpoint = parse_checkpoint!(item["checkpoint"], settings, field <> ".checkpoint")
    receiver_id = id!(item["receiver_id"], field <> ".receiver_id")

    require!(
      Enum.any?(checkpoint.world.nodes, fn {id, node} ->
        to_string(id) == receiver_id and node.type == :rx
      end),
      field <> ".receiver_id",
      "Receiver is not present in the checkpoint world."
    )

    provenance = parse_provenance!(item["provenance"], field <> ".provenance")
    expected = parse_expected!(item["expected"], settings, checkpoint.world, field <> ".expected")
    experiment = parse_experiment!(item, checkpoint.world, settings.channel_model, field)

    evidence =
      if Map.has_key?(item, "experiment_evidence") do
        parse_evidence!(
          item["experiment_evidence"],
          experiment,
          settings,
          checkpoint.world,
          receiver_id,
          field <> ".experiment_evidence"
        )
      end

    %Case{
      id: id!(item["id"], field <> ".id"),
      settings: settings,
      checkpoint: checkpoint,
      receiver_id: receiver_id,
      expected: expected,
      provenance: provenance,
      experiment: experiment && experiment.document,
      experiment_evidence: evidence
    }
  end

  defp parse_experiment!(item, world, channel_model, field) do
    if Map.has_key?(item, "experiment") do
      case Experiment.parse(item["experiment"], world, channel_model) do
        {:ok, parsed} -> parsed
        {:error, error} -> invalid!(field <> "." <> error.field, error.message)
      end
    end
  end

  defp parse_evidence!(doc, %{kind: :sources} = experiment, settings, world, receiver, field) do
    object!(
      doc,
      ~w(sha256 tick time_s receiver_id receiver_key serving_transmitter_id run_seed noise_seed sample_rate_hz sample_count raw_samples aligned_samples engine metrics receiver_report dsp_paths display_paths),
      field
    )

    policy = experiment.canonical
    serving = Enum.find(policy["sources"], &(&1["key"] == policy["serving_source_key"]))
    binding = Enum.find(policy["receivers"], &(&1["node_id"] == receiver))
    seed = Chronos.SourceWaveform.noise_seed(binding["key"], settings.seed, settings.tick)
    trained? = experiment.mode == :timing_aligned
    size = if trained?, do: Chronos.Receiver.Packet.capture_length(128), else: 128

    for {key, expected} <- [
          {"sha256", experiment.sha256},
          {"tick", settings.tick},
          {"time_s", world.time_s},
          {"receiver_id", receiver},
          {"receiver_key", binding["key"]},
          {"serving_transmitter_id", serving["node_id"]},
          {"noise_seed", seed},
          {"run_seed", settings.seed},
          {"sample_rate_hz", settings.sample_rate},
          {"sample_count", size}
        ] do
      require!(
        doc[key] === expected,
        field <> "." <> key,
        "Must match this case's selected RF input."
      )
    end

    collect!(doc["raw_samples"], size, size, field <> ".raw_samples", &complex!/2)
    validate_rf_readings!(doc, trained?, field)
    doc
  end

  defp parse_evidence!(_doc, _experiment, _settings, _world, _receiver, field),
    do: invalid!(field, "RF evidence requires an explicit source policy.")

  defp validate_rf_readings!(doc, trained?, field) do
    report = doc["receiver_report"]
    decisions = doc["aligned_samples"]
    metrics = doc["metrics"]

    if trained? do
      require!(
        is_map(report),
        field <> ".receiver_report",
        "A trained capture must include a receiver report."
      )

      member!(report["sync_status"], ~w(acquired failed), field <> ".receiver_report.sync_status")
      status = report["sync_status"]
      failure = report["sync_failure"]

      require!(
        (status == "acquired" and is_nil(failure)) or
          (status == "failed" and is_binary(failure) and byte_size(failure) in 1..128),
        field <> ".receiver_report.sync_failure",
        "Only failed synchronization may carry a failure reason."
      )

      integer!(report["trials"], 1, 1, field <> ".receiver_report.trials")

      total =
        integer!(
          report["symbols_discarded"],
          0,
          128,
          field <> ".receiver_report.symbols_discarded"
        )

      evaluated =
        integer!(
          report["symbols_evaluated"],
          0,
          128,
          field <> ".receiver_report.symbols_evaluated"
        )

      available = if report["sync_status"] == "acquired", do: 128, else: 0

      require!(
        evaluated == available and total + evaluated == 128,
        field <> ".receiver_report",
        "Evaluated and discarded symbols must match synchronization status."
      )

      collect!(decisions, available, available, field <> ".aligned_samples", &complex!/2)

      bits =
        integer!(report["bits_evaluated"], 0, 768, field <> ".receiver_report.bits_evaluated")

      discarded =
        integer!(report["bits_discarded"], 0, 768, field <> ".receiver_report.bits_discarded")

      require!(
        (evaluated == 0 and bits == 0 and discarded > 0 and is_nil(report["ber"]) and
           is_nil(report["bit_errors"])) or
          (evaluated == 128 and bits > 0 and discarded == 0 and is_integer(report["bit_errors"]) and
             report["bit_errors"] in 0..bits and report["ber"] == report["bit_errors"] / bits),
        field <> ".receiver_report",
        "Invalid evaluated/discarded bits or observed BER."
      )
    else
      require!(
        report == nil and decisions == [],
        field,
        "Raw mode cannot claim training results."
      )
    end

    require!(is_map(metrics), field <> ".metrics", "Expected an RF metrics object.")
    member!(metrics["power_unit"], ~w(dBm relative_linear), field <> ".metrics.power_unit")

    for key <-
          ~w(expected_signal_power expected_interference_power expected_noise_power observed_block_power snr_db sinr_db) do
      nullable_number!(metrics[key], -1.0e308, 1.0e308, field <> ".metrics." <> key)
    end

    for key <- ~w(snr sinr) do
      state = metrics[key <> "_state"]

      require!(
        is_binary(state) and state == "finite" == is_number(metrics[key <> "_db"]),
        field <> ".metrics." <> key,
        "Ratio state and value disagree."
      )
    end

    case doc["engine"] do
      nil -> :ok
      %{"engine" => "mixed"} = mixed -> object!(mixed, ["engine"], field <> ".engine")
      provenance -> parse_provenance!(provenance, field <> ".engine")
    end

    for key <- ~w(dsp_paths display_paths) do
      set = doc[key]
      object!(set, ~w(count cap truncation omitted_count), field <> "." <> key)
      cap = if key == "dsp_paths", do: 32, else: 64
      require!(set["cap"] === cap, field <> "." <> key <> ".cap", "Unexpected path cap.")
      integer!(set["count"], 0, cap, field <> "." <> key <> ".count")

      require!(
        is_binary(set["truncation"]),
        field <> "." <> key <> ".truncation",
        "Expected path truncation state."
      )

      if set["omitted_count"],
        do: integer!(set["omitted_count"], 0, 1_000_000, field <> "." <> key <> ".omitted_count")
    end
  end

  defp complex!(value, field),
    do: collect!(value, 2, 2, field, &number!(&1, -1.0e308, 1.0e308, &2))

  defp parse_settings!(doc, field) do
    object!(doc, ~w(settings_version units values), field)

    compatible!(
      doc["settings_version"] === RunState.settings_version(),
      field <> ".settings_version"
    )

    reference = RunState.effective_settings(RunState.new())
    units = Map.new(reference.units, fn {key, value} -> {Atom.to_string(key), value} end)
    require!(doc["units"] == units, field <> ".units", "Effective settings units do not match.")

    object!(
      doc["values"],
      Enum.map(Map.keys(reference.values), &Atom.to_string/1),
      field <> ".values"
    )

    case RunState.resolve_settings(doc["values"], :portable) do
      {:ok, settings} ->
        # Resolve validates the actual domain ranges; its legacy query parser
        # may accept broader syntax, but a portable record is fully typed.
        canonical = settings |> RunState.effective_settings() |> Map.fetch!(:values)

        canonical =
          Map.new(canonical, fn {key, value} ->
            {Atom.to_string(key), if(is_atom(value), do: Atom.to_string(value), else: value)}
          end)

        require!(
          canonical === doc["values"],
          field <> ".values",
          "Use typed effective setting values."
        )

        settings

      {:error, reason} ->
        invalid!(field <> ".values", reason)
    end
  end

  defp parse_checkpoint!(doc, settings, field) do
    object!(
      doc,
      ~w(world bounds edited_world motion held_nodes initial_world initial_bounds initial_tick),
      field
    )

    initial_tick = integer!(doc["initial_tick"], 0, settings.tick, field <> ".initial_tick")
    world = parse_world!(doc["world"], field <> ".world")
    initial_world = parse_world!(doc["initial_world"], field <> ".initial_world", 0)
    held_nodes = collect!(doc["held_nodes"], 0, @max_nodes, field <> ".held_nodes", &decode_id!/2)
    unique!(held_nodes, field <> ".held_nodes")

    require!(
      Enum.all?(held_nodes, &Map.has_key?(world.nodes, &1)),
      field <> ".held_nodes",
      "Held node not found in the selected world."
    )

    require!(
      world.time_s >= initial_world.time_s,
      field <> ".world.time_s",
      "Selected world time is before initial time."
    )

    steps = settings.tick - initial_tick
    expected_elapsed = steps * Timestep.dt_seconds()
    # The live clock adds 0.1 once per tick, rather than multiplying once.
    rounding_bound = 1.0e-12 + world.time_s * max(1, steps) * 2.22e-16

    require!(
      abs(world.time_s - initial_world.time_s - expected_elapsed) <= rounding_bound,
      field <> ".world.time_s",
      "World time does not match the initial time and number of selected ticks."
    )

    motion = member!(doc["motion"], ~w(scenario linear), field <> ".motion")
    edited_world = member!(doc["edited_world"], [true, false], field <> ".edited_world")

    require!(
      motion != "linear" or edited_world,
      field <> ".motion",
      "A linear world is explicit."
    )

    require!(
      motion != "linear" or held_nodes == [],
      field <> ".held_nodes",
      "Linear worlds do not have held scenario nodes."
    )

    %{
      world: world,
      bounds: parse_bounds!(doc["bounds"], field <> ".bounds"),
      custom_world: edited_world,
      held_nodes: held_nodes,
      initial_world: initial_world,
      initial_bounds: parse_bounds!(doc["initial_bounds"], field <> ".initial_bounds"),
      initial_tick: initial_tick,
      baseline_custom_world: motion == "linear"
    }
  end

  defp parse_world!(doc, field, min_nodes \\ 1) do
    object!(doc, ~w(time_s nodes walls) ++ optional(doc, "floor_reference"), field)

    reference =
      if Map.has_key?(doc, "floor_reference") do
        case FloorReference.load(doc["floor_reference"]) do
          {:ok, decoded} -> decoded
          {:error, _} -> require!(false, field <> ".floor_reference", "Invalid raster or scale.")
        end
      end

    nodes = collect!(doc["nodes"], min_nodes, @max_nodes, field <> ".nodes", &parse_node!/2)
    walls = collect!(doc["walls"], 0, @max_walls, field <> ".walls", &parse_wall!/2)
    unique!(Enum.map(nodes, &to_string(&1.id)), field <> ".nodes")
    unique!(Enum.map(walls, &to_string(&1.id)), field <> ".walls")

    %World{
      time_s: number!(doc["time_s"], 0, @coordinate_limit, field <> ".time_s"),
      nodes: Map.new(nodes, &{&1.id, &1}),
      walls: Map.new(walls, &{&1.id, &1}),
      floor_reference: reference
    }
  end

  defp parse_node!(node, field) do
    object!(node, ~w(id type pos vel) ++ optional(node, "waypoints"), field)
    type = member!(node["type"], ~w(tx rx), field <> ".type")

    %Node{
      id: decode_id!(node["id"], field <> ".id"),
      type: if(type == "tx", do: :tx, else: :rx),
      pos: vector!(node["pos"], 3, field <> ".pos"),
      vel: vector!(node["vel"], 3, field <> ".vel"),
      waypoints:
        if(Map.has_key?(node, "waypoints"),
          do: parse_waypoints!(node["waypoints"], field <> ".waypoints")
        )
    }
  end

  defp parse_waypoints!(values, field) do
    points =
      collect!(values, 2, 13, field, fn
        [tick, x, y, z], _field -> {tick, {x, y, z}}
        _, _field -> nil
      end)

    require!(WaypointMotion.validate(points) == :ok, field, "Invalid waypoint route.")
    Enum.map(points, fn {tick, {x, y, z}} -> {tick, {x * 1.0, y * 1.0, z * 1.0}} end)
  end

  defp optional(doc, key), do: if(is_map(doc) and Map.has_key?(doc, key), do: [key], else: [])

  defp parse_wall!(wall, field) do
    object!(wall, ~w(id vertices normal material attenuation_db), field)
    normal = vector!(wall["normal"], 3, field <> ".normal")
    require!(Geometry.norm(normal) > 1.0e-9, field <> ".normal", "Wall normal must be nonzero.")
    vertices = collect!(wall["vertices"], 3, 256, field <> ".vertices", &vector!(&1, 3, &2))
    validate_polygon!(vertices, normal, field <> ".vertices")
    material = Material.fetch(wall["material"])
    require!(!is_nil(material), field <> ".material", "Choose a catalogue material.")

    %Wall{
      id: decode_id!(wall["id"], field <> ".id"),
      vertices: vertices,
      normal: normal,
      material: material.id,
      attenuation_db:
        nullable_number!(wall["attenuation_db"], 0, @coordinate_limit, field <> ".attenuation_db")
    }
  end

  defp validate_polygon!([origin | _] = vertices, normal, field) do
    unique!(vertices, field)
    {:ok, direction} = Geometry.normalize(normal)
    relative = Enum.map(vertices, &Geometry.sub(&1, origin))
    extent = Enum.max(Enum.map(relative, &Geometry.norm/1))

    require!(
      Enum.all?(relative, &(abs(Geometry.dot(&1, direction)) <= max(1.0, extent) * 1.0e-9)),
      field,
      "Vertices do not lie in the plane defined by the wall normal."
    )

    twice_area =
      relative
      |> Enum.zip(tl(relative) ++ [hd(relative)])
      |> Enum.reduce(0.0, fn {from, to}, area ->
        area + Geometry.dot(Geometry.cross(from, to), direction)
      end)

    require!(abs(twice_area) > 1.0e-15, field, "Wall polygon must enclose a nonzero area.")
  end

  defp parse_bounds!(doc, field) do
    object!(doc, ~w(min max), field)
    {min_x, min_y} = min = vector!(doc["min"], 2, field <> ".min")
    {max_x, max_y} = max = vector!(doc["max"], 2, field <> ".max")

    require!(
      min_x < max_x and min_y < max_y,
      field,
      "Bounds must have positive extent on both axes."
    )

    %{min: min, max: max}
  end

  defp parse_provenance!(doc, field) do
    object!(doc, ~w(app_version engine engine_version), field)
    member!(doc["engine"], ~w(native reference), field <> ".engine")
    id!(doc["app_version"], field <> ".app_version")
    id!(doc["engine_version"], field <> ".engine_version")
    doc
  end

  defp parse_expected!(doc, settings, world, field) do
    object!(doc, ~w(effective_seed paths samples metrics), field)

    require!(
      doc["effective_seed"] === SimFrame.effective_seed(settings.seed, settings.tick),
      field <> ".effective_seed",
      "Effective seed must match the saved tick and base seed."
    )

    ids = world |> World.nodes_by_type(:tx) |> Enum.map(&to_string(&1.id))
    collect!(doc["paths"], 0, 64, field <> ".paths", &parse_path!(&1, ids, &2))
    collect!(doc["samples"], 128, 128, field <> ".samples", &vector!(&1, 2, &2))

    metrics_field = field <> ".metrics"
    metrics = doc["metrics"]

    object!(
      metrics,
      ~w(sample_power_linear path_sum_dbm noise_power_dbm path_count modulation ber),
      metrics_field
    )

    number!(metrics["sample_power_linear"], 0, 1.0e308, metrics_field <> ".sample_power_linear")
    nullable_number!(metrics["path_sum_dbm"], -1.0e308, 1.0e308, metrics_field <> ".path_sum_dbm")

    nullable_number!(
      metrics["noise_power_dbm"],
      -1.0e308,
      1.0e308,
      metrics_field <> ".noise_power_dbm"
    )

    integer!(metrics["path_count"], 0, 32, metrics_field <> ".path_count")
    member!(metrics["modulation"], ~w(bpsk qpsk qam16 qam64), metrics_field <> ".modulation")
    number!(metrics["ber"], 0, 1, metrics_field <> ".ber")
    doc
  end

  defp parse_path!(doc, ids, field) do
    object!(doc, ~w(kind points bounces gain delay_s doppler_hz tx_id), field)

    member!(
      doc["kind"],
      ~w(los reflection diffraction transmission statistical),
      field <> ".kind"
    )

    collect!(doc["points"], 0, 256, field <> ".points", &vector!(&1, 3, &2))
    integer!(doc["bounces"], 0, 4, field <> ".bounces")
    number!(doc["gain"], -1.0e308, 1.0e308, field <> ".gain")
    number!(doc["delay_s"], 0, 1.0e308, field <> ".delay_s")
    number!(doc["doppler_hz"], -1.0e308, 1.0e308, field <> ".doppler_hz")
    member!(doc["tx_id"], [nil | ids], field <> ".tx_id")
    doc
  end

  defp decode_id!(%{"builtin" => name} = doc, field) when map_size(doc) == 1 do
    Map.get(@internal_ids, name) ||
      invalid!(field, "Unknown built-in ID; custom IDs must be strings.")
  end

  defp decode_id!(value, field), do: id!(value, field)

  defp id!(value, field) do
    require!(
      is_binary(value) and byte_size(value) in 1..256 and String.valid?(value),
      field,
      "Expected a nonempty ID of at most 256 bytes."
    )

    value
  end

  defp unique!(values, field),
    do:
      require!(
        MapSet.size(MapSet.new(values)) == length(values),
        field,
        "Duplicate IDs or object keys are not supported."
      )

  defp object!(value, keys, field) do
    require!(is_map(value), field, "Expected an object.")
    missing = keys -- Map.keys(value)
    unknown = Map.keys(value) -- keys
    require!(missing == [], field, "Missing fields: #{Enum.join(Enum.sort(missing), ", ")}.")
    require!(unknown == [], field, "Unknown fields: #{Enum.join(Enum.sort(unknown), ", ")}.")
  end

  defp collect!(values, min, max, field, parse) do
    require!(
      is_list(values) and length(values) in min..max,
      field,
      "Expected an array of #{min} to #{max} elements."
    )

    values |> Enum.with_index() |> Enum.map(fn {value, n} -> parse.(value, "#{field}[#{n}]") end)
  end

  defp vector!(value, count, field) do
    collect!(value, count, count, field, &number!(&1, -@coordinate_limit, @coordinate_limit, &2))
    |> List.to_tuple()
  end

  defp number!(value, min, max, field) do
    require!(
      is_number(value) and value >= min and value <= max,
      field,
      "Expected a finite number in #{min}..#{max}."
    )

    value
  end

  defp nullable_number!(nil, _min, _max, _field), do: nil
  defp nullable_number!(value, min, max, field), do: number!(value, min, max, field)

  defp integer!(value, min, max, field) do
    require!(
      is_integer(value) and value in min..max,
      field,
      "Expected an integer in #{min}..#{max}."
    )

    value
  end

  defp member!(value, allowed, field) do
    require!(value in allowed, field, "Unsupported value.")
    value
  end

  defp require!(true, _field, _message), do: :ok
  defp require!(false, field, message), do: invalid!(field, message)

  defp compatible!(true, _field), do: :ok

  defp compatible!(false, field),
    do:
      raise(Error,
        code: :incompatible_version,
        field: field,
        message: "This project requires a compatible version of Chronos."
      )

  defp invalid!(field, message),
    do: raise(Error, code: :invalid_input, field: field, message: message)

  defp fail_reply(code, field, message),
    do: {:error, %Error{code: code, field: field, message: message}}
end
