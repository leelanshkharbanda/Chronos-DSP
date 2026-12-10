defmodule Chronos.Material do
  @moduledoc """
  Illustrative material catalogue for the geometric channel.

  Each coefficient is a loss magnitude in decibels. A positive value means
  attenuation and is applied as a linear amplitude factor of
  `10 ** (-loss_db / 20)`, consistent with
  `Chronos.Channel.Physics.db_to_linear/1`.

  The values below are intentionally simple and illustrative; they are not
  calibrated measurements. They let the simulator demonstrate how material
  choice changes reflection, transmission, and diffraction without presenting
  the catalogue as a measurement-grade database.

  A wall's material supplies all three losses. An explicit numeric
  `wall.attenuation_db` overrides only the reflection loss, and only when it
  is finite and non-negative; transmission and diffraction always come from
  the material.
  """

  alias Chronos.Channel.Physics

  @default_id :concrete

  # Frequency-dependent wall penetration (Wave 4A). The catalogue losses
  # are anchored to the 2.4 GHz reference catalogue values. Above the
  # reference, an ITU-inspired per-material slope (dB per decade above
  # 2.4 GHz) is added, capped so a single wall never exceeds 80 dB.
  # Metal is modelled as frequency-flat (slope 0.0, fully reflecting at
  # every band). At or below the reference frequency the catalogue loss
  # is returned unchanged, so existing 2.4 GHz results are preserved.
  @reference_freq_hz 2_400_000_000
  @max_transmission_loss_db 80.0

  @transmission_freq_slope_db_per_decade %{
    brick: 14.0,
    concrete: 18.0,
    drywall: 4.0,
    glass: 6.0,
    metal: 0.0,
    plaster: 9.0,
    plywood: 8.0,
    reinforced_concrete: 20.0,
    soil: 10.0,
    water: 10.0,
    wood: 6.0
  }

  @enforce_keys [:id, :name, :reflection_loss_db, :transmission_loss_db, :diffraction_loss_db]
  defstruct [
    :id,
    :name,
    :reflection_loss_db,
    :transmission_loss_db,
    :diffraction_loss_db
  ]

  @type id :: atom() | String.t()

  @type t :: %__MODULE__{
          id: atom(),
          name: String.t(),
          reflection_loss_db: float(),
          transmission_loss_db: float(),
          diffraction_loss_db: float()
        }

  # {id, display name, reflection loss dB, transmission loss dB, diffraction loss dB}
  @catalogue [
    {:brick, "Brick", 4.0, 10.0, 4.0},
    {:concrete, "Concrete", 6.0, 18.0, 6.0},
    {:drywall, "Drywall", 2.0, 4.0, 2.0},
    {:glass, "Glass", 1.0, 3.0, 1.0},
    {:metal, "Metal", 0.5, 40.0, 2.0},
    {:plaster, "Plaster", 3.0, 8.0, 3.0},
    {:plywood, "Plywood", 3.5, 7.0, 3.5},
    {:reinforced_concrete, "Reinforced Concrete", 8.0, 24.0, 8.0},
    {:soil, "Soil", 5.0, 12.0, 5.0},
    {:water, "Water", 2.0, 20.0, 2.0},
    {:wood, "Wood", 3.0, 6.0, 3.0}
  ]

  @doc "Returns the material catalogue, sorted by id."
  @spec list() :: [t()]
  def list do
    @catalogue
    |> Enum.map(&to_struct/1)
    |> Enum.sort_by(&Atom.to_string(&1.id))
  end

  @doc "Returns all material ids, sorted by id."
  @spec ids() :: [id()]
  def ids, do: Enum.map(list(), & &1.id)

  @doc "Returns a material by atom or string id; unknown ids fall back to concrete."
  @spec get(id() | nil) :: t()
  def get(id), do: fetch(id) || default()

  @doc """
  Returns a material by atom or string id.

  Raises `ArgumentError` when the id is not present in the catalogue.
  """
  @spec get!(id()) :: t()
  def get!(id) do
    case fetch(id) do
      nil -> raise ArgumentError, "unknown material id: #{inspect(id)}"
      material -> material
    end
  end

  @doc "Returns the default material (concrete)."
  @spec default() :: t()
  def default, do: get!(@default_id)

  @doc """
  Returns the material for a wall.

  A known `material` id is used directly. Missing or unknown ids fall back to
  the default material and never raise.
  """
  @spec for_wall(map()) :: t()
  def for_wall(%{material: id}), do: fetch(id) || default()
  def for_wall(_wall), do: default()

  @doc """
  Returns the reflection loss for a wall, preferring an explicit `attenuation_db`.

  The override only takes effect when it is finite and non-negative. A
  negative or non-finite override would amplify the signal (or poison the
  float32 packing), so it is ignored in favour of the material's loss.
  """
  @spec reflection_loss_db(map()) :: float()
  def reflection_loss_db(%{attenuation_db: db} = wall) when is_number(db) do
    if Physics.finite?(db) and db >= 0.0, do: db, else: for_wall(wall).reflection_loss_db
  end

  def reflection_loss_db(wall), do: for_wall(wall).reflection_loss_db

  @doc """
  Returns the transmission loss for a wall's material at `freq_hz`.

  The catalogue loss is anchored to the 2.4 GHz reference catalogue values.
  For frequencies above the reference, a per-material slope in dB per
  decade above 2.4 GHz is added (ITU-inspired, see
  `@transmission_freq_slope_db_per_decade`), capped at 80 dB. Metal is
  frequency-flat.

  A `nil`, non-finite, non-positive, or at-or-below-reference frequency
  returns the catalogue loss unchanged, as does `:metal` at any
  frequency, so existing 2.4 GHz behaviour is preserved exactly.
  """
  @spec transmission_loss_db(map(), number() | nil) :: float()
  def transmission_loss_db(wall, freq_hz) do
    mat = for_wall(wall)

    if freq_hz == nil or not is_number(freq_hz) or not Physics.finite?(freq_hz) or
         freq_hz <= 0 or freq_hz <= @reference_freq_hz or mat.id == :metal do
      mat.transmission_loss_db
    else
      slope = Map.get(@transmission_freq_slope_db_per_decade, mat.id, 0.0)

      min(
        mat.transmission_loss_db + slope * :math.log10(freq_hz / @reference_freq_hz),
        @max_transmission_loss_db
      )
    end
  end

  @doc "Returns the transmission loss for a wall's material."
  @spec transmission_loss_db(map()) :: float()
  def transmission_loss_db(wall), do: transmission_loss_db(wall, @reference_freq_hz)

  @doc "Returns the diffraction loss for a wall's material."
  @spec diffraction_loss_db(map()) :: float()
  def diffraction_loss_db(wall), do: for_wall(wall).diffraction_loss_db

  @doc "Returns a JSON-friendly material map."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = material) do
    %{
      id: Atom.to_string(material.id),
      name: material.name,
      reflection_loss_db: material.reflection_loss_db,
      transmission_loss_db: material.transmission_loss_db,
      diffraction_loss_db: material.diffraction_loss_db
    }
  end

  @doc """
  Returns a material by atom or string id, or `nil` when the id is not in the
  catalogue. Unlike `get/1` there is no concrete fallback, so callers can
  reject unknown ids (the editing panel, #35).
  """
  @spec fetch(id() | nil) :: t() | nil
  def fetch(id) when is_atom(id) do
    @catalogue
    |> Enum.find(&(elem(&1, 0) == id))
    |> material_struct()
  end

  def fetch(id) when is_binary(id) do
    @catalogue
    |> Enum.find(&(Atom.to_string(elem(&1, 0)) == id))
    |> material_struct()
  end

  def fetch(_id), do: nil

  defp material_struct(nil), do: nil
  defp material_struct(entry), do: to_struct(entry)

  defp to_struct({id, name, reflection, transmission, diffraction}) do
    %__MODULE__{
      id: id,
      name: name,
      reflection_loss_db: reflection,
      transmission_loss_db: transmission,
      diffraction_loss_db: diffraction
    }
  end
end
