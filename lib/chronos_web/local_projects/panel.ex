defmodule ChronosWeb.LocalProjects.Panel do
  @moduledoc false
  use Phoenix.LiveComponent

  alias Chronos.Project
  alias Chronos.Project.{Case, Error, Store}
  alias ChronosWeb.LocalProjects
  alias ChronosWeb.LocalProjects.Components

  @autosave_ms 850

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       draft: nil,
       error: nil,
       case_pending: nil,
       timer: nil,
       rf_stale: false,
       rf_case: nil,
       write_blocked: false
     )}
  end

  @impl true
  def update(
        %{edited_case: %Case{} = item},
        %{assigns: %{draft: nil, session: session}} = socket
      ) do
    if LocalProjects.enabled?(session) do
      case LocalProjects.initial_draft(item) do
        {:ok, draft} -> {:ok, assign(socket, draft: draft, error: nil)}
        {:error, %Error{} = error} -> {:ok, failed(socket, error)}
      end
    else
      {:ok, socket}
    end
  end

  def update(%{edited_case: %Case{} = item}, socket) do
    {:ok, update_draft(socket, &LocalProjects.update_case(&1, item))}
  end

  def update(%{pinned_rf_case: %Case{} = item}, socket) do
    {:ok, update_draft(socket, &LocalProjects.pin_rf_case(&1, item))}
  end

  def update(%{capture_error: true}, socket) do
    {:ok,
     assign(socket, error: "Could not capture the edit. The previous project state was kept.")}
  end

  def update(%{autosave: token}, %{assigns: %{timer: {_, token}}} = socket) do
    socket = assign(socket, timer: nil)

    if writable?(socket) do
      {:ok, write(socket, &Store.autosave/2)}
    else
      {:ok, socket}
    end
  end

  def update(%{autosave: _token}, socket), do: {:ok, socket}

  def update(%{opened_case: id}, %{assigns: %{case_pending: id}} = socket) do
    {:ok, socket |> assign(case_pending: nil) |> update_draft(&{:ok, %{&1 | active_variant: id}})}
  end

  def update(%{opened_case: _id}, socket), do: {:ok, socket}

  def update(%{case_error: true}, socket) do
    {:ok,
     assign(socket,
       case_pending: nil,
       error: "Could not open that case. The current case was kept."
     )}
  end

  def update(
        %{session: session, sim: sim, draft: supplied, rf_stale: stale, rf_case: rf_case},
        socket
      ) do
    socket = assign(socket, session: session, sim: sim, rf_stale: stale, rf_case: rf_case)

    cond do
      !LocalProjects.enabled?(session) ->
        {:ok, assign(socket, draft: nil)}

      socket.assigns.draft ->
        {:ok, socket}

      supplied ->
        {:ok, assign(socket, draft: supplied)}

      true ->
        result =
          with {:ok, item} <- LocalProjects.capture(sim), do: LocalProjects.initial_draft(item)

        {:ok,
         case result do
           {:ok, draft} -> assign(socket, draft: draft)
           {:error, %Error{} = error} -> failed(socket, error)
         end}
    end
  end

  @impl true
  def handle_event("metadata", params, socket), do: {:noreply, metadata(socket, params)}

  def handle_event("save", params, socket) do
    socket = metadata(socket, params)

    if writable?(socket) && !socket.assigns.rf_stale && is_nil(socket.assigns.error) do
      {:noreply, socket |> clear_timer() |> write(&Store.save/2)}
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "save_as",
        %{"name" => name},
        %{assigns: %{draft: %Store.Draft{} = draft}} = socket
      ) do
    if draft_access?(socket) && !socket.assigns.rf_stale do
      result =
        with {:ok, store} <- LocalProjects.store(socket.assigns.session) do
          Store.save_as(store, draft, name)
        end

      case result do
        {:ok, copy} ->
          {:noreply, socket |> clear_timer() |> push_navigate(to: Components.bench_path(copy.id))}

        {:error, error} ->
          {:noreply, failed(socket, error)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("new_variant", _, socket) do
    if draft_access?(socket) && !socket.assigns.rf_stale do
      capture =
        if socket.assigns.rf_case,
          do: {:ok, socket.assigns.rf_case},
          else: LocalProjects.capture(socket.assigns.sim)

      case capture do
        {:ok, item} -> {:noreply, update_draft(socket, &LocalProjects.add_case(&1, item))}
        {:error, error} -> {:noreply, failed(socket, error)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_case", %{"id" => id}, socket) do
    if draft_access?(socket) and is_binary(id) and socket.assigns.case_pending == nil do
      case Project.case_for(socket.assigns.draft.snapshot.project, id) do
        {:ok, item} ->
          send(self(), {__MODULE__, :open_case, item})
          {:noreply, assign(socket, case_pending: id, error: nil)}

        {:error, error} ->
          {:noreply, failed(socket, error)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <div id="local-project" class="project-panel">
      <p :if={@error} class="project-warning" role="alert"><%= @error %></p>
      <%= if @draft do %>
        <form class="project-meta" phx-change="metadata" phx-submit="save" phx-target={@myself}>
          <div class="project-panel-head">
            <a href="/studio/projects">Projects</a>
            <span aria-hidden="true">/</span>
            <label class="project-name-label">
              <span class="project-screen-reader">Project name</span>
              <input type="text" name="name" value={@draft.snapshot.name} maxlength="160" required />
            </label>
            <span class="project-current-case"><%= @draft.snapshot.project.active_variant %></span>
            <span class="project-save-status" role="status"><%= save_status(@draft, @write_blocked) %></span>
            <button
              type="submit"
              class="project-button is-primary"
              disabled={@draft.pending_recovery or @write_blocked or @case_pending != nil or @rf_stale}
            >Save</button>
          </div>
          <details class="project-notes" id="local-project-notes">
            <summary>Project notes</summary>
            <label>
              <span class="project-screen-reader">Project notes</span>
              <textarea name="notes" rows="3" maxlength="4096" aria-label="Project notes"><%= @draft.snapshot.notes %></textarea>
            </label>
          </details>
        </form>
        <details id="local-project-tools" class="project-tools">
          <summary>Cases &amp; project files</summary>
          <nav class="project-actions" aria-label="Saved project cases">
            <button
              :for={item <- cases(@draft)}
              type="button"
              class="project-button"
              phx-click="open_case"
              phx-target={@myself}
              phx-value-id={item.id}
              aria-pressed={to_string(item.id == @draft.snapshot.project.active_variant)}
              disabled={@case_pending != nil}
            ><%= if LocalProjects.pinned_rf?(item.id), do: "Pinned RF · " %><%= item.id %> · tick <%= item.settings.tick %></button>
            <button
              type="button"
              class="project-button"
              phx-click="new_variant"
              phx-target={@myself}
              disabled={@rf_stale}
            >Capture frame as new case</button>
          </nav>
          <form class="project-copy" phx-submit="save_as" phx-target={@myself}>
            <label>Copy name <input type="text" name="name" maxlength="160" required /></label>
            <button type="submit" class="project-button" disabled={@rf_stale}>Save As</button>
          </form>
          <div class="project-actions">
            <a :if={@draft.saved} href={Components.project_path(@draft.id)}>Saved versions and export</a>
            <a :if={@draft.saved} href={"/studio/projects/#{@draft.id}/sweeps?" <> URI.encode_query(%{"case" => @draft.snapshot.project.active_variant})}>Sweep saved case</a>
            <a :if={@draft.pending_recovery or (@write_blocked && @draft.saved)} href={Components.project_path(@draft.id)}>Review saved and recovery copies</a>
            <a
              :if={@draft.saved && (@write_blocked || Store.dirty?(@draft))}
              href={Components.bench_path(@draft.id)}
            >Reload saved version (discard this tab’s draft)</a>
          </div>
        </details>
      <% end %>
    </div>
    """
  end

  defp draft_access?(%{assigns: %{draft: %Store.Draft{}, session: session}}),
    do: LocalProjects.enabled?(session)

  defp draft_access?(_), do: false

  defp writable?(socket) do
    draft_access?(socket) and !socket.assigns.write_blocked and
      !socket.assigns.draft.pending_recovery
  end

  defp metadata(%{assigns: %{draft: %Store.Draft{} = draft}} = socket, %{
         "name" => name,
         "notes" => notes
       }) do
    if draft_access?(socket) do
      set_draft(socket, Store.edit(draft, draft.revision, %{name: name, notes: notes}))
    else
      socket
    end
  end

  defp metadata(socket, _), do: socket

  defp update_draft(%{assigns: %{draft: %Store.Draft{} = draft}} = socket, fun) do
    if draft_access?(socket) do
      with {:ok, project} <- fun.(draft.snapshot.project) do
        set_draft(socket, Store.edit(draft, draft.revision, %{project: project}))
      else
        {:error, error} -> failed(socket, error)
      end
    else
      socket
    end
  end

  defp update_draft(socket, _fun), do: socket

  defp set_draft(%{assigns: %{draft: original}} = socket, {:ok, draft}) do
    socket = assign(socket, draft: draft, error: nil)

    if draft.revision != original.revision and writable?(socket),
      do: schedule(socket),
      else: socket
  end

  defp set_draft(socket, {:error, error}), do: failed(socket, error)

  defp schedule(socket) do
    socket = clear_timer(socket)
    token = make_ref()
    ref = Process.send_after(self(), {__MODULE__, :autosave, token}, @autosave_ms)
    assign(socket, timer: {ref, token})
  end

  defp clear_timer(%{assigns: %{timer: {ref, _}}} = socket) do
    Process.cancel_timer(ref)
    assign(socket, timer: nil)
  end

  defp clear_timer(socket), do: socket

  defp write(socket, operation) do
    original = socket.assigns.draft

    result =
      with {:ok, store} <- LocalProjects.store(socket.assigns.session),
           do: operation.(store, original)

    case result do
      {:ok, draft} ->
        updated = assign(socket, draft: draft, error: nil)

        if is_nil(original.saved) && !is_nil(draft.saved) do
          push_navigate(updated, to: Components.bench_path(draft.id))
        else
          updated
        end

      {:error, error} ->
        failed(socket, error)
    end
  end

  defp failed(socket, %Error{code: code, message: message}) do
    if code in [:conflict, :durability_uncertain, :recovery_pending] do
      socket
      |> clear_timer()
      |> assign(error: message, write_blocked: true)
    else
      assign(socket, error: message)
    end
  end

  defp cases(%Store.Draft{snapshot: %{project: project}}),
    do: [project.baseline | project.variants]

  defp save_status(_, true), do: "Write blocked · reopen or save a copy"

  defp save_status(%Store.Draft{pending_recovery: true}, _),
    do: "Recovery available · manual save protected"

  defp save_status(%Store.Draft{} = draft, _) do
    case {Store.dirty?(draft), draft.saved, draft.autosaved_revision} do
      {true, nil, nil} -> "New · not saved"
      {true, _, rev} when rev == draft.revision -> "Draft #{rev} · recovery saved"
      {true, _, _} -> "Draft #{draft.revision} · unsaved changes"
      {false, _, _} -> "Saved · revision #{draft.revision}"
    end
  end
end
