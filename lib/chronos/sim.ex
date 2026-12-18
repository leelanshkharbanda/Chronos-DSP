defmodule Chronos.Sim do
  alias Chronos.Channel
  alias Chronos.Channel.{PathProvenance, Physics}
  alias Chronos.Packing
  alias Chronos.SampleRate
  alias Chronos.World

  @doc """
  Renders one complex block per receiver.

  Options: `:sample_rate` (default `48_000.0`; finite and in
  `Chronos.SampleRate.range/0`, 1 kHz to 100 MHz), `:noise_power` (default
  `0.0`), `:seed` (default `1`), and the channel opts forwarded to
  `Channel.paths_for_rx!/3` — including `:tx_power` (integer `0..30` dBm,
  default `10`), which scales the packed path gains before they reach the NIF
  or the reference renderer. Invalid sample rates and channel opts raise
  `ArgumentError` uniformly.

  `paths_by_rx` optionally supplies already-computed paths keyed by receiver
  id; a receiver missing from the map is computed as usual. The `:link_budget`
  channel opt defaults to `:absolute`; pass `:link_budget: :normalized` for
  the historical normalized amplitude. Callers that need the same paths
  for measurements pass them in instead of recomputing them.
  """
  @spec render(World.t(), binary(), keyword(), %{optional(term()) => list(Channel.Path.t())}) ::
          map()
  def render(%World{} = world, tx_block, opts \\ [], paths_by_rx \\ %{}) do
    world
    |> render_with_engine(tx_block, opts, paths_by_rx)
    |> Map.new(fn {receiver, {block, _engine}} -> {receiver, block} end)
  end

  @doc "Like `render/4`, but each receiver's value also includes the engine that rendered it."
  @spec render_with_engine(World.t(), binary(), keyword(), %{
          optional(term()) => list(Channel.Path.t())
        }) ::
          %{optional(term()) => {binary(), :native | :reference}}
  def render_with_engine(%World{} = world, tx_block, opts, paths_by_rx) do
    opts = Keyword.put_new(opts, :link_budget, :absolute)
    receivers = world |> World.nodes_by_type(:rx) |> Enum.map(& &1.id)

    render_receivers(receivers, tx_block, opts, fn receiver ->
      Map.get_lazy(paths_by_rx, receiver, fn -> Channel.paths_for_rx!(world, receiver, opts) end)
    end)
    |> Map.new(fn {receiver, {block, engine, _packed}} -> {receiver, {block, engine}} end)
  end

  @doc false
  def render_selected(receiver, tx_block, opts, selection) do
    opts = Keyword.put_new(opts, :link_budget, :absolute)

    %{^receiver => {block, engine, packed}} =
      render_receivers([receiver], tx_block, opts, fn ^receiver -> selection.paths end)

    {block, engine, PathProvenance.rendered(receiver, selection, packed)}
  end

  defp render_receivers(receivers, tx_block, opts, paths_for_receiver) do
    sample_rate =
      opts
      |> Keyword.get(:sample_rate, SampleRate.default())
      |> SampleRate.validate!()

    # In :absolute mode the injected noise is the readout's thermal floor in
    # the sample linear domain; otherwise the raw legacy :noise_power scalar.
    noise_power = Physics.render_noise_power(opts)
    seed = Keyword.get(opts, :seed, Chronos.RunState.Options.default_seed())

    :telemetry.span(
      [:chronos, :sim, :render],
      %{receiver_count: length(receivers), sample_rate: sample_rate, seed: seed},
      fn ->
        result =
          receivers
          |> Map.new(fn receiver ->
            paths = paths_for_receiver.(receiver)

            # Pack the readout-aligned amplitude: in :absolute mode this bakes
            # the receiver cable loss (and global-gain normalization) into the
            # gain so the rendered samples match Physics.path_power_dbm/2.
            paths_bin =
              paths
              |> Enum.map(fn path ->
                path
                |> Map.from_struct()
                |> Map.update!(:gain, &Physics.render_path_gain(&1, opts))
              end)
              |> Packing.pack_paths()

            {block, engine} =
              Chronos.DSP.render_rx_block_with_engine(
                tx_block,
                paths_bin,
                sample_rate,
                noise_power,
                seed
              )

            {receiver, {block, engine, paths_bin}}
          end)

        {result,
         %{
           receiver_count: length(receivers),
           sample_rate: sample_rate,
           seed: seed,
           noise_power: noise_power
         }}
      end
    )
  end
end
