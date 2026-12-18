defmodule Chronos.CLI.Output do
  @moduledoc false

  alias Chronos.{CLI, PrivateFS}

  def validate("-", _input), do: :ok

  def validate(output, inputs) when is_list(inputs) do
    Enum.reduce_while(inputs, :ok, fn input, :ok ->
      case validate(output, input) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  def validate(output, {:experiment, input}),
    do: validate_file(output, input, "The output is the input experiment.")

  def validate(output, input),
    do: validate_file(output, input, "The output is the input project.")

  defp validate_file(output, input, overwrite_message) do
    case File.lstat(output) do
      {:ok, %File.Stat{type: :regular} = stat} ->
        with {:ok, input_stat} <- File.stat(input),
             {:ok, original} <- file_identity(input, input_stat),
             {:ok, proposed} <- file_identity(output, stat) do
          if original == proposed,
            do: CLI.error(:output_failed, "output", overwrite_message),
            else: :ok
        else
          {:error, reason} -> failure(output, reason)
        end

      {:ok, _} ->
        CLI.error(:output_failed, "output", "Use a regular output file, not a link or directory.")

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        failure(output, reason)
    end
  end

  def write("-", _input, bytes, cancelled?, stdout) do
    with :ok <- CLI.check_cancelled(cancelled?) do
      case :file.write(stdout, bytes) do
        :ok -> :ok
        {:error, reason} -> failure("standard output", reason)
      end
    end
  end

  def write(output, input, bytes, cancelled?, _stdout) do
    temp =
      Path.join(
        Path.dirname(output),
        ".chronos-run-" <> Base.encode16(:crypto.strong_rand_bytes(12))
      )

    with :ok <- PrivateFS.check_windows(Path.dirname(output), :directory),
         {:ok, device} <- File.open(temp, [:write, :binary, :exclusive]) do
      try do
        with :ok <- stage(temp, device, bytes),
             :ok <- validate(output, input),
             :ok <- CLI.check_cancelled(cancelled?) do
          finish(PrivateFS.replace_file(temp, output), output)
        else
          {:error, reason} when is_atom(reason) -> failure(output, reason)
          error -> error
        end
      after
        File.rm(temp)
      end
    else
      {:error, reason} -> failure(output, reason)
    end
  end

  defp stage(temp, device, bytes) do
    result =
      with :ok <- PrivateFS.secure_created(temp),
           :ok <- :file.write(device, bytes) do
        :file.sync(device)
      end

    case File.close(device) do
      :ok -> result
      error -> error
    end
  end

  defp finish(:ok, _output), do: :ok
  defp finish({:error, reason}, output), do: failure(output, reason)

  defp failure(output, reason),
    do:
      CLI.error(
        :output_failed,
        "output",
        "Could not write #{inspect(output)}: #{:file.format_error(reason)}."
      )

  defp file_identity(path, stat) do
    if PrivateFS.windows?(),
      do: PrivateFS.windows_identity(path),
      else: {:ok, {stat.major_device, stat.minor_device, stat.inode}}
  end
end
