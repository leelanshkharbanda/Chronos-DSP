defmodule Chronos.Desktop.Session do
  @moduledoc false
  use GenServer

  @lifetime 45
  @salt "chronos-desktop-open"
  @key "desktop_instance"
  @redemptions {__MODULE__, :redemptions}

  def enabled?, do: is_map(Application.get_env(:chronos, :desktop))
  def config, do: Application.fetch_env!(:chronos, :desktop)

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def nonce, do: :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

  def proof(secret, nonce, instance, port) do
    :crypto.mac(:hmac, :sha256, secret, [
      "chronos-desktop-instance:",
      Integer.to_string(port),
      ":",
      nonce,
      instance
    ])
    |> Base.url_encode64(padding: false)
  end

  def issue(secret, instance), do: Phoenix.Token.sign(secret, @salt, {instance, nonce()})

  def verified?(session) when is_map(session), do: session[@key] == config().instance
  def verified?(_), do: false

  def key, do: @key

  def redeem(token) do
    %{secret: secret, instance: instance} = config()

    with {:ok, {^instance, nonce}} <-
           Phoenix.Token.verify(secret, @salt, token, max_age: @lifetime),
         true <- redeem_once(instance, nonce) do
      {:ok, instance}
    else
      _ -> :error
    end
  end

  defp redeem_once(instance, nonce) do
    GenServer.call(__MODULE__, {:redeem, instance, nonce})
  catch
    :exit, _ -> false
  end

  @impl true
  def init(_state) do
    instance = config().instance

    redeemed =
      case :persistent_term.get(@redemptions, nil) do
        {^instance, retained} -> retained
        _ -> %{}
      end

    {:ok, %{instance: instance, redeemed: keep_recent(redeemed)}}
  end

  @impl true
  def handle_call(
        {:redeem, instance, nonce},
        _,
        %{instance: instance, redeemed: redeemed} = state
      ) do
    recent = keep_recent(redeemed)

    if Map.has_key?(recent, nonce) do
      {:reply, false, %{state | redeemed: recent}}
    else
      used = Map.put(recent, nonce, System.monotonic_time(:second))
      # Retain redemptions for this VM instance even if this worker restarts.
      # Record before replying so a lost response cannot undo consumption.
      :persistent_term.put(@redemptions, {instance, used})
      {:reply, true, %{state | redeemed: used}}
    end
  end

  def handle_call({:redeem, _old_instance, _nonce}, _, state), do: {:reply, false, state}

  defp keep_recent(redeemed) do
    cutoff = System.monotonic_time(:second) - @lifetime
    Map.filter(redeemed, fn {_, seen} -> seen >= cutoff end)
  end
end
