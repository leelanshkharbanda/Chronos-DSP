defmodule Chronos.Desktop do
  @moduledoc false

  alias Chronos.Desktop.{PrivateState, Session}
  alias ChronosWeb.Endpoint

  @ip {127, 0, 0, 1}
  @default_port 41763
  @listener_error "Cannot verify the private loopback listener."

  def main(args) do
    code =
      case parse_args(args) do
        {:ok, opts} -> launch(opts)
        :help -> IO.puts(usage())
        :error -> error("Use chronos-studio --help for supported options.", 2)
      end

    System.stop(if(code == :ok, do: 0, else: code))
  end

  defp usage do
    """
    Usage: chronos-studio [--port PORT] [--no-browser | --check]
      Starts the private, local studio and opens the default browser.
      Keep this process open; press Ctrl-C to shut down.
      --no-browser  Start without opening a browser.
      --check       Verify the native engine and local listener, then exit.
      Ports: 1..65535 (default #{@default_port}); 0 requests a free port with --check only.
    """
  end

  defp parse_args(["--help"]), do: :help

  defp parse_args(args) do
    case OptionParser.parse(args, strict: [port: :integer, no_browser: :boolean, check: :boolean]) do
      {opts, [], []} ->
        port = Keyword.get(opts, :port, @default_port)
        mode = if opts[:check], do: :check, else: if(opts[:no_browser], do: :serve, else: :open)

        valid_port? = port in 1..65_535 or (port == 0 and mode == :check)

        if valid_port? and not (opts[:no_browser] == true and opts[:check] == true),
          do: {:ok, %{port: port, mode: mode}},
          else: :error

      _ ->
        :error
    end
  end

  defp launch(opts) do
    with {:ok, _} <- Application.ensure_all_started(:plug_crypto),
         {:ok, secret, scenes, projects} <- PrivateState.open() do
      if opts.port == 0 do
        start(opts, secret, scenes, projects)
      else
        case probe(opts.port, secret) do
          {:ok, id} -> ready(opts, secret, id, :existing)
          :closed -> start(opts, secret, scenes, projects)
          failure -> probe_failure(failure, opts.port)
        end
      end
    else
      {:error, :private_state} ->
        error(
          "Cannot read or create private studio data. Check that the studio data directory is writable and accessible only to your user.",
          1
        )

      {:error, _} ->
        error(
          "The bundled crypto runtime did not start. Reinstall the release for your system.",
          1
        )
    end
  end

  defp start(opts, secret, scenes, projects) do
    if not Node.alive?() and native_ready?() do
      id = Session.nonce()
      configure(opts.port, secret, id, scenes, projects)

      case Application.ensure_all_started(:chronos) do
        {:ok, apps} when opts.port == 0 ->
          if :chronos in apps, do: verify_ephemeral_listener(), else: error(@listener_error, 1)

        {:ok, _apps} ->
          case Endpoint.server_info(:http) do
            {:ok, {@ip, port}} when port == opts.port -> ready(opts, secret, id, :new)
            _ -> stop_with_error(@listener_error)
          end

        {:error, _} when opts.port == 0 ->
          error(@listener_error, 1)

        {:error, _} ->
          # Another launcher may have won the bind race since the first probe.
          case probe(opts.port, secret) do
            {:ok, id} ->
              ready(opts, secret, id, :existing)

            :closed ->
              error("The studio did not start. Check the release and try another local port.", 1)

            failure ->
              probe_failure(failure, opts.port)
          end
      end
    else
      error(
        "The private runtime or native DSP did not start. Use a complete release for your OS and processor.",
        1
      )
    end
  end

  defp verify_ephemeral_listener do
    with {:ok, {@ip, port}} when port in 1..65_535 <- Endpoint.server_info(:http),
         {:ok, socket} <- :gen_tcp.connect(@ip, port, [:binary, active: false], 2_000),
         :ok <- :gen_tcp.close(socket),
         :ok <- Application.stop(:chronos) do
      check_receipt(port, :new)
    else
      _ -> stop_with_error(@listener_error)
    end
  end

  defp native_ready? do
    with true <- Chronos.DSP.nif_loaded?(),
         tx <- Chronos.Packing.pack_complex([{1.0, 0.0}]),
         paths <-
           Chronos.Packing.pack_paths([%{delay_s: 0.0, gain: 1.0, doppler_hz: 0.0, phase: 0.0}]),
         {samples, :native} <-
           Chronos.DSP.render_rx_block_with_engine(tx, paths, 48_000.0, 0.0, 1) do
      Chronos.Packing.unpack_complex!(samples) == [{1.0, 0.0}]
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp configure(port, secret, id, scenes, projects) do
    Application.put_env(:chronos, :desktop, %{
      secret: secret,
      instance: id,
      # Check-only ephemeral listeners never authorize an HTTP port or issue a browser grant.
      port: if(port == 0, do: nil, else: port),
      project_root: projects
    })

    Application.put_env(:chronos, :require_nif, true)
    Application.put_env(:chronos, :scene_dir, scenes)
    Application.put_env(:chronos, :client_ip, [])

    opts = Application.fetch_env!(:chronos, Endpoint)
    http = Keyword.merge(Keyword.fetch!(opts, :http), ip: @ip, port: port)

    # macOS can reject sendfile for a permitted loopback connection inside a
    # network sandbox. Serve the same bytes through Cowboy's stream fallback.
    http =
      if :os.type() == {:unix, :darwin} do
        Keyword.update(
          http,
          :protocol_options,
          [sendfile: false],
          &Keyword.put(&1, :sendfile, false)
        )
      else
        http
      end

    Application.put_env(
      :chronos,
      Endpoint,
      Keyword.merge(opts,
        server: true,
        http: http,
        url: [host: "127.0.0.1", port: port, scheme: "http"],
        check_origin: if(port == 0, do: [], else: [origin(port)]),
        force_ssl: false,
        secret_key_base: secret,
        live_view: [signing_salt: "chronos-desktop-live"],
        session_options: [
          store: :cookie,
          key: "_chronos_desktop_key",
          signing_salt: "chronos-desktop-cookie",
          encryption_salt: "chronos-desktop-session",
          same_site: "Strict",
          http_only: true
        ]
      )
    )
  end

  def origin(port), do: "http://127.0.0.1:#{port}"

  defp ready(%{mode: :check, port: port}, _secret, _id, owner) do
    if owner == :new, do: Application.stop(:chronos)
    check_receipt(port, owner)
  end

  defp ready(%{mode: :serve, port: port}, _secret, _id, owner) do
    announce(port, owner)
  end

  defp ready(%{mode: :open, port: port}, secret, id, owner) do
    case open_browser("#{origin(port)}/desktop##{Session.issue(secret, id)}") do
      :ok ->
        announce(port, owner)

      :error when owner == :new ->
        stop_with_error(
          "Cannot open your default browser. Check the system browser setting or use --check."
        )

      :error ->
        error(
          "Cannot open your default browser. Check the system browser setting, then launch Chronos Studio again.",
          1
        )
    end
  end

  defp check_receipt(port, owner) do
    IO.puts("Chronos Studio: native DSP ready on #{origin(port)} (#{owner}).")
  end

  defp announce(port, :existing) do
    IO.puts("Chronos Studio is already running on #{origin(port)}.")
  end

  defp announce(port, :new) do
    ref = Process.monitor(Process.whereis(Chronos.Supervisor))
    IO.puts("Chronos Studio ready on #{origin(port)} (native DSP). Press Ctrl-C to stop.")

    await_shutdown(ref, System.get_env("CHRONOS_DESKTOP_STOP_FILE"))
  end

  defp await_shutdown(ref, stop_file) do
    receive do
      {:DOWN, ^ref, :process, _, :shutdown} ->
        :ok

      {:DOWN, ^ref, :process, _, _} ->
        error("The studio stopped unexpectedly. Launch it again to restart.", 1)
    after
      250 ->
        if is_binary(stop_file) and match?({:win32, _}, :os.type()) and File.regular?(stop_file) do
          Application.stop(:chronos)
        else
          await_shutdown(ref, stop_file)
        end
    end
  end

  defp open_browser(url) do
    case :os.type() do
      {:win32, _} ->
        case Chronos.Desktop.Windows.run("open-browser", [url]) do
          {:ok, _} -> :ok
          :error -> :error
        end

      _ ->
        open_unix_browser(url)
    end
  end

  defp open_unix_browser(url) do
    executable =
      System.get_env("CHRONOS_DESKTOP_BROWSER") ||
        case :os.type() do
          {:unix, :darwin} -> "/usr/bin/open"
          {:unix, :linux} -> System.find_executable("xdg-open")
          _ -> nil
        end

    if executable && Path.type(executable) == :absolute do
      case System.cmd(executable, [url], stderr_to_stdout: true) do
        {_, 0} -> :ok
        _ -> :error
      end
    else
      :error
    end
  rescue
    _ -> :error
  end

  defp probe(port, secret) do
    nonce = Session.nonce()

    # Windows can take longer to deliver an explicit refusal on a closed loopback port.
    connect_timeout = if match?({:win32, _}, :os.type()), do: 2_000, else: 300

    case :gen_tcp.connect(@ip, port, [:binary, active: false], connect_timeout) do
      {:ok, socket} ->
        try do
          with :ok <-
                 :gen_tcp.send(
                   socket,
                   "GET /desktop/instance/#{nonce} HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nConnection: close\r\n\r\n"
                 ),
               {:ok, "HTTP/1.1 200 " <> _ = response} <-
                 receive_probe(socket, "", System.monotonic_time(:millisecond) + 1_000),
               [_, <<id::binary-size(22), ".", proof::binary-size(43)>>] <-
                 :binary.split(response, "\r\n\r\n"),
               true <- Plug.Crypto.secure_compare(proof, Session.proof(secret, nonce, id, port)) do
            {:ok, id}
          else
            _ -> :unverified
          end
        after
          :gen_tcp.close(socket)
        end

      {:error, :econnrefused} ->
        :closed

      {:error, reason} ->
        {:connect_failed, connect_failure(reason)}
    end
  end

  defp connect_failure(reason) when reason in [:timeout, :etimedout], do: :timeout
  defp connect_failure(reason) when reason in [:eacces, :eperm], do: :access_denied
  defp connect_failure(:eaddrnotavail), do: :address_unavailable
  defp connect_failure(_), do: :other

  defp receive_probe(socket, response, deadline) when byte_size(response) < 4_096 do
    case :gen_tcp.recv(socket, 0, max(0, deadline - System.monotonic_time(:millisecond))) do
      {:ok, bytes} -> receive_probe(socket, response <> bytes, deadline)
      {:error, :closed} -> {:ok, response}
      _ -> :error
    end
  end

  defp receive_probe(_socket, _response, _deadline), do: :error

  defp probe_failure(:unverified, port), do: occupied(port)

  defp probe_failure({:connect_failed, reason}, _port) do
    message =
      case reason do
        :timeout -> "The local studio connection check timed out."
        :access_denied -> "The system denied the local studio connection."
        :address_unavailable -> "The local studio address is unavailable."
        :other -> "Cannot check the local studio connection."
      end

    error(message <> " No browser was opened.", 1)
  end

  defp occupied(port),
    do:
      error(
        "Port #{port} is in use by an unverified process. No browser was opened. Retry with --port and a free local port.",
        1
      )

  defp stop_with_error(message) do
    Application.stop(:chronos)
    error(message, 1)
  end

  defp error(message, code) do
    IO.puts(:stderr, "chronos-studio: #{message}")
    code
  end
end
