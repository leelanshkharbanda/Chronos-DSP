defmodule Chronos.DesktopSupportTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Chronos.DesktopSupport
  alias Chronos.DesktopSupport.Update

  @moduletag :tmp_dir

  test "preview is the full output allowlist and has no implicit file output", %{tmp_dir: tmp} do
    before = File.ls!(tmp)
    preview = capture_io(fn -> assert DesktopSupport.run(["diagnostics"]) == 0 end)

    assert %{
             "schema_version" => 1,
             "product" => %{"id" => "chronos", "version" => "3.2.0"} = product,
             "platform" =>
               %{"os" => os, "architecture" => arch, "kernel_major" => major} = platform,
             "runtime" => %{"elixir" => elixir, "otp" => otp, "erts" => erts} = runtime,
             "checks" => %{"native_dsp" => check} = checks
           } = decoded = Jason.decode!(preview)

    assert {map_size(decoded), map_size(product), map_size(platform), map_size(runtime),
            map_size(checks)} == {5, 2, 3, 3, 1}

    assert os in ["macos", "linux", "windows", "unknown"]
    assert arch in ["arm64", "x86_64", "unknown"]
    assert is_nil(major) or is_integer(major)
    assert Enum.all?([elixir, otp, erts], &Regex.match?(~r/\A[0-9.]+\z/, &1))
    assert check in ["loaded", "unavailable"]
    assert File.ls!(tmp) == before
  end

  test "explicit save writes a new private copy without replacing an existing file", %{
    tmp_dir: tmp
  } do
    output = Path.join(tmp, "redacted support.json")
    expected = Jason.decode!(capture_io(fn -> DesktopSupport.run(["diagnostics"]) end))

    assert capture_io(fn ->
             assert DesktopSupport.run(["diagnostics", "--output", output]) == 0
           end) == ~s({"status":"diagnostics_saved"}\n)

    assert Jason.decode!(File.read!(output)) == expected

    if match?({:unix, _}, :os.type()),
      do: assert(Bitwise.band(File.stat!(output).mode, 0o777) == 0o600)

    File.write!(output, "keep my file")

    failure =
      capture_io(fn -> assert DesktopSupport.run(["diagnostics", "--output", output]) == 4 end)

    assert Jason.decode!(failure) == %{"status" => "rejected", "code" => "output_not_written"}
    assert File.read!(output) == "keep my file"
  end

  test "the packaged policy has no way to select a caller's signing key", %{tmp_dir: tmp} do
    %{archive: archive, manifest: manifest, signature: signature} = signed_candidate(tmp)

    refusal =
      capture_io(fn ->
        assert DesktopSupport.run(["verify-update", archive, manifest, signature]) == 3
      end)

    assert Jason.decode!(refusal) == %{"status" => "rejected", "code" => "no_trusted_update_key"}

    invalid =
      capture_io(fn ->
        assert DesktopSupport.run(["verify-update", archive, manifest, signature, "--key", "own"]) ==
                 2
      end)

    assert Jason.decode!(invalid) == %{"status" => "rejected", "code" => "invalid_arguments"}
  end

  test "verifies exact bytes with a separately trusted ephemeral Ed25519 key", %{tmp_dir: tmp} do
    data = signed_candidate(tmp)
    assert verify(data) == {:ok, "3.3.0"}
    assert File.read!(data.archive) == data.payload
  end

  test "manifest and archive tampering are independently rejected", %{tmp_dir: tmp} do
    data = signed_candidate(tmp)

    File.write!(data.manifest, data.body <> "\n")
    assert verify(data) == {:error, :signature_not_trusted}

    File.write!(data.manifest, data.body)
    File.write!(data.archive, :binary.copy(<<0>>, byte_size(data.payload)))
    assert verify(data) == {:error, :archive_hash_mismatch}

    File.write!(data.archive, binary_part(data.payload, 0, byte_size(data.payload) - 1))
    assert verify(data) == {:error, :archive_size_mismatch}
  end

  test "bad key, malformed signed fields, wrong target, old version and symlink fail closed", %{
    tmp_dir: tmp
  } do
    data = signed_candidate(tmp)
    {unknown, _} = :crypto.generate_key(:eddsa, :ed25519)

    assert verify(%{data | policy: Keyword.put(data.policy, :trusted_keys, [unknown])}) ==
             {:error, :signature_not_trusted}

    assert verify(%{data | policy: Keyword.put(data.policy, :target, {"windows", "x86_64"})}) ==
             {:error, :target_mismatch}

    assert verify(%{data | policy: Keyword.put(data.policy, :installed, "3.3.0")}) ==
             {:error, :version_not_newer}

    resign(
      data,
      ~s({"schema_version":1,"schema_version":1,#{String.trim_leading(data.body, "{")})
    )

    assert verify(data) == {:error, :manifest_invalid}

    resign(data, Jason.encode!(Map.put(Jason.decode!(data.body), "version", "not-semver")))
    assert verify(data) == {:error, :manifest_invalid}

    resign(data, data.body)
    link = Path.join(tmp, "link")
    :ok = File.ln_s(data.archive, link)
    assert verify(%{data | archive: link}) == {:error, :archive_unreadable}

    File.write!(data.manifest, :binary.copy(<<0>>, 8_193))
    assert verify(data) == {:error, :manifest_unreadable}
  end

  defp verify(data), do: Update.verify(data.archive, data.manifest, data.signature, data.policy)

  defp resign(data, body) do
    File.write!(data.manifest, body)
    File.write!(data.signature, :crypto.sign(:eddsa, :none, body, [data.private, :ed25519]))
  end

  defp signed_candidate(tmp) do
    {public, private} = :crypto.generate_key(:eddsa, :ed25519)
    payload = :binary.copy("synthetic update bytes", 7_000)
    archive = Path.join(tmp, "synthetic.opaque")
    manifest = Path.join(tmp, "manifest.json")
    signature = Path.join(tmp, "manifest.sig")

    body =
      Jason.encode!(%{
        schema_version: 1,
        product: "chronos",
        os: "linux",
        architecture: "x86_64",
        version: "3.3.0",
        archive_bytes: byte_size(payload),
        archive_sha256: Base.encode16(:crypto.hash(:sha256, payload), case: :lower)
      })

    policy = [target: {"linux", "x86_64"}, installed: "3.2.0", trusted_keys: [public]]

    data = %{
      archive: archive,
      manifest: manifest,
      signature: signature,
      private: private,
      body: body,
      payload: payload,
      policy: policy
    }

    File.write!(archive, payload)
    resign(data, body)
    data
  end
end
