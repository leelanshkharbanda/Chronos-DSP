defmodule Chronos.Receiver.Policy do
  @moduledoc "Strict versioned receiver selection for offline experiment files."

  alias Chronos.Receiver.Aligned

  @doc "Accepts only an explicit receiver implementation and known policy version."
  def parse(%{"version" => 1, "mode" => mode} = policy) when map_size(policy) == 2 do
    if mode == Aligned.version(), do: {:ok, :timing_aligned}, else: invalid()
  end

  def parse(_), do: invalid()

  defp invalid, do: {:error, ~s(require exactly {"version":1,"mode":"#{Aligned.version()}"})}
end
