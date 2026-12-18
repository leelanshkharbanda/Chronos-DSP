defmodule ChronosWeb.LocalProjects.RecoveryDiff do
  @moduledoc false

  alias Chronos.{Project, RunState}

  @labels %{
    tx_power: "TX power",
    tx_gain_dbi: "TX antenna gain",
    rx_gain_dbi: "RX antenna gain",
    sample_rate: "Sample rate",
    carrier_freq_hz: "Carrier frequency",
    noise_power: "Configured noise power",
    noise_figure_db: "Noise figure",
    bandwidth_hz: "Bandwidth",
    cable_loss_db: "Cable loss",
    link_budget: "Link budget",
    channel_model: "Channel model",
    diffraction_model: "Diffraction model",
    delay_scale: "Delay scale",
    max_bounces: "Maximum reflections"
  }

  def between(%{snapshot: saved}, %{snapshot: draft}) do
    {:ok, original} = Project.case_for(saved.project, nil)
    {:ok, newer} = Project.case_for(draft.project, nil)

    changes =
      change("Selected receiver", original.receiver_id, newer.receiver_id) ++
        node_changes(original, newer) ++
        scalar_changes(original, newer) ++
        wall_changes(original, newer)

    note =
      cond do
        changes != [] ->
          nil

        saved.project == draft.project and saved != draft ->
          "Only the project name or notes changed. The stored experiment is unchanged."

        saved.project == draft.project ->
          "No difference in the stored experiment or local metadata."

        true ->
          "The displayed inputs match. Other case data or stored observations differ."
      end

    {shown, rest} = Enum.split(changes, 8)

    %{
      changes: shown,
      remaining: length(rest),
      note: note,
      different_ticks: original.settings.tick != newer.settings.tick
    }
  end

  def between(_, _) do
    %{
      changes: [],
      remaining: 0,
      different_ticks: false,
      note: "A validated manual save and autosave are both needed to compare inputs."
    }
  end

  defp scalar_changes(original, newer) do
    left = RunState.effective_settings(original.settings)
    right = RunState.effective_settings(newer.settings)

    Enum.flat_map(Enum.sort(Map.keys(left.values)), fn field ->
      change(
        Map.get(@labels, field, field_label(field)),
        left.values[field],
        right.values[field],
        right.units[field]
      )
    end)
  end

  defp field_label(field) do
    field |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize()
  end

  defp node_changes(original, newer) do
    left = original.checkpoint.world.nodes
    right = newer.checkpoint.world.nodes
    selected = Enum.uniq([original.receiver_id, newer.receiver_id])

    Enum.flat_map(ordered_keys(left, right, selected), fn id ->
      before = left[id]
      after_edit = right[id]
      type = (after_edit || before).type |> to_string() |> String.upcase()
      label = "#{type} #{id}"

      position =
        change(
          label <> " position (x, y, z)",
          node_field(before, :pos),
          node_field(after_edit, :pos),
          "m"
        )

      if before && after_edit do
        position ++ change(label <> " velocity", before.vel, after_edit.vel, "m/s")
      else
        position
      end
    end)
  end

  defp wall_changes(original, newer) do
    left = original.checkpoint.world.walls
    right = newer.checkpoint.world.walls

    Enum.flat_map(ordered_keys(left, right, []), fn id ->
      case {left[id], right[id]} do
        {same, same} ->
          []

        {before, after_edit} ->
          original_description = describe_wall(before)
          recent_description = describe_wall(after_edit)

          recent_description =
            if original_description == recent_description,
              do: recent_description <> " · vertices or normal changed",
              else: recent_description

          [{"Wall #{id}", original_description, recent_description}]
      end
    end)
  end

  defp ordered_keys(left, right, preferred) do
    (Map.keys(left) ++ Map.keys(right))
    |> Enum.uniq()
    |> Enum.sort_by(fn key -> {to_string(key) not in preferred, to_string(key)} end)
  end

  defp node_field(nil, _), do: nil
  defp node_field(node, key), do: Map.fetch!(node, key)

  defp change(label, before, after_edit, unit \\ nil)

  defp change(_label, same, same, _unit), do: []

  defp change(label, before, after_edit, unit) do
    saved = format(before, unit)
    draft = format(after_edit, unit)
    draft = if saved == draft, do: draft <> " (changed below display precision)", else: draft
    [{label, saved, draft}]
  end

  defp describe_wall(nil), do: "Not present"

  defp describe_wall(wall) do
    vertices = wall.vertices

    midpoint =
      vertices
      |> Enum.reduce({0.0, 0.0, 0.0}, &Chronos.Geometry.add/2)
      |> Chronos.Geometry.scale(1.0 / length(vertices))

    material = to_string(wall.material)
    loss = format(wall.attenuation_db, "dB")

    "#{material} · #{length(vertices)} vertices · center #{format(midpoint, "m")} · reflection override #{if(wall.attenuation_db == nil, do: "none", else: loss)}"
  end

  defp format(nil, _), do: "Not present"

  defp format({x, y, z}, unit),
    do: "(" <> Enum.map_join([x, y, z], ", ", &number/1) <> ")" <> suffix(unit)

  defp format(value, unit) when is_number(value), do: number(value) <> suffix(unit)
  defp format(value, _), do: to_string(value)

  defp suffix(nil), do: ""
  defp suffix(unit), do: " " <> unit

  defp number(value) when is_integer(value), do: Integer.to_string(value)
  defp number(value), do: value |> Float.round(6) |> :erlang.float_to_binary([:short])
end
