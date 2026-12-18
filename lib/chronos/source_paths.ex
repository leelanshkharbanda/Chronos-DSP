defmodule Chronos.SourcePaths do
  @moduledoc false

  alias Chronos.{Channel, World}
  alias Chronos.Channel.{PathProvenance, Physics}

  @dsp_cap 32
  @display_cap 64

  @doc "Reuses the geometric channel search per source, then applies one shared receiver cap."
  def select(world, receiver, sources, opts, purpose) when purpose in [:dsp, :display] do
    cap = if purpose == :dsp, do: @dsp_cap, else: @display_cap

    {candidates, counts} =
      Enum.flat_map_reduce(sources, %{enumerated: 0, search_limits: []}, fn source, counts ->
        source_opts =
          Keyword.merge(opts, tx_power: source.power, tx_gain_dbi: source.gain, max_paths: cap)

        single_source_world = %{
          world
          | nodes: %{
              source.node_id => World.node(world, source.node_id),
              receiver.node_id => World.node(world, receiver.node_id)
            }
        }

        selection = Channel.path_selection!(single_source_world, receiver.node_id, source_opts)

        entries =
          Enum.map(selection.paths, fn path ->
            %{source: source, path: update_path(path, source, source_opts)}
          end)

        limits = Enum.map(selection.search_limits, &Map.put(&1, :source_key, source.key))

        {entries,
         %{
           enumerated: counts.enumerated + selection.enumerated_count,
           search_limits: limits ++ counts.search_limits
         }}
      end)

    # A source's first cap paths suffice for the global cap. Equal gains are
    # tied by stable source key, then the existing within-source ranking.
    entries =
      candidates
      |> Enum.with_index()
      |> Enum.sort_by(fn {%{path: path, source: source}, rank} ->
        {-path.gain, source.key, rank}
      end)
      |> Enum.take(cap)
      |> Enum.map(&elem(&1, 0))

    count = length(entries)
    dropped = counts.enumerated - count

    %{
      entries: entries,
      cap: cap,
      count: count,
      enumerated_count: counts.enumerated,
      dropped_at_final_cap: dropped,
      omitted_count: if(counts.search_limits == [], do: dropped),
      truncation: truncation(dropped, counts.search_limits),
      search_limits: Enum.reverse(counts.search_limits)
    }
  end

  defp update_path(path, source, opts) do
    %{
      path
      | gain: Physics.render_path_gain(path.gain, opts),
        phase: Physics.wrap_phase(path.phase + source.phase)
    }
  end

  defp truncation(dropped, _search) when dropped > 0, do: "truncated"
  defp truncation(_dropped, [_ | _]), do: "unknown"
  defp truncation(_dropped, []), do: "complete"

  def display(selection, receiver) do
    paths = Enum.map(selection.entries, &physical_path/1)

    selection
    |> Map.delete(:entries)
    |> Map.put(:paths, paths)
    |> then(&PathProvenance.display(receiver.key, &1))
    |> Map.merge(%{receiver_key: receiver.key, receiver_id: to_string(receiver.node_id)})
  end

  def rendered(selection, receiver, source_policy) do
    paths = Enum.map(selection.entries, &physical_path/1)
    packed = Chronos.Packing.pack_paths(paths)

    selection
    |> Map.delete(:entries)
    |> Map.put(:paths, paths)
    |> then(&PathProvenance.rendered(receiver.key, &1, packed))
    |> Map.merge(%{
      receiver_key: receiver.key,
      receiver_id: to_string(receiver.node_id),
      source_policy: source_policy
    })
    |> Map.update!(:paths, fn paths ->
      Enum.zip_with(paths, selection.entries, fn path, entry ->
        Map.merge(path, %{
          source_key: entry.source.key,
          tx_id: to_string(entry.source.node_id),
          receiver_key: receiver.key,
          rx_id: to_string(receiver.node_id)
        })
      end)
    end)
  end

  defp physical_path(%{path: path, source: source}), do: %{path | tx_id: source.key}
end
