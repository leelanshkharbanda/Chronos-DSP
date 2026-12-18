defmodule ChronosWeb.TeachingLabsController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]
  use Phoenix.Component

  alias Chronos.TeachingLabs

  @exports %{
    "json" => {:json, "json"},
    "samples-csv" => {:samples_csv, "csv"},
    "metrics-csv" => {:metrics_csv, "csv"},
    "markdown" => {:markdown, "md"}
  }

  def index(conn, _params) do
    assigns = %{catalogue: TeachingLabs.catalogue()}
    html(conn, shelf(assigns) |> Phoenix.HTML.Safe.to_iodata())
  end

  def manifest(conn, _params), do: send_asset(conn, TeachingLabs.manifest())

  def asset(conn, %{"asset" => id}) do
    case TeachingLabs.asset(id) do
      {:ok, asset} -> send_asset(conn, asset)
      :error -> send_resp(conn, 404, "No such lab input.")
    end
  end

  def export(conn, %{"lab_id" => id, "run_id" => run, "kind" => kind}) do
    with {:ok, {format, ext}} <- Map.fetch(@exports, kind),
         {:ok, context} <- TeachingLabs.select(id, run) do
      case TeachingLabs.export(context, format) do
        {:ok, bytes} ->
          send_asset(conn, %{
            bytes: IO.iodata_to_binary(bytes),
            filename: "#{id}-#{run}-#{kind}.#{ext}"
          })

        {:error, _} ->
          send_resp(conn, 503, "Could not rerun this saved case with the current engine.")
      end
    else
      _ -> send_resp(conn, 404, "No such lab replay.")
    end
  end

  defp send_asset(conn, %{bytes: bytes, filename: filename}) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_download({:binary, bytes}, filename: filename)
  end

  defp shelf(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Chronos Studio · Saved labs</title>
        <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
        <link rel="stylesheet" href="/assets/app.css" />
      </head>
      <body class="studio-entry">
        <header class="studio-entry-header">
          <a class="studio-entry-link" href="/studio">← Studio start</a>
          <span>Measurement bench</span>
        </header>
        <main id="lab-shelf" class="studio-entry-main">
          <h1>Saved labs</h1>
          <p>Open a reproducible case at its saved tick. Switch the controlled input, inspect the readings, and replay it offline.</p>
          <div class="studio-lab-shelf">
            <section :for={lab <- @catalogue["labs"]} class="studio-entry-session">
              <span class="studio-entry-label"><%= String.replace_prefix(lab["model"], "chronos-propagation-", "Propagation v") %></span>
              <h2><%= lab["title"] %></h2>
              <p><%= lab["change"] %></p>
              <a class="studio-entry-link" href={"/studio/labs/" <> lab["id"]} aria-label={"Open lab: " <> lab["title"]}>Open lab <span aria-hidden="true">→</span></a>
            </section>
          </div>
          <p><a class="studio-entry-link" href="/studio/labs/manifest">Download catalogue v<%= @catalogue["version"] %> and input checksums</a></p>
        </main>
      </body>
    </html>
    """
  end
end
