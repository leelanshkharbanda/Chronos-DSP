defmodule Chronos.DSP do
  @moduledoc """
  Native DSP entry point with a controlled Elixir fallback.

  The Rust NIF is required in production (`:require_nif`) and optional in
  development/test. When the artifact is missing or cannot be loaded outside
  production, rendering falls back to `Chronos.DSP.Reference` and logs a single
  warning.
  """

  require Logger

  alias Chronos.DSP.Native
  alias Chronos.DSP.Reference
  alias Chronos.SampleRate

  @missing_nif_warning_key {__MODULE__, :missing_nif_warning_emitted}

  @doc "Version metadata for the actual engine that rendered a block."
  def provenance(nil), do: nil

  def provenance(engine) when engine in [:native, :reference, "native", "reference"] do
    engine = to_string(engine)
    version = if engine == "native", do: "0.1.0", else: "reference-dsp-1"
    app_version = Application.spec(:chronos, :vsn) |> to_string()
    %{"app_version" => app_version, "engine" => engine, "engine_version" => version}
  end

  @doc """
  Returns true when the native NIF is loadable.

  Tests can force a deterministic answer with the `:nif_loaded_override`
  application environment value.
  """
  @spec nif_loaded?() :: boolean()
  def nif_loaded? do
    case Application.get_env(:chronos, :nif_loaded_override) do
      value when is_boolean(value) ->
        value

      _ ->
        if nif_artifact_present?() do
          try do
            Native.nif_loaded()
          rescue
            e ->
              if nif_unavailable_error?(e) do
                false
              else
                reraise e, __STACKTRACE__
              end
          end
        else
          false
        end
    end
  end

  @doc """
  Renders a complex baseband block for one receiver.

  `sample_rate` is validated against `Chronos.SampleRate.range/0` (1 kHz to
  100 MHz) before dispatch, so the NIF and the reference reject invalid rates
  with the same `ArgumentError`. Falls back to the reference implementation
  when allowed; raises when the NIF is required but unavailable.
  """
  @spec render_rx_block(binary(), binary(), float(), float(), non_neg_integer()) :: binary()
  def render_rx_block(tx_block, paths_block, sample_rate, noise_power, seed) do
    {block, _engine} =
      render_rx_block_with_engine(tx_block, paths_block, sample_rate, noise_power, seed)

    block
  end

  @doc "Renders a block and identifies the engine that produced it, after any fallback."
  @spec render_rx_block_with_engine(binary(), binary(), float(), float(), non_neg_integer()) ::
          {binary(), :native | :reference}
  def render_rx_block_with_engine(tx_block, paths_block, sample_rate, noise_power, seed) do
    sample_rate = SampleRate.validate!(sample_rate)

    if nif_loaded?() do
      try do
        {Native.render_rx_block(tx_block, paths_block, sample_rate, noise_power, seed), :native}
      rescue
        e ->
          if nif_unavailable_error?(e) do
            handle_missing_nif(tx_block, paths_block, sample_rate, noise_power, seed, e)
          else
            reraise e, __STACKTRACE__
          end
      end
    else
      handle_missing_nif(tx_block, paths_block, sample_rate, noise_power, seed, nil)
    end
  end

  defp handle_missing_nif(tx_block, paths_block, sample_rate, noise_power, seed, error) do
    if Application.get_env(:chronos, :require_nif, false) do
      raise RuntimeError,
            "Chronos DSP NIF is required in this environment. Build native/chronos_dsp before starting."
    else
      warn_missing_nif_once(error)

      {Reference.render_rx_block(tx_block, paths_block, sample_rate, noise_power, seed),
       :reference}
    end
  end

  defp nif_artifact_present? do
    case Application.get_env(:chronos, :nif_artifact_path) do
      path when is_binary(path) ->
        artifact_magic?(path)

      _ ->
        case :code.priv_dir(:chronos) do
          priv_dir when is_list(priv_dir) ->
            priv_dir
            |> to_string()
            |> nif_artifact_candidates()
            |> Enum.any?(&artifact_magic?/1)

          _ ->
            false
        end
    end
  end

  # Rustler's mix compiler copies the platform artifact to `chronos_dsp.so` in
  # most setups, but some toolchains keep the `lib` prefix. Accept every common
  # name as well as the extension-less path.
  defp nif_artifact_candidates(priv_dir) do
    native_dir = Path.join(priv_dir, "native")

    for base <- ["chronos_dsp", "libchronos_dsp"],
        suffix <- ["", ".so", ".dylib", ".dll"] do
      Path.join(native_dir, base <> suffix)
    end
  end

  # Internal seam: a pure predicate used by the artifact availability check.
  # Exposed only so the magic table can be tested without a loadable NIF.
  @doc false
  @spec artifact_magic?(String.t()) :: boolean()
  def artifact_magic?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 4)) do
      {:ok, <<0x7F, "ELF">>} -> true
      # Mach-O 32-bit LE, 64-bit LE, 32-bit BE, 64-bit BE.
      {:ok, <<0xCE, 0xFA, 0xED, 0xFE>>} -> true
      {:ok, <<0xCF, 0xFA, 0xED, 0xFE>>} -> true
      {:ok, <<0xFE, 0xED, 0xFA, 0xCE>>} -> true
      {:ok, <<0xFE, 0xED, 0xFA, 0xCF>>} -> true
      # Universal (fat) binaries, both byte orders.
      {:ok, <<0xCA, 0xFE, 0xBA, 0xBE>>} -> true
      {:ok, <<0xBE, 0xBA, 0xFE, 0xCA>>} -> true
      {:ok, <<"MZ", _::binary>>} -> true
      _ -> false
    end
  end

  defp nif_unavailable_error?(%ErlangError{original: :nif_not_loaded}), do: true
  defp nif_unavailable_error?(%UndefinedFunctionError{module: Native}), do: true
  defp nif_unavailable_error?(_error), do: false

  defp warn_missing_nif_once(error) do
    case :persistent_term.get(@missing_nif_warning_key, false) do
      true ->
        :ok

      false ->
        detail = if error, do: " (#{Exception.message(error)})", else: ""
        Logger.warning("Chronos DSP NIF unavailable#{detail}; using Elixir reference")
        :persistent_term.put(@missing_nif_warning_key, true)
    end
  end
end
