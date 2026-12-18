defmodule ChronosWeb.LocalProjectsController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  import Plug.Conn,
    only: [
      get_session: 1,
      put_resp_header: 3,
      put_resp_content_type: 2,
      put_status: 2,
      send_resp: 3
    ]

  alias Chronos.Project
  alias Chronos.Project.{Error, Store}
  alias ChronosWeb.LocalProjects
  alias ChronosWeb.LocalProjects.Components

  def index(conn, params) do
    case LocalProjects.store(get_session(conn)) do
      {:ok, store} -> index(conn, store, nil, safe_view(params))
      {:error, error} -> page(conn, :service_unavailable, %{kind: :error, error: error})
    end
  end

  def open(conn, %{"project_id" => raw_id}) do
    with {:ok, store} <- LocalProjects.store(get_session(conn)),
         {:ok, id} <- LocalProjects.id(raw_id) do
      case Store.versions(store, id) do
        {:ok, versions} ->
          page(conn, :ok, %{kind: :project, id: id, versions: versions})

        {:error, error} ->
          case Store.open_project(store, id) do
            {:ok, draft} ->
              versions = %{
                saved: %{revision: draft.saved_revision, snapshot: draft.snapshot},
                autosave: nil,
                backup: nil
              }

              page(conn, :ok, %{kind: :project, id: id, versions: versions, error: error})

            {:error, _} ->
              failure(conn, error)
          end
      end
    else
      {:error, error} -> failure(conn, error)
    end
  end

  def import(conn, params) do
    with {:ok, store} <- LocalProjects.store(get_session(conn)) do
      name = Map.get(params, "name", "")
      notes = Map.get(params, "notes", "")

      result =
        with {:ok, bytes} <- upload_bytes(params["file"]),
             do: Store.import(store, bytes, name, notes)

      case result do
        {:ok, copied} -> finish(conn, copied, "Imported as a new local project.")
        {:error, error} -> index(conn, store, error, "recent")
      end
    else
      {:error, error} -> failure(conn, error)
    end
  end

  def export(conn, %{"project_id" => id, "revision" => raw_revision}) do
    with {:ok, %{draft: draft}} <- LocalProjects.load(%{"project_id" => id}, get_session(conn)),
         {:ok, revision} <- LocalProjects.revision(raw_revision),
         :ok <- saved_revision(draft.saved_revision, revision),
         {:ok, bytes} <- Store.portable(draft) do
      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="chronos-#{draft.id}-r#{revision}.chronos.json")
      )
      |> send_resp(200, bytes)
    else
      {:error, error} -> failure(conn, error)
    end
  end

  def export(conn, _),
    do: failure(conn, %Error{code: :invalid_input, message: "Choose a saved revision to export."})

  def recover(conn, %{"project_id" => raw_id} = params) do
    with {:ok, store} <- LocalProjects.store(get_session(conn)),
         {:ok, id} <- LocalProjects.id(raw_id) do
      result =
        with {:ok, revision} <- LocalProjects.revision(params["revision"]) do
          case params["source"] do
            "autosave" -> Store.recover_as(store, id, revision, params["name"])
            "backup" -> Store.backup_as(store, id, revision, params["name"])
            _ -> LocalProjects.error(:invalid_input, "revision", "Choose a recovery copy.")
          end
        end

      case result do
        {:ok, copied} ->
          finish(conn, copied, "Recovered as a new project. The original was kept.")

        {:error, error} ->
          case Store.versions(store, id) do
            {:ok, versions} ->
              page(conn, status(error), %{
                kind: :project,
                id: id,
                versions: versions,
                error: error
              })

            {:error, _} ->
              failure(conn, error)
          end
      end
    else
      {:error, error} -> failure(conn, error)
    end
  end

  defp finish(conn, draft, message) do
    conn
    |> put_flash(:info, message)
    |> put_status(:see_other)
    |> redirect(to: Components.project_path(draft.id))
  end

  defp saved_revision(revision, revision), do: :ok

  defp saved_revision(_, _) do
    LocalProjects.error(
      :conflict,
      "revision",
      "The saved revision changed. Reopen before exporting."
    )
  end

  defp upload_bytes(%Plug.Upload{path: path}) do
    limit = Project.max_bytes()

    case File.open(path, [:read, :binary], &IO.binread(&1, limit + 1)) do
      {:ok, bytes} when is_binary(bytes) and byte_size(bytes) <= limit ->
        {:ok, bytes}

      {:ok, bytes} when is_binary(bytes) ->
        LocalProjects.error(:invalid_input, "project", "Project exceeds the 8 MiB file limit.")

      _ ->
        LocalProjects.error(:invalid_input, "project", "Could not read the selected project.")
    end
  end

  defp upload_bytes(_) do
    LocalProjects.error(:invalid_input, "project", "Choose a portable project file first.")
  end

  defp index(conn, store, error, view) do
    case Store.list(store) do
      {:ok, items} ->
        items = Enum.sort_by(items, &{-Map.get(&1, :updated_at, 0), &1.id})

        page(conn, if(error, do: status(error), else: :ok), %{
          kind: :index,
          view: view,
          items: items,
          error: error
        })

      {:error, error} ->
        failure(conn, error)
    end
  end

  defp safe_view(%{"view" => view}) when view in ["all", "recover"], do: view
  defp safe_view(_), do: "recent"

  defp failure(conn, error), do: page(conn, status(error), %{kind: :error, error: error})

  defp status(%Error{code: :not_found}), do: :not_found
  defp status(%Error{code: :conflict}), do: :conflict

  defp status(%Error{code: code}) when code in [:invalid_input, :incompatible_version],
    do: :unprocessable_entity

  defp status(_), do: :service_unavailable

  defp page(conn, status, assigns) do
    assigns =
      Map.merge(
        %{
          error: nil,
          notice: Phoenix.Flash.get(conn.assigns.flash, :info),
          csrf: Plug.CSRFProtection.get_csrf_token()
        },
        assigns
      )

    conn
    |> put_status(status)
    |> html(Components.page(assigns) |> Phoenix.HTML.Safe.to_iodata())
  end
end
