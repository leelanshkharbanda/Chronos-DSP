defmodule Chronos.DesktopSupport.Update do
  @moduledoc false

  @manifest_limit 8_192
  @signature_bytes 64
  @key_bytes 32
  @archive_limit 2_147_483_648
  @chunk_bytes 65_536
  @manifest_fields ~w(schema_version product os architecture version archive_bytes archive_sha256)
  @targets [{"macos", "arm64"}, {"linux", "x86_64"}, {"windows", "x86_64"}]

  @doc """
  Checks a detached Ed25519 signature over the exact manifest bytes, then
  streams SHA-256 over the selected archive. Only the caller's in-process
  distributor pins are trusted. Does not extract or activate any bytes.
  """
  def verify(archive, manifest, signature, policy) do
    with {:ok, keys} <- validated_keys(Keyword.fetch!(policy, :trusted_keys)),
         {:ok, bytes} <- read_bounded(manifest, @manifest_limit, :manifest_unreadable),
         {:ok, signed} <- read_bounded(signature, @signature_bytes, :signature_unreadable),
         :ok <- signature_valid(bytes, signed, keys),
         {:ok, candidate} <- parse_manifest(bytes),
         :ok <- acceptable(candidate, policy),
         :ok <- archive_matches(archive, candidate) do
      {:ok, Version.to_string(candidate.version)}
    end
  end

  defp validated_keys([]), do: {:error, :no_trusted_update_key}

  defp validated_keys(keys) when is_list(keys) do
    if Enum.all?(keys, &match?(<<_::binary-size(@key_bytes)>>, &1)),
      do: {:ok, keys},
      else: {:error, :no_trusted_update_key}
  end

  defp read_bounded(path, bytes, code) do
    with {:ok, %{type: :regular, size: size}} when size >= 1 and size <= bytes <- File.lstat(path),
         {:ok, result} <-
           File.open(path, [:read, :binary], fn file -> IO.binread(file, bytes + 1) end),
         true <- is_binary(result) and byte_size(result) == size do
      {:ok, result}
    else
      _ -> {:error, code}
    end
  end

  defp signature_valid(message, <<_::binary-size(@signature_bytes)>> = signature, keys) do
    if Enum.any?(keys, &:crypto.verify(:eddsa, :none, message, signature, [&1, :ed25519])),
      do: :ok,
      else: {:error, :signature_not_trusted}
  rescue
    _ -> {:error, :signature_verifier_unavailable}
  end

  defp signature_valid(_message, _signature, _keys), do: {:error, :signature_not_trusted}

  defp parse_manifest(bytes) do
    with {:ok, %Jason.OrderedObject{values: pairs}} <-
           Jason.decode(bytes, objects: :ordered_objects),
         true <- Enum.sort(Enum.map(pairs, &elem(&1, 0))) == Enum.sort(@manifest_fields),
         %{
           "schema_version" => 1,
           "product" => "chronos",
           "os" => os,
           "architecture" => arch,
           "version" => version,
           "archive_bytes" => size,
           "archive_sha256" => hash
         } <- Map.new(pairs),
         true <- {os, arch} in @targets,
         {:ok, version} <- release_version(version),
         true <- is_integer(size) and size in 1..@archive_limit,
         <<_::binary-size(64)>> <- hash,
         {:ok, sha256} <- Base.decode16(hash, case: :lower) do
      {:ok, %{target: {os, arch}, version: version, size: size, sha256: sha256}}
    else
      _ -> {:error, :manifest_invalid}
    end
  end

  defp release_version(text) when is_binary(text) and byte_size(text) <= 32,
    do: Version.parse(text)

  defp release_version(_value), do: :error

  defp acceptable(candidate, policy) do
    installed = Keyword.fetch!(policy, :installed)

    with true <- candidate.target == Keyword.fetch!(policy, :target),
         {:ok, version} <- release_version(installed) do
      if Version.compare(candidate.version, version) == :gt,
        do: :ok,
        else: {:error, :version_not_newer}
    else
      false -> {:error, :target_mismatch}
      :error -> {:error, :installed_version_unknown}
    end
  end

  defp archive_matches(path, %{size: size, sha256: expected}) do
    case File.lstat(path) do
      {:ok, %{type: :regular, size: ^size}} ->
        case File.open(path, [:read, :binary], fn file ->
               hash_file(file, size, :crypto.hash_init(:sha256))
             end) do
          {:ok, {:ok, ^expected}} -> :ok
          {:ok, {:ok, _other}} -> {:error, :archive_hash_mismatch}
          {:ok, {:error, code}} -> {:error, code}
          {:error, _} -> {:error, :archive_unreadable}
        end

      {:ok, %{type: :regular}} ->
        {:error, :archive_size_mismatch}

      _ ->
        {:error, :archive_unreadable}
    end
  end

  defp hash_file(file, remaining, digest) do
    case IO.binread(file, @chunk_bytes) do
      :eof when remaining == 0 ->
        {:ok, :crypto.hash_final(digest)}

      data when is_binary(data) and byte_size(data) <= remaining ->
        hash_file(file, remaining - byte_size(data), :crypto.hash_update(digest, data))

      {:error, _} ->
        {:error, :archive_unreadable}

      _ ->
        {:error, :archive_size_mismatch}
    end
  end
end
