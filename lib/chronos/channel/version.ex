defmodule Chronos.Channel.Version do
  @moduledoc "Propagation revisions that can be rendered and replayed."

  @legacy "chronos-propagation-1"
  @current "chronos-propagation-2"

  def legacy, do: @legacy
  def current, do: @current

  def supported?(version), do: version in [@legacy, @current]

  def from_opts(opts) do
    version = Keyword.get(opts, :model_version, @current)

    if supported?(version),
      do: version,
      else: raise(ArgumentError, "unsupported propagation model")
  end

  def doppler_sign(@legacy), do: 1.0
  def doppler_sign(@current), do: -1.0
end
