defmodule ChronosWeb.LocalSweeps.Download do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  import Plug.Conn
  alias Chronos.Sweep.Results
  alias ChronosWeb.LocalProjects
  alias ChronosWeb.LocalSweeps.{Runner, Store}

  @formats %{
    "rows.csv" => {:rows_csv, "text/csv"},
    "summary.csv" => {:summary_csv, "text/csv"},
    "results.json" => {:json, "application/json"},
    "source.json" => {:source, "application/json"},
    "spec.json" => {:spec, "application/json"}
  }

  def show(conn, %{"project_id" => project_id, "study_id" => id, "format" => name}) do
    with {format, type} <- Map.get(@formats, name),
         {:ok, store} <- LocalProjects.store(get_session(conn)),
         {:ok, job} <- Store.open(store, project_id, id),
         {:ok, body} <- export(job, format) do
      conn
      |> put_resp_content_type(type)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="chronos-#{job.id}-#{name}")
      )
      |> send_resp(200, body)
    else
      {:error, %{code: :output_failed}} ->
        send_resp(
          conn,
          503,
          "This sweep output is unavailable. Previously recorded rows were kept."
        )

      _ ->
        send_resp(conn, 404, "Not found.")
    end
  end

  defp export(job, :source), do: Store.frozen_source(job)
  defp export(job, :spec), do: {:ok, [Jason.encode!(job.metadata["spec"], pretty: true), "\n"]}

  defp export(job, format) do
    with {:ok, _snapshot, result} <- Runner.read(job), do: {:ok, Results.encode(result, format)}
  end
end
