defmodule Chronos.RunState.Options do
  @moduledoc false

  alias Chronos.Scenario
  alias Chronos.Channel.Physics

  @max_tick 100_000
  @default_noise_power 0.01

  @common_fields ~w(scenario seed tx_power link_budget tx_gain_dbi rx_gain_dbi sample_rate noise_power noise_figure_db bandwidth_hz cable_loss_db delay_scale)
  @all_fields @common_fields ++
                ~w(tick carrier_freq_hz modulation channel_model diffraction_model max_bounces)
  @integers ~w(tick seed tx_power carrier_freq_hz max_bounces)
  @floats ~w(tx_gain_dbi rx_gain_dbi sample_rate noise_power noise_figure_db bandwidth_hz cable_loss_db delay_scale)

  @units %{
    tick: "tick",
    seed: "integer",
    tx_power: "dBm",
    tx_gain_dbi: "dBi",
    rx_gain_dbi: "dBi",
    sample_rate: "Hz",
    carrier_freq_hz: "Hz",
    noise_power: "linear sample power",
    noise_figure_db: "dB",
    bandwidth_hz: "Hz",
    cable_loss_db: "dB",
    delay_scale: "ratio",
    max_bounces: "count"
  }

  def units, do: @units
  def max_tick, do: @max_tick

  def defaults do
    [
      scenario: Scenario.default_id(),
      tick: 0,
      seed: default_seed(),
      tx_power: default_tx_power(),
      link_budget: default_link_budget(),
      tx_gain_dbi: default_antenna_gain(),
      rx_gain_dbi: default_antenna_gain(),
      sample_rate: default_sample_rate(),
      carrier_freq_hz: default_carrier_freq(),
      noise_power: @default_noise_power,
      noise_figure_db: default_noise_figure_db(),
      bandwidth_hz: default_bandwidth_hz(),
      cable_loss_db: default_cable_loss_db(),
      modulation: default_modulation(),
      channel_model: default_channel_model(),
      delay_scale: default_delay_scale(),
      diffraction_model: default_diffraction_model(),
      max_bounces: default_max_bounces()
    ]
  end

  def decode_numbers(params) do
    Map.new(params, fn
      {key, value} when is_binary(value) and key in @integers ->
        {key, parse_scalar(value, &Integer.parse/1)}

      {key, value} when is_binary(value) and key in @floats ->
        {key, parse_scalar(value, &Float.parse/1)}

      entry ->
        entry
    end)
  end

  defp parse_scalar(value, parser) do
    case parser.(value) do
      {number, ""} -> number
      _other -> value
    end
  rescue
    ArgumentError -> value
  end

  def resolve(params, profile) do
    allowed = allowed_fields(profile)
    unknown = Map.keys(params) -- allowed

    if profile in [:studio, :portable] and unknown != [] do
      fields =
        unknown |> Enum.sort() |> Enum.take(5) |> Enum.map_join(", ", &String.slice(&1, 0, 80))

      suffix = if length(unknown) > 5, do: ", ...", else: ""
      {:error, "unknown settings: #{fields}#{suffix}"}
    else
      params = Map.take(params, allowed)

      with {:ok, scenario} <- validate_scenario(params, Scenario.default_id()),
           {:ok, sample_rate} <-
             validate_sample_rate(Map.get(params, "sample_rate", default_sample_rate())),
           {:ok, channel_model} <- resolve_channel_model(params, scenario),
           {:ok, delay_scale} <- resolve_delay_scale(params, scenario, channel_model, profile) do
        initial =
          defaults()
          |> Map.new()
          |> Map.merge(%{
            scenario: scenario,
            sample_rate: sample_rate,
            channel_model: channel_model,
            delay_scale: delay_scale
          })
          |> compatibility_defaults(profile)

        with {:ok, settings} <- apply_fields(params, initial, profile) do
          apply_model_constraints(settings, initial, profile)
        end
      end
    end
  end

  def inactive_model_fields(:geometric), do: [:delay_scale]
  def inactive_model_fields({:statistical, _profile}), do: [:diffraction_model, :max_bounces]

  defp apply_model_constraints(settings, defaults, :studio) do
    inactive = inactive_model_fields(settings.channel_model)

    case Enum.find(inactive, &(Map.fetch!(settings, &1) != Map.fetch!(defaults, &1))) do
      nil ->
        {:ok, settings}

      field ->
        {:error,
         "#{field} is inactive for statistical channel_model; omit it or use #{defaults[field]}"}
    end
  end

  defp apply_model_constraints(settings, defaults, :legacy_url) do
    # A legacy studio URL still resolves to the same frame; retain only the
    # canonical inactive defaults when turning it into a new settings record.
    inactive = inactive_model_fields(settings.channel_model)
    {:ok, Map.merge(settings, Map.take(defaults, inactive))}
  end

  defp apply_model_constraints(settings, _defaults, _profile), do: {:ok, settings}

  def allowed_fields(profile) when profile in [:studio, :portable], do: @all_fields
  def allowed_fields(:legacy_json), do: @common_fields ++ ["modulation"]
  def allowed_fields(:legacy_csv), do: @common_fields

  def allowed_fields(:legacy_stream),
    do: @common_fields ++ ~w(channel_model diffraction_model max_bounces)

  def allowed_fields(:legacy_url), do: @all_fields -- ~w(tick)

  defp compatibility_defaults(opts, :legacy_json) do
    %{opts | noise_figure_db: Physics.default_noise_figure_db(), bandwidth_hz: opts.sample_rate}
  end

  defp compatibility_defaults(opts, :legacy_stream), do: %{opts | bandwidth_hz: opts.sample_rate}
  defp compatibility_defaults(opts, _profile), do: opts

  defp resolve_channel_model(params, scenario) do
    default =
      Keyword.get(Scenario.channel_opts(scenario), :channel_model, default_channel_model())

    validate_channel_model(Map.get(params, "channel_model", default))
  end

  defp resolve_delay_scale(params, scenario, model, profile) do
    case Map.fetch(params, "delay_scale") do
      :error ->
        {:ok, default_delay_scale()}

      {:ok, value} ->
        with {:ok, scale} <- validate_delay_scale(value) do
          case profile do
            :portable ->
              {:ok, scale}

            p when p in [:legacy_json, :legacy_csv, :legacy_stream] ->
              if scenario == "statistical_tdl",
                do: {:ok, scale},
                else: {:error, "delay_scale is only supported by the statistical_tdl scenario"}

            _ ->
              if model != :geometric or scale == default_delay_scale(),
                do: {:ok, scale},
                else: {:error, "delay_scale requires a statistical channel_model"}
          end
        end
    end
  end

  @validators [
    tick: :validate_tick,
    seed: :validate_seed_value,
    tx_power: :validate_tx_power,
    link_budget: :validate_link_budget,
    tx_gain_dbi: :validate_tx_gain,
    rx_gain_dbi: :validate_rx_gain,
    carrier_freq_hz: :validate_carrier_freq,
    noise_power: :validate_noise_power_value,
    noise_figure_db: :validate_noise_figure,
    bandwidth_hz: :validate_bandwidth,
    cable_loss_db: :validate_cable_loss,
    modulation: :validate_modulation,
    diffraction_model: :validate_diffraction_model,
    max_bounces: :validate_max_bounces
  ]

  defp apply_fields(params, initial, profile) do
    Enum.reduce_while(@validators, {:ok, initial}, fn {key, validator}, {:ok, opts} ->
      case Map.fetch(params, Atom.to_string(key)) do
        :error ->
          {:cont, {:ok, opts}}

        {:ok, value} ->
          case apply(__MODULE__, validator, [value]) do
            {:ok, canonical} -> {:cont, {:ok, Map.put(opts, key, canonical)}}
            {:error, reason} -> {:halt, {:error, field_error(key, reason, profile)}}
          end
      end
    end)
  end

  defp field_error(:seed, _reason, :legacy_csv),
    do: "invalid seed: expected an integer between 0 and #{max_seed()}"

  defp field_error(_key, reason, _profile), do: reason

  def validate_tick(tick) when is_integer(tick) and tick >= 0 and tick <= @max_tick,
    do: {:ok, tick}

  def validate_tick(_value), do: {:error, "tick must be an integer between 0 and #{@max_tick}"}

  def validate_seed_value(value), do: validate_seed(%{"seed" => value}, default_seed())

  def validate_noise_power_value(value),
    do: validate_noise_power(%{"noise_power" => value}, @default_noise_power)

  def channel_model_string(:geometric), do: "geometric"
  def channel_model_string({:statistical, profile}), do: "statistical:#{profile}"

  @max_seed 4_294_967_295

  @default_seed 1

  @spec default_seed() :: non_neg_integer()
  def default_seed, do: @default_seed

  @spec validate_scenario(map(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_scenario(params, default) do
    ids = Chronos.Scenario.ids()
    scenario = Map.get(params, "scenario", default)

    if scenario in ids,
      do: {:ok, scenario},
      else: {:error, "scenario must be one of: #{Enum.join(ids, ", ")}"}
  end

  @spec validate_seed(map(), non_neg_integer()) :: {:ok, non_neg_integer()} | {:error, String.t()}
  def validate_seed(params, default) do
    case Map.get(params, "seed", default) do
      seed when is_integer(seed) and seed >= 0 and seed <= @max_seed ->
        {:ok, seed}

      seed when is_integer(seed) and seed > @max_seed ->
        {:error, "seed must be between 0 and #{@max_seed}"}

      _other ->
        {:error, "seed must be a non-negative integer"}
    end
  end

  @spec validate_noise_power(map(), number()) :: {:ok, number()} | {:error, String.t()}
  def validate_noise_power(params, default) do
    case Map.get(params, "noise_power", default) do
      value when is_number(value) and value >= 0.0 and value <= 1.0 -> {:ok, value}
      _other -> {:error, "noise_power must be a number between 0.0 and 1.0"}
    end
  end

  @min_tx_power 0
  @max_tx_power 30

  @spec max_seed() :: pos_integer()
  def max_seed, do: @max_seed

  @spec default_tx_power() :: integer()
  def default_tx_power, do: Physics.tx_power_dbm([])

  @spec tx_power_range() :: {integer(), integer()}
  def tx_power_range, do: {@min_tx_power, @max_tx_power}

  @spec validate_tx_power(term()) :: {:ok, integer()} | {:error, String.t()}
  def validate_tx_power(value) do
    {minimum, maximum} = tx_power_range()

    if is_integer(value) and value >= minimum and value <= maximum do
      {:ok, value}
    else
      {:error, "tx_power must be an integer between #{minimum} and #{maximum}"}
    end
  end

  @spec carrier_freq_presets() :: [pos_integer()]
  def carrier_freq_presets, do: Chronos.Channel.Physics.carrier_freq_presets()

  @spec default_carrier_freq() :: pos_integer()
  def default_carrier_freq, do: Chronos.Channel.Physics.default_carrier_freq_hz()

  @spec validate_carrier_freq(term()) :: {:ok, pos_integer()} | {:error, String.t()}
  def validate_carrier_freq(value) do
    if Chronos.Channel.Physics.valid_carrier_freq_hz?(value) do
      {:ok, value}
    else
      {:error, "carrier_freq_hz must be one of 915 MHz, 2.4 GHz, 5.8 GHz, 28 GHz, or 60 GHz"}
    end
  end

  @spec sample_rate_range() :: {float(), float()}
  def sample_rate_range, do: Chronos.SampleRate.range()

  @spec default_sample_rate() :: float()
  def default_sample_rate, do: Chronos.SampleRate.default()

  @spec sample_rate_presets() :: [float()]
  def sample_rate_presets, do: Chronos.SampleRate.presets()

  @spec validate_sample_rate(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_sample_rate(value) do
    if Chronos.SampleRate.valid?(value) do
      {:ok, value * 1.0}
    else
      {:error, sample_rate_message()}
    end
  end

  defp sample_rate_message do
    {minimum, maximum} = sample_rate_range()

    "sample_rate must be a number between #{format_bound(minimum)} and #{format_bound(maximum)}"
  end

  @link_budget_modes Chronos.Channel.Physics.link_budget_modes()

  @spec link_budget_modes() :: [atom()]
  def link_budget_modes, do: @link_budget_modes

  @spec default_link_budget() :: :absolute
  def default_link_budget, do: :absolute

  @spec default_noise_figure_db() :: float()
  def default_noise_figure_db,
    do: 40.0

  @spec default_bandwidth_hz() :: float()
  def default_bandwidth_hz,
    do: 100_000_000.0

  @spec default_cable_loss_db() :: float()
  def default_cable_loss_db, do: Chronos.Channel.Physics.default_cable_loss_db()

  @spec validate_link_budget(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_link_budget(value) when value in @link_budget_modes, do: {:ok, value}

  def validate_link_budget(value) when is_binary(value) do
    case Enum.find(@link_budget_modes, &(Atom.to_string(&1) == value)) do
      nil -> {:error, link_budget_message()}
      mode -> {:ok, mode}
    end
  end

  def validate_link_budget(_value), do: {:error, link_budget_message()}

  defp link_budget_message do
    "link_budget must be one of: #{Enum.map_join(@link_budget_modes, ", ", &Atom.to_string/1)}"
  end

  @modulation_schemes [:auto, :bpsk, :qpsk, :qam16, :qam64]
  @default_modulation :qpsk

  @spec modulation_schemes() :: [atom()]
  def modulation_schemes, do: @modulation_schemes

  @spec default_modulation() :: :qpsk
  def default_modulation, do: @default_modulation

  @spec validate_modulation(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_modulation(value) when value in @modulation_schemes, do: {:ok, value}

  def validate_modulation(value) when is_binary(value) do
    case Enum.find(@modulation_schemes, &(Atom.to_string(&1) == value)) do
      nil -> {:error, modulation_message()}
      scheme -> {:ok, scheme}
    end
  end

  def validate_modulation(_value), do: {:error, modulation_message()}

  defp modulation_message do
    "modulation must be one of: #{Enum.map_join(@modulation_schemes, ", ", &Atom.to_string/1)}"
  end

  @spec antenna_gain_range() :: {float(), float()}
  def antenna_gain_range, do: Chronos.Channel.Physics.antenna_gain_range()

  @spec default_antenna_gain() :: float()
  def default_antenna_gain, do: Chronos.Channel.Physics.default_antenna_gain_dbi()

  @spec validate_tx_gain(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_tx_gain(value),
    do: validate_number_in_range(value, antenna_gain_range(), "tx_gain_dbi", "dBi")

  @spec validate_rx_gain(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_rx_gain(value),
    do: validate_number_in_range(value, antenna_gain_range(), "rx_gain_dbi", "dBi")

  @noise_figure_range Chronos.Channel.Physics.noise_figure_range()
  @bandwidth_range Chronos.Channel.Physics.bandwidth_range()
  @cable_loss_range Chronos.Channel.Physics.cable_loss_range()

  @spec noise_figure_range() :: {float(), float()}
  def noise_figure_range, do: @noise_figure_range

  @spec bandwidth_range() :: {float(), float()}
  def bandwidth_range, do: @bandwidth_range

  @spec cable_loss_range() :: {float(), float()}
  def cable_loss_range, do: @cable_loss_range

  @spec validate_noise_figure(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_noise_figure(value) do
    validate_number_in_range(value, @noise_figure_range, "noise_figure_db", "dB")
  end

  @spec validate_bandwidth(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_bandwidth(value) do
    validate_number_in_range(value, @bandwidth_range, "bandwidth_hz", "Hz")
  end

  @spec validate_cable_loss(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_cable_loss(value) do
    validate_number_in_range(value, @cable_loss_range, "cable_loss_db", "dB")
  end

  @diffraction_models [:knife_edge, :utd]

  @spec diffraction_models() :: [atom()]
  def diffraction_models, do: @diffraction_models

  @spec default_diffraction_model() :: :knife_edge
  def default_diffraction_model, do: Physics.diffraction_model([])

  @spec validate_diffraction_model(term()) :: {:ok, atom()} | {:error, String.t()}
  def validate_diffraction_model(value) when value in @diffraction_models, do: {:ok, value}

  def validate_diffraction_model(value) when is_binary(value) do
    case Enum.find(@diffraction_models, &(Atom.to_string(&1) == value)) do
      nil -> {:error, diffraction_model_message()}
      model -> {:ok, model}
    end
  end

  def validate_diffraction_model(_value), do: {:error, diffraction_model_message()}

  defp diffraction_model_message do
    "diffraction_model must be one of: #{Enum.map_join(@diffraction_models, ", ", &Atom.to_string/1)}"
  end

  @spec default_max_bounces() :: pos_integer()
  def default_max_bounces, do: 2

  @spec validate_max_bounces(term()) :: {:ok, pos_integer()} | {:error, String.t()}
  def validate_max_bounces(value) when is_integer(value) and value >= 1 and value <= 4,
    do: {:ok, value}

  def validate_max_bounces(_value),
    do: {:error, "max_bounces must be an integer between 1 and 4"}

  @spec channel_model_profiles() :: [atom()]
  def channel_model_profiles, do: Chronos.Channel.StatisticalTDL.profiles()

  @spec default_channel_model() :: :geometric
  def default_channel_model, do: Chronos.Channel.StatisticalTDL.channel_model([])

  @spec validate_channel_model(term()) ::
          {:ok, :geometric | {:statistical, atom()}} | {:error, String.t()}
  def validate_channel_model(:geometric), do: {:ok, :geometric}
  def validate_channel_model("geometric"), do: {:ok, :geometric}

  def validate_channel_model({:statistical, profile}) do
    if profile in channel_model_profiles() do
      {:ok, {:statistical, profile}}
    else
      {:error, channel_model_message()}
    end
  end

  def validate_channel_model(value) when is_binary(value) do
    case String.split(value, [":", "/"]) do
      ["statistical", profile] ->
        case Enum.find(channel_model_profiles(), &(Atom.to_string(&1) == profile)) do
          nil -> {:error, channel_model_message()}
          found -> {:ok, {:statistical, found}}
        end

      _other ->
        {:error, channel_model_message()}
    end
  end

  def validate_channel_model(_value), do: {:error, channel_model_message()}

  defp channel_model_message do
    profiles = Enum.map_join(channel_model_profiles(), ", ", &Atom.to_string/1)

    "channel_model must be \"geometric\" or \"statistical:<profile>\" (#{profiles})"
  end

  defp validate_number_in_range(value, {minimum, maximum}, key, unit) do
    if is_number(value) and Chronos.Channel.Physics.finite?(value) and
         value >= minimum and value <= maximum do
      canonical = if value == 0.0, do: 0.0, else: value * 1.0
      {:ok, canonical}
    else
      {:error,
       "#{key} must be a number between #{format_bound(minimum)} and #{format_bound(maximum)} #{unit}"}
    end
  end

  @spec delay_scale_range() :: {float(), float()}
  def delay_scale_range, do: Chronos.Channel.StatisticalTDL.delay_scale_range()

  @spec default_delay_scale() :: float()
  def default_delay_scale, do: Chronos.Channel.StatisticalTDL.default_delay_scale()

  @spec validate_delay_scale(term()) :: {:ok, float()} | {:error, String.t()}
  def validate_delay_scale(value) do
    if Chronos.Channel.StatisticalTDL.valid_delay_scale?(value) do
      {:ok, value * 1.0}
    else
      {minimum, maximum} = delay_scale_range()
      {:error, "delay_scale must be a number between #{inspect(minimum)} and #{inspect(maximum)}"}
    end
  end

  defp format_bound(value), do: :erlang.float_to_binary(value * 1.0, decimals: 1)
end
