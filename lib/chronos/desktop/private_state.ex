defmodule Chronos.Desktop.PrivateState do
  @moduledoc false

  import Bitwise, only: [band: 2]

  def open do
    case :os.type() do
      {:win32, _} -> windows_open()
      _ -> unix_open()
    end
  end

  defp windows_open do
    with {:ok, encoded_root} <- Chronos.Desktop.Windows.run("desktop-data"),
         {:ok, root} <- encoded_root |> String.trim() |> Base.decode64(),
         :absolute <- Path.type(root),
         {:ok, <<_::binary-size(64)>> = secret} <- File.read(Path.join(root, "launch.key")) do
      {:ok, secret, Path.join(root, "scenes"), Path.join(root, "projects")}
    else
      _ -> {:error, :private_state}
    end
  rescue
    _ -> {:error, :private_state}
  end

  defp unix_open do
    with {uid, 0} <- System.cmd("/usr/bin/id", ["-u"]),
         {uid, ""} <- Integer.parse(String.trim(uid)),
         root when is_binary(root) <- data_dir(),
         :absolute <- Path.type(root),
         :ok <- File.mkdir_p(Path.dirname(root)),
         :ok <- private_dir(root, uid),
         scenes = Path.join(root, "scenes"),
         :ok <- private_dir(scenes, uid),
         projects = Path.join(root, "projects"),
         :ok <- private_dir(projects, uid),
         {:ok, secret} <- secret(root, uid) do
      {:ok, secret, scenes, projects}
    else
      _ -> {:error, :private_state}
    end
  rescue
    _ -> {:error, :private_state}
  end

  defp data_dir do
    System.get_env("CHRONOS_DESKTOP_DATA_DIR") ||
      case {:os.type(), System.user_home()} do
        {{:unix, :darwin}, home} when is_binary(home) ->
          Path.join(home, "Library/Application Support/Chronos DSP")

        {{:unix, :linux}, home} when is_binary(home) ->
          base = System.get_env("XDG_DATA_HOME")

          base =
            if is_binary(base) and Path.type(base) == :absolute,
              do: base,
              else: Path.join(home, ".local/share")

          Path.join(base, "chronos-dsp")

        _ ->
          nil
      end
  end

  defp private_dir(path, uid) do
    with result when result in [:ok, {:error, :eexist}] <- File.mkdir(path),
         {:ok, %File.Stat{type: :directory, uid: ^uid, mode: mode}} <- File.lstat(path),
         0 <- band(mode, 0o077) do
      :ok
    else
      _ -> :error
    end
  end

  defp secret(root, uid) do
    path = Path.join(root, "launch.key")

    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, uid: ^uid, size: 64, mode: mode}}
      when band(mode, 0o077) == 0 ->
        File.read(path)

      {:error, :enoent} ->
        create_secret(root, path, uid)

      _ ->
        :error
    end
  end

  defp create_secret(root, path, uid) do
    temp = Path.join(root, ".key-" <> Chronos.Desktop.Session.nonce())
    key = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)

    # A hard link exposes the completed key atomically and cannot overwrite
    # the key published by a simultaneous first launch.
    try do
      with :ok <- File.write(temp, key, [:exclusive]),
           result when result in [:ok, {:error, :eexist}] <- File.ln(temp, path) do
        secret(root, uid)
      end
    after
      File.rm(temp)
    end
  end
end
