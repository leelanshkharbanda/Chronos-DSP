defmodule Chronos.Channel.PathProvenance do
  @moduledoc """
  Identity and counting for a bounded receiver path set.

  IDs describe the route, not its rank or calculated coefficients: source and
  receiver IDs, ordered wall interactions, or profile and tap index. A
  diffraction route identifies its wall sequence, not a particular edge point.
  """

  alias Chronos.Packing

  def display(receiver, selection) do
    selection
    |> summary(receiver)
    |> Map.put(:path_ids, Enum.map(selection.paths, &id(&1, receiver)))
  end

  def rendered(receiver, selection, packed_paths) do
    paths =
      Enum.zip_with(selection.paths, Packing.unpack_paths!(packed_paths), fn path, packed ->
        %{
          id: id(path, receiver),
          tx_id: to_string(path.tx_id),
          rx_id: to_string(receiver),
          kind: to_string(path.kind),
          wall_ids: Enum.map(path.interactions, &to_string(elem(&1, 1))),
          tap: tap(path.profile_tap),
          delay_s: packed.delay_s,
          gain: packed.gain,
          doppler_hz: packed.doppler_hz,
          phase_rad: packed.phase
        }
      end)

    selection
    |> summary(receiver)
    |> Map.merge(%{paths: paths, source_policy: "shared_demo_waveform"})
  end

  defp summary(selection, receiver) do
    selection |> Map.delete(:paths) |> Map.put(:receiver_id, to_string(receiver))
  end

  defp id(path, receiver) do
    wall_ids = Enum.map(path.interactions, &elem(&1, 1))
    identity = {path.tx_id, receiver, path.kind, wall_ids, path.profile_tap}
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(identity, [:deterministic]))
    "path-v1-" <> Base.url_encode64(digest, padding: false)
  end

  defp tap(nil), do: nil
  defp tap({profile, index}), do: %{profile: to_string(profile), index: index}
end
