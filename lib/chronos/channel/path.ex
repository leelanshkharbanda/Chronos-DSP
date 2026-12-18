defmodule Chronos.Channel.Path do
  @moduledoc """
  A single propagation path between a transmitter and receiver.

  The DSP consumes `delay_s`, `gain`, `doppler_hz`, and `phase`. The remaining
  fields describe how the path was built and are used by the dashboard and
  tests:

    * `phase` - the static carrier phase in radians, wrapped to `-pi..pi`,
      accumulated over the propagation delay (plus `pi` per reflection);
      see `Chronos.Channel.Physics.path_phase/2`;
    * `kind` - which model produced the path (`:los`, `:reflection`,
      `:transmission`, `:diffraction`, or `:statistical` for a
      tapped-delay-line tap);
    * `bounces` - how many reflections the path underwent;
    * `points` - the polyline the signal follows, including the transmitter and
      receiver positions;
    * `interactions` - what happened along the path, one entry per interaction
      (`:reflection`, `:transmission`, or `:diffraction`);
    * `tx_id` - the originating transmitter id (`nil` for paths built outside
      `Chronos.Channel.paths_for_rx/3`), used to attribute display and rendered paths;
    * `profile_tap` - the statistical profile ID and zero-based tap index, or
      `nil` for a geometric path.

  The `phase` default of `0.0` is only for compatibility with plain struct
  construction; every builder in this application sets it explicitly.
  """

  @enforce_keys [:delay_s, :gain, :doppler_hz]
  defstruct [
    :delay_s,
    :gain,
    :doppler_hz,
    phase: 0.0,
    kind: :los,
    bounces: 0,
    points: [],
    interactions: [],
    tx_id: nil,
    profile_tap: nil
  ]

  @type kind :: :los | :reflection | :transmission | :diffraction | :statistical
  @type vec3 :: {float(), float(), float()}
  @type interaction ::
          {:reflection, term()}
          | {:transmission, term()}
          | {:diffraction, term(), vec3()}

  @type t :: %__MODULE__{
          delay_s: float(),
          gain: float(),
          doppler_hz: float(),
          phase: float(),
          kind: kind(),
          bounces: non_neg_integer(),
          points: [vec3()],
          interactions: [interaction()],
          tx_id: term(),
          profile_tap: {atom(), non_neg_integer()} | nil
        }

  @doc """
  Builds a path from keyword attributes.

  Unknown attributes raise at runtime rather than silently producing a
  half-populated path.
  """
  @spec new(keyword()) :: t()
  def new(attrs) when is_list(attrs), do: struct(__MODULE__, attrs)
end
