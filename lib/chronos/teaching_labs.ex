defmodule Chronos.TeachingLabs do
  @moduledoc """
  Bundled, immutable teaching inputs. The catalogue selects real project cases
  and experiment policies; it does not modify the user's project library.
  """

  alias Chronos.Project
  alias Chronos.CLI.{Experiment, Result}

  @root Path.expand("../../examples", __DIR__)
  @external_resource Path.join(@root, "teaching-labs.json")
  @catalogue_bytes File.read!(@external_resource)
  @catalogue Jason.decode!(@catalogue_bytes)

  @assets (for {id, meta} <- @catalogue["assets"], into: %{} do
             path = Path.join(@root, meta["path"])
             @external_resource path
             bytes = File.read!(path)
             actual = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

             if actual != meta["sha256"],
               do: raise("Teaching asset #{id} has changed without a matching catalogue digest")

             {id, %{bytes: bytes, digest: actual, filename: Path.basename(path)}}
           end)

  @doc "Ordered catalogue and pinned replay versions from the bundled manifest."
  def catalogue, do: @catalogue

  def manifest do
    %{bytes: @catalogue_bytes, filename: "teaching-labs.json"}
  end

  @doc "Open only a known catalogue asset; never interpret an ID as a path."
  def asset(id), do: Map.fetch(@assets, id)

  @doc "Resolve the lab, saved case, receiver and optional versioned experiment before rendering."
  def select(lab_id, run_id) do
    with %{} = lab <- Enum.find(@catalogue["labs"], &(&1["id"] == lab_id)),
         %{} = run <- find_run(lab["runs"], run_id),
         {:ok, asset} <- asset(lab["project"]),
         {:ok, project} <- Project.decode(asset.bytes),
         true <- Project.model_version(project) == lab["model"],
         {:ok, item} <- Project.case_for(project, run["case"]),
         true <- item.settings.tick == run["tick"],
         {:ok, experiment} <- experiment(run["experiment"], item) do
      {:ok,
       %{
         lab: lab,
         run: run,
         item: item,
         project: project,
         project_asset: asset,
         experiment: experiment
       }}
    else
      _ -> {:error, :unknown_lab_or_run}
    end
  end

  @doc "Replay one selected checkpoint using the same observation and export code as chronos-run."
  def export(context, format) when format in [:json, :samples_csv, :metrics_csv, :markdown] do
    %{project: project, item: item, run: run, experiment: experiment, project_asset: asset} =
      context

    with {:ok, pid} <- Project.open_session(project, item.id) do
      try do
        case experiment do
          nil ->
            with {:ok, observation} <- Project.observe(pid, run["tick"], run["receiver"]) do
              {:ok,
               project |> Result.new(asset.digest, item, [observation]) |> Result.encode(format)}
            end

          policy ->
            with {:ok, observation} <-
                   Experiment.observe(pid, run["tick"], run["receiver"], policy) do
              {:ok, Experiment.encode(project, asset.digest, item, [observation], format, policy)}
            end
        end
      after
        Project.close_session(pid)
      end
    end
  end

  @doc "Replay command for downloaded assets placed in one directory."
  def command(context) do
    %{project_asset: asset, run: run} = context
    base = "chronos-run #{asset.filename} --variant #{run["case"]} --receiver #{run["receiver"]}"
    base = "#{base} --tick #{run["tick"]}"

    case asset(run["experiment"]) do
      {:ok, sidecar} -> "#{base} --experiment #{sidecar.filename}"
      :error -> base
    end
  end

  defp find_run([first | _], nil), do: first
  defp find_run(runs, id), do: Enum.find(runs, &(&1["id"] == id))

  defp experiment(nil, _item), do: {:ok, nil}

  defp experiment(id, item) do
    with {:ok, %{bytes: bytes, digest: digest}} <- asset(id),
         {:ok, experiment} <- Experiment.from_bytes(bytes, item) do
      {:ok, Map.put(experiment, :sha256, digest)}
    end
  end
end
