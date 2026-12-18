defmodule ChronosWeb.DesktopAccess do
  @moduledoc false
  import Plug.Conn

  alias Chronos.Desktop
  alias Chronos.Desktop.Session

  @bootstrap """
  <!doctype html>
  <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Chronos Studio</title>
    <h1>Chronos Studio</h1>
    <p id="desktop-status">Opening the private studio…</p>
    <noscript>Enable JavaScript and launch Chronos Studio again.</noscript>
    <script src="/assets/js/desktop_bootstrap.js" defer></script>
  </html>
  """

  def init(opts), do: opts

  def call(conn, _opts) do
    if Session.enabled?() do
      config = Session.config()

      if conn.host == "127.0.0.1" and conn.port == config.port and
           conn.remote_ip == {127, 0, 0, 1} do
        authorize(conn, config)
      else
        reply(conn, 403, "Use the local address opened by Chronos Studio.")
      end
    else
      conn
    end
  end

  def allow_live?(connect_info) do
    not Session.enabled?() or
      (match?(%{peer_data: %{address: {127, 0, 0, 1}}}, connect_info) and
         Session.verified?(connect_info[:session]))
  end

  defp authorize(%{method: "GET", path_info: ["desktop", "instance", nonce]} = conn, config) do
    # The probe exposes neither application data nor a usable browser grant.
    if byte_size(nonce) == 22 and Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, nonce) and
         Chronos.DSP.nif_loaded?() do
      reply(
        conn,
        200,
        config.instance <>
          "." <> Session.proof(config.secret, nonce, config.instance, config.port)
      )
    else
      reply(conn, 404, "")
    end
  end

  defp authorize(%{method: "GET", path_info: ["desktop"]} = conn, _config) do
    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"
    )
    |> reply(200, @bootstrap)
  end

  defp authorize(%{method: "POST", path_info: ["desktop", "session"]} = conn, config) do
    with true <- same_origin?(conn, config.port),
         ["text/plain"] <- get_req_header(conn, "content-type"),
         {:ok, token, conn} <- read_body(conn, length: 512, read_length: 512, read_timeout: 1_000),
         true <- byte_size(token) in 1..512,
         {:ok, instance} <- Session.redeem(token) do
      conn
      |> fetch_session()
      |> configure_session(renew: true)
      |> put_session(Session.key(), instance)
      |> reply(204, "")
    else
      _ -> reply(conn, 403, "Launch Chronos Studio again to open a private session.")
    end
  end

  defp authorize(%{method: method, path_info: [scope | _]} = conn, _config)
       when method in ["GET", "HEAD"] and scope in ["assets", "favicon.svg", "phoenix", "live"],
       do: conn

  defp authorize(conn, config) do
    conn = fetch_session(conn)

    if Session.verified?(get_session(conn)) and
         (conn.method in ["GET", "HEAD"] or same_origin?(conn, config.port)) do
      put_resp_header(conn, "cache-control", "no-store")
    else
      reply(conn, 403, "Launch Chronos Studio to open a private session.")
    end
  end

  defp same_origin?(conn, port), do: get_req_header(conn, "origin") == [Desktop.origin(port)]

  defp reply(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(status, body)
    |> halt()
  end
end
