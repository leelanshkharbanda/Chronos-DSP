defmodule Chronos.PrivateFS do
  @moduledoc false

  import Bitwise, only: [band: 2]

  def windows?, do: match?({:win32, _}, :os.type())

  def mkdir(path) do
    if windows?() do
      invoke("mkdir", [Path.expand(path)])
    else
      with :ok <- File.mkdir(path), do: File.chmod(path, 0o700)
    end
  end

  def secure_created(path) do
    if windows?(), do: invoke("file", [Path.expand(path)]), else: File.chmod(path, 0o600)
  end

  def check(path, %File.Stat{mode: mode}, kind) when kind in [:file, :directory] do
    if windows?() do
      invoke(Atom.to_string(kind), [Path.expand(path)])
    else
      if band(mode, 0o077) == 0, do: :ok, else: {:error, :eacces}
    end
  end

  def check_windows(path, kind) when kind in [:file, :directory] do
    if windows?(), do: invoke(Atom.to_string(kind), [Path.expand(path)]), else: :ok
  end

  def sync_dir(path) do
    if windows?() do
      # OTP syncs file contents on Windows. Windows has no documented
      # directory-handle equivalent here; publication uses MoveFileExW.
      check_windows(path, :directory)
    else
      with {:ok, dir} <- :file.open(path, [:directory, :read, :raw]) do
        try do
          :file.sync(dir)
        after
          :file.close(dir)
        end
      end
    end
  end

  def publish_file(source, target) do
    if windows?(), do: move("publish", source, target), else: File.ln(source, target)
  end

  def publish_dir(source, target) do
    if windows?(), do: move("publish-dir", source, target), else: File.rename(source, target)
  end

  def replace_file(source, target) do
    if windows?(), do: move("replace", source, target), else: File.rename(source, target)
  end

  def windows_identity(path) do
    case run("id", [Path.expand(path)]) do
      {value, 0} ->
        identity = String.trim(value)

        if Regex.match?(~r/\A[0-9a-f]{24}\z/, identity), do: {:ok, identity}, else: {:error, :eio}

      result ->
        decode(result)
    end
  end

  defp move(action, source, target),
    do: invoke(action, [Path.expand(source), Path.expand(target)])

  defp invoke(action, args), do: decode(run(action, args))

  defp run(action, args) do
    executable = Application.app_dir(:chronos, "priv/windows/ChronosStorage.exe")
    System.cmd(executable, [action | args], stderr_to_stdout: true)
  rescue
    _ -> {"", 14}
  end

  defp decode({_, 0}), do: :ok
  defp decode({_, 11}), do: {:error, :eexist}
  defp decode({_, 12}), do: {:error, :enoent}
  defp decode({_, 13}), do: {:error, :eacces}
  defp decode(_), do: {:error, :eio}
end
