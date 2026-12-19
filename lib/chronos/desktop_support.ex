defmodule Chronos.DesktopSupport do
  @moduledoc """
  Offline support tools for a bundled release. Does not start the Studio, read
  a project, or contact a distributor.
  """

  alias Chronos.DSP
  alias Chronos.DesktopSupport.Update

  # Intentionally empty until a distributor's public key is approved and
  # pinned in a separately reviewed release. Never read it from the candidate,
  # a command argument, the user's data directory, or the environment.
  @distributor_keys []

  @doc false
  def main(argv), do: enter(argv, target())

  @doc false
  # Used by the Windows launcher only after IsWow64Process2 acknowledges a
  # native AMD64 process on AMD64 Windows. No environment override.
  def main(argv, :verified_windows_amd64), do: enter(argv, {"windows", "x86_64"})

  defp enter(argv, platform) do
    :ok = :logger.set_primary_config(:level, :none)
    System.halt(run(argv, platform))
  end

  @doc false
  def run(argv), do: run(argv, target())

  defp run(["diagnostics"], platform), do: emit(diagnostics(platform))

  defp run(["diagnostics", "--output", _path], {"windows", _architecture}),
    do: failure(:private_save_unqualified, 4)

  defp run(["diagnostics", "--output", path], platform) do
    case write_new(path, Jason.encode!(diagnostics(platform)) <> "\n") do
      :ok ->
        emit(%{status: "diagnostics_saved"})

      {:error, :output_unconfirmed} ->
        emit(%{status: "unconfirmed", code: "output_unconfirmed"}, 4)

      {:error, _} ->
        failure(:output_not_written, 4)
    end
  end

  defp run(["verify-update", archive, manifest, signature], platform) do
    case Update.verify(archive, manifest, signature,
           trusted_keys: @distributor_keys,
           target: platform,
           installed: product_version()
         ) do
      {:ok, version} -> emit(%{status: "verified_only", version: version})
      {:error, code} -> failure(code, 3)
    end
  end

  defp run(_args, _platform), do: failure(:invalid_arguments, 2)

  @doc "Produces only the versioned support allowlist."
  def diagnostics, do: diagnostics(target())

  defp diagnostics({os, architecture}) do
    %{
      schema_version: 1,
      product: %{id: "chronos", version: product_version()},
      platform: %{os: os, architecture: architecture, kernel_major: kernel_major()},
      runtime: %{
        elixir: version(System.version()),
        otp: version(:erlang.system_info(:otp_release)),
        erts: version(:erlang.system_info(:version))
      },
      checks: %{native_dsp: if(DSP.nif_loaded?(), do: "loaded", else: "unavailable")}
    }
  end

  defp product_version do
    _ = Application.load(:chronos)
    version(Application.spec(:chronos, :vsn))
  end

  defp version(chars) when is_list(chars), do: chars |> to_string() |> version()

  defp version(text) when is_binary(text) and byte_size(text) <= 32 do
    if Regex.match?(~r/\A[0-9]+(?:\.[0-9]+){0,3}(?:[-+][0-9A-Za-z.-]+)?\z/, text),
      do: text,
      else: "unknown"
  end

  defp version(_), do: "unknown"

  defp target do
    os =
      case :os.type() do
        {:unix, :darwin} -> "macos"
        {:unix, :linux} -> "linux"
        {:win32, :nt} -> "windows"
        _ -> "unknown"
      end

    architecture =
      case :erlang.system_info(:system_architecture)
           |> to_string()
           |> String.split("-", parts: 2) do
        [arch | _] when arch in ["aarch64", "arm64"] -> "arm64"
        [arch | _] when arch in ["x86_64", "amd64"] -> "x86_64"
        _ -> "unknown"
      end

    {os, architecture}
  end

  defp kernel_major do
    case :os.version() do
      {major, _, _} when is_integer(major) and major in 1..999 -> major
      _ -> nil
    end
  end

  defp write_new(path, data) do
    with {:ok, file} <- File.open(path, [:write, :binary, :exclusive]) do
      try do
        with :ok <- restrict_unix_permissions(path),
             :ok <- :file.write(file, data),
             do: :file.sync(file)
      catch
        kind, reason ->
          _ = File.close(file)
          :erlang.raise(kind, reason, __STACKTRACE__)
      else
        result ->
          if {result, File.close(file)} == {:ok, :ok},
            do: :ok,
            else: {:error, :output_unconfirmed}
      end
    end
  end

  defp restrict_unix_permissions(path) do
    case :os.type() do
      {:unix, _} -> File.chmod(path, 0o600)
      _ -> :ok
    end
  end

  defp emit(data, status \\ 0) do
    IO.puts(Jason.encode!(data))
    status
  end

  defp failure(code, status), do: emit(%{status: "rejected", code: code}, status)
end
