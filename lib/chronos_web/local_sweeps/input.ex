defmodule ChronosWeb.LocalSweeps.Input do
  @moduledoc false

  alias Chronos.{Material, Project}
  alias Chronos.Sweep.Plan

  @number_fields ~w(carrier_hz tx_power_dbm ticks seeds repetitions)
  @list_fields ~w(materials receiver_ids)
  @blank %{"wall_id" => "", "tx_source_key" => "", "materials" => [], "receiver_ids" => []}

  def cases(project), do: [project.baseline | project.variants]

  def initial(project, preferred) do
    item = Enum.find(cases(project), &(&1.id == preferred))
    {:ok, default} = Project.case_for(project, nil)
    for_case(item || default)
  end

  def for_case(item) do
    walls = walls(item)

    @blank
    |> Map.merge(Map.new(@number_fields, &{&1, ""}))
    |> Map.put("wall_id", if(length(walls) == 1, do: hd(walls).id |> to_string(), else: ""))
  end

  def form(params) when is_map(params) do
    scalars =
      Map.new(["wall_id", "tx_source_key" | @number_fields], fn key ->
        value = Map.get(params, key)
        {key, if(is_binary(value), do: String.slice(value, 0, 512), else: "")}
      end)

    selected =
      Map.new(@list_fields, fn key ->
        values = Map.get(params, key)
        {key, if(is_list(values), do: Enum.take(values, 33), else: [])}
      end)

    Map.merge(scalars, selected)
  end

  def spec(item, form) do
    with {:ok, carriers} <- integers(form["carrier_hz"], "carrier_hz", "integer Hz"),
         {:ok, powers} <- integers(Map.get(form, "tx_power_dbm", ""), "tx_power_dbm", "whole dBm"),
         {:ok, ticks} <- integers(form["ticks"], "ticks", "integer tick numbers"),
         {:ok, seeds} <- seeds(form, item.settings.seed) do
      spec =
        %{"version" => 1, "case_id" => item.id}
        |> put_present("wall_id", form["wall_id"])
        |> put_present("materials", form["materials"])
        |> put_present("receiver_ids", form["receiver_ids"])
        |> put_present("carrier_hz", carriers)
        |> put_present("tx_power_dbm", powers)
        |> put_present("tx_source_key", form["tx_source_key"])
        |> put_present("ticks", ticks)
        |> put_present("seeds", seeds)

      {:ok, spec}
    end
  end

  def walls(%{settings: %{channel_model: :geometric}, checkpoint: %{world: world}}) do
    world.walls |> Map.values() |> Enum.sort_by(&to_string(&1.id))
  end

  def walls(_), do: []

  def receivers(item), do: item |> Plan.receiver_ids() |> Enum.sort()

  def materials, do: Material.list()

  defp seeds(form, saved_seed) do
    with {:ok, given} <- integers(form["seeds"], "seeds", "integer base seeds"),
         {:ok, repetitions} <- repetitions(form["repetitions"]) do
      case {given, repetitions} do
        {nil, nil} ->
          {:ok, nil}

        {seeds, nil} ->
          {:ok, seeds}

        {nil, n} ->
          {:ok, Enum.to_list(saved_seed..(saved_seed + n - 1))}

        {[seed], n} ->
          {:ok, Enum.to_list(seed..(seed + n - 1))}

        {_, _} ->
          Plan.invalid(
            "repetitions",
            "Use one starting seed or clear repetitions to enter separate seeds."
          )
      end
    end
  end

  defp repetitions(text) do
    case integers(text, "repetitions", "one integer from 1 to 32") do
      {:ok, nil} -> {:ok, nil}
      {:ok, [n]} when n in 1..32 -> {:ok, n}
      _ -> Plan.invalid("repetitions", "Use one integer from 1 to 32.")
    end
  end

  defp integers(text, field, unit) do
    if String.trim(text) == "" do
      {:ok, nil}
    else
      values = String.split(text, ",", parts: 33) |> Enum.map(&Integer.parse(String.trim(&1)))

      if length(values) <= 32 and Enum.all?(values, &match?({_, ""}, &1)) do
        {:ok, Enum.map(values, &elem(&1, 0))}
      else
        Plan.invalid(field, "Enter up to 32 comma-separated values as #{unit}.")
      end
    end
  end

  defp put_present(map, _, value) when value in [nil, "", []], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
