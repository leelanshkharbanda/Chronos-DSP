defmodule Chronos.Desktop.Session do
  @moduledoc false
  use GenServer

  @lifetime 45
  @salt "chronos-desktop-open"
  @key "desktop_instance"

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
         true <- GenServer.call(__MODULE__, {:redeem, nonce}) do
      {:ok, instance}
    else
      _ -> :error
    end
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:redeem, nonce}, _, state) do
    now = System.monotonic_time(:second)
    recent = Map.filter(state, fn {_, seen} -> seen >= now - @lifetime end)

    if Map.has_key?(recent, nonce) do
      {:reply, false, recent}
    else
      {:reply, true, Map.put(recent, nonce, now)}
    end
  end
end
