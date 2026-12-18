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
  def main(argv) do
    :ok = :logger.set_primary_config(:level, :none)

    argv
    |> run()
    |> System.halt()
  end

  @doc false
  def run(["diagnostics"]), do: emit(diagnostics())

  def run(["diagnostics", "--output", path]) do
    case write_new(path, Jason.encode!(diagnostics()) <> "\n") do
      :ok -> emit(%{status: "diagnostics_saved"})
      {:error, _} -> failure(:output_not_written, 4)
    end
  end

  def run(["verify-update", archive, manifest, signature]) do
    {os, architecture} = target()

    case Update.verify(archive, manifest, signature,
           trusted_keys: @distributor_keys,
           target: {os, architecture},
           installed: product_version()
         ) do
      {:ok, version} -> emit(%{status: "verified_only", version: version})
      {:error, code} -> failure(code, 3)
    end
  end

  def run(_args), do: failure(:invalid_arguments, 2)

  @doc "Produces only the versioned support allowlist."
  def diagnostics do
    {os, architecture} = target()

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
             :ok <- IO.binwrite(file, data),
             do: :file.sync(file)
      after
        _ = File.close(file)
      end
    end
  end

  defp restrict_unix_permissions(path) do
    case :os.type() do
      {:unix, _} -> File.chmod(path, 0o600)
      _ -> :ok
    end
  end

  defp emit(data) do
    IO.puts(Jason.encode!(data))
    0
  end

  defp failure(code, status) do
    IO.puts(Jason.encode!(%{status: "rejected", code: code}))
    status
  end
end
