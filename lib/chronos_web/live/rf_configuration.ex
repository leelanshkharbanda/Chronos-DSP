defmodule ChronosWeb.RFConfiguration do
  @moduledoc false

  alias Chronos.{Experiment, Modem, Project, RunState, SourcePolicy}
  alias Chronos.Receiver.Aligned

  @source_fields ~w(waveform_seed tx_power_dbm tx_gain_dbi phase_rad modulation)
  @form_fields ~w(mode serving receiver receiver_mode shared_seed)

  def bind(nodes, %RunState{} = settings, previous \\ nil) do
    old = previous || %{}
    old_sources = Map.new(old[:sources] || [], &{&1.id, &1})
    old_receivers = Map.new(old[:receivers] || [], &{&1.id, &1})
    sources = for %{id: id} <- typed(nodes, "tx"), do: old_sources[id] || source(id, settings)

    receivers =
      for %{id: id} <- typed(nodes, "rx"), do: old_receivers[id] || %{id: id, key: stable_key(id)}

    %{
      sources: sources,
      receivers: receivers,
      mode: old[:mode] || "independent",
      receiver_mode: old[:receiver_mode] || "raw",
      shared_seed: old[:shared_seed] || to_string(settings.seed),
      serving: pick(old, :serving, sources, :key),
      receiver: pick(old, :receiver, receivers, :id)
    }
  end

  defp typed(nodes, type), do: nodes |> Enum.filter(&(&1.type == type)) |> Enum.sort_by(& &1.id)

  defp pick(old, field, options, option_field) do
    if Map.has_key?(old, field) do
      if Enum.any?(options, &(Map.fetch!(&1, option_field) == old[field])),
        do: old[field],
        else: ""
    else
      (List.first(options) || %{})[option_field] || ""
    end
  end

  def bound?(draft, nodes) do
    Enum.map(typed(nodes, "tx"), & &1.id) == Enum.sort(Enum.map(draft.sources, & &1.id)) and
      Enum.map(typed(nodes, "rx"), & &1.id) == Enum.sort(Enum.map(draft.receivers, & &1.id))
  end

  defp stable_key(id), do: "node_" <> Base.url_encode64(:crypto.hash(:sha256, id), padding: false)

  defp source(id, settings) do
    modulation = if settings.modulation in Modem.schemes(), do: settings.modulation, else: :qpsk

    %{
      id: id,
      key: stable_key(id),
      values: %{
        "waveform_seed" => to_string(settings.seed),
        "tx_power_dbm" => to_string(settings.tx_power),
        "tx_gain_dbi" => to_string(settings.tx_gain_dbi),
        "phase_rad" => "0.0",
        "modulation" => to_string(modulation)
      }
    }
  end

  def restore(%Project.Case{experiment: %{"source_policy" => %{} = policy} = doc} = item) do
    %{
      sources:
        Enum.map(policy["sources"], fn source ->
          %{
            id: source["node_id"],
            key: source["key"],
            values: Map.new(@source_fields, &{&1, text(source[&1])})
          }
        end)
        |> Enum.sort_by(& &1.id),
      receivers: Enum.map(policy["receivers"], &%{id: &1["node_id"], key: &1["key"]}),
      mode: policy["mode"],
      receiver_mode: if(doc["receiver_policy"], do: "trained", else: "raw"),
      shared_seed: text(policy["shared_waveform_seed"] || item.settings.seed),
      serving: policy["serving_source_key"],
      receiver: item.receiver_id
    }
  end

  def restore(_), do: nil

  defp text(nil), do: ""
  defp text(value), do: to_string(value)

  def update(draft, params) when is_map(params) do
    fields = Map.take(params, @form_fields)
    incoming = if is_map(params["sources"]), do: params["sources"], else: %{}

    draft =
      Enum.reduce(fields, draft, fn {key, value}, acc ->
        Map.put(acc, String.to_existing_atom(key), form_text(value))
      end)

    %{
      draft
      | sources:
          Enum.map(draft.sources, fn source ->
            fields = incoming[source.key]

            if is_map(fields) do
              %{
                source
                | values:
                    Map.merge(
                      source.values,
                      Map.new(Map.take(fields, @source_fields), fn {name, value} ->
                        {name, form_text(value)}
                      end)
                    )
              }
            else
              source
            end
          end)
    }
  end

  defp form_text(value) when is_binary(value) and byte_size(value) <= 128, do: value
  defp form_text(_), do: ""

  def document(draft) do
    cond do
      draft.mode not in ~w(independent synchronized_shared) ->
        invalid("source-mode", "Choose a supported waveform policy.")

      draft.receiver_mode not in ~w(raw trained) ->
        invalid("receiver-mode", "Choose raw or trained timing.")

      draft.receivers == [] or not Enum.any?(draft.receivers, &(&1.id == draft.receiver)) ->
        invalid("receiver", "Choose a receiver bound to this scene.")

      draft.sources == [] or not Enum.any?(draft.sources, &(&1.key == draft.serving)) ->
        invalid("serving", "Choose the serving transmitter explicitly.")

      true ->
        mode =
          if draft.mode == "synchronized_shared", do: :synchronized_shared, else: :independent

        receiver_mode = if draft.receiver_mode == "trained", do: :timing_aligned, else: :block

        source = %{
          "version" => SourcePolicy.version_for(mode, receiver_mode),
          "mode" => draft.mode,
          "serving_source_key" => draft.serving,
          "shared_waveform_seed" =>
            if(draft.mode == "synchronized_shared", do: integer(draft.shared_seed)),
          "sources" => Enum.map(draft.sources, &encode_source(&1, draft.mode)),
          "receivers" => Enum.map(draft.receivers, &%{"key" => &1.key, "node_id" => &1.id})
        }

        timing =
          if receiver_mode == :timing_aligned, do: %{"version" => 1, "mode" => Aligned.version()}

        {:ok, Experiment.document(source, timing)}
    end
  end

  def input_error(%Project.Error{field: field, message: message}, draft) do
    control =
      case Regex.run(~r/\.sources\[(\d+)\]\.([a-z_]+)\z/, field) do
        [_, i, name] ->
          "#{Enum.at(draft.sources, String.to_integer(i)).key}-#{name}"

        _ ->
          Map.get(
            %{
              "experiment.source_policy.shared_waveform_seed" => "shared-seed",
              "experiment.source_policy.serving_source_key" => "serving",
              "experiment.receiver_policy" => "receiver-mode"
            },
            field,
            "problem"
          )
      end

    %{control: control, message: message}
  end

  def invalid(control, message), do: {:error, %{control: control, message: message}}

  defp encode_source(source, mode) do
    values = source.values

    %{
      "key" => source.key,
      "node_id" => source.id,
      "waveform_seed" => if(mode == "independent", do: integer(values["waveform_seed"])),
      "tx_power_dbm" => integer(values["tx_power_dbm"]),
      "tx_gain_dbi" => number(values["tx_gain_dbi"]),
      "phase_rad" => number(values["phase_rad"]),
      "modulation" => values["modulation"]
    }
  end

  defp integer(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp number(value) do
    case Float.parse(value) do
      {number, ""} -> number
      _ -> nil
    end
  end
end
