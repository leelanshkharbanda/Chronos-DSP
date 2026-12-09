# Asserts the release pipeline is honest:
#   * the Fly deploy job is gated at JOB level, so no token means `skipped`;
#   * publishing jobs depend on the CI gate.
#
# YAML is not parsed here on purpose: the project has no YAML dependency, and
# these assertions are about specific keys in specific jobs. Run with:
#
#   elixir scripts/check_workflows.exs
#
# Exits non-zero on the first failed assertion.

defmodule WorkflowCheck do
  @release ".github/workflows/release.yml"
  @ci ".github/workflows/ci.yml"

  def run do
    release = File.read!(@release)
    ci = File.read!(@ci)

    # A step-level guard leaves the job green when it deploys nothing.
    refute_contains(
      release,
      "if: env.FLY_API_TOKEN",
      "release.yml must not gate the Fly deploy with a step-level `if: env.FLY_API_TOKEN`"
    )

    assert_contains(
      release,
      "if: needs.fly-token.outputs.deploy == 'true'",
      "the fly job must be gated at job level on the fly-token output"
    )

    assert_contains(
      release,
      "deploy: ${{ steps.check.outputs.deploy }}",
      "fly-token must expose a `deploy` output"
    )

    docker = job_block(release, "docker")
    assert_in(docker, "needs: ci", "the docker job must need the CI gate")

    release_job = job_block(release, "github-release")

    assert_in(
      release_job,
      "needs: [ci, docker, smoke]",
      "github-release must need the CI gate as well as docker and smoke"
    )

    fly = job_block(release, "fly")
    assert_in(fly, "needs: [docker, fly-token]", "the fly job must need docker and fly-token")

    ci_gate = job_block(release, "ci")

    assert_in(
      ci_gate,
      "uses: ./.github/workflows/ci.yml",
      "the ci job must call ci.yml as a reusable workflow"
    )

    assert_contains(
      ci,
      "workflow_call:",
      "ci.yml must declare workflow_call so release.yml can use it as a gate"
    )

    IO.puts("ok: release guard and CI gate are wired as expected")
  end

  # Returns the lines of `jobs.<name>:` up to the next job at the same indent.
  defp job_block(yaml, name) do
    lines = String.split(yaml, "\n")

    case Enum.find_index(lines, &Regex.match?(~r/^  #{Regex.escape(name)}:$/, &1)) do
      nil ->
        raise "job #{name} not found in #{@release}"

      start ->
        lines
        |> Enum.drop(start + 1)
        |> Enum.take_while(
          &(&1 == "" or Regex.match?(~r/^    /, &1) or Regex.match?(~r/^      /, &1))
        )
        |> Enum.join("\n")
    end
  end

  defp assert_contains(haystack, needle, message) do
    if String.contains?(haystack, needle), do: :ok, else: fail(message, needle)
  end

  defp refute_contains(haystack, needle, message) do
    if String.contains?(haystack, needle), do: fail(message, needle), else: :ok
  end

  defp assert_in(block, needle, message) do
    if String.contains?(block, needle), do: :ok, else: fail(message, needle)
  end

  defp fail(message, needle) do
    IO.puts(:stderr, "FAIL: #{message}\n  expected to find: #{needle}")
    System.halt(1)
  end
end

WorkflowCheck.run()
