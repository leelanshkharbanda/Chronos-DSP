defmodule ChronosWeb.LocalProjects.Components do
  @moduledoc false
  use Phoenix.Component

  alias Chronos.Project
  alias ChronosWeb.LocalProjects.RecoveryDiff

  @index "/studio/projects"

  def project_path(id), do: "#{@index}/#{id}"
  def bench_path(id), do: "#{project_path(id)}/bench"
  def export_path(id, revision), do: "#{project_path(id)}/export?revision=#{revision}"

  def page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={@csrf} />
        <title>Projects · Chronos Studio</title>
        <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
        <link rel="stylesheet" href="/assets/app.css" />
        <link rel="stylesheet" href="/assets/local_projects.css" />
      </head>
      <body class="project-page">
        <header class="project-site-header">
          <a href="/studio">Chronos Studio</a>
          <a href="/studio/projects" aria-current={if(@kind == :index, do: "page")}>Projects</a>
          <span>Private · This computer</span>
        </header>
        <main id="local-projects" class="project-main">
          <p :if={@notice} class="project-notice" role="status"><%= @notice %></p>
          <p :if={@error} class="project-warning" role="alert"><%= @error.message %></p>
          <.index :if={@kind == :index} items={@items} csrf={@csrf} view={@view} />
          <.project :if={@kind == :project} id={@id} versions={@versions} csrf={@csrf} />
          <a :if={@kind == :error} href="/studio/projects">Back to projects</a>
        </main>
      </body>
    </html>
    """
  end

  defp index(assigns) do
    %{view: view, items: items} = assigns

    {heading, rows, empty} =
      case view do
        "all" ->
          {"All projects", items, "No local projects yet."}

        "recover" ->
          {"Interrupted drafts", Enum.filter(items, & &1[:autosave_revision]),
           "No interrupted drafts to review."}

        _ ->
          {"Recent saves", Enum.filter(items, & &1[:saved_revision]) |> Enum.take(5),
           if(items == [], do: "No local projects yet.", else: "No manual saves yet.")}
      end

    assigns = assign(assigns, heading: heading, rows: rows, empty: empty)

    ~H"""
    <div class="project-heading">
      <h1>Projects</h1>
      <a class="project-button is-primary" id="project-new" href="/studio/projects/new">New project</a>
      <a class="project-button" id="project-new-blank" href="/studio/projects/new?world=blank">New blank project</a>
    </div>
    <div class="project-spine">
      <section aria-labelledby="project-list-heading">
        <nav class="project-filter" aria-label="Project lists">
          <a href="/studio/projects" aria-current={if(@view == "recent", do: "page")}>Recent</a>
          <a href="/studio/projects?view=all" aria-current={if(@view == "all", do: "page")}>Open</a>
          <a href="/studio/projects?view=recover" aria-current={if(@view == "recover", do: "page")}>Recover</a>
        </nav>
        <h2 id="project-list-heading"><%= @heading %></h2>
        <p :if={@rows == []} class="project-muted"><%= @empty %></p>
        <.project_list :if={@rows != []} items={@rows} recent={@view == "recent"} />
      </section>
      <aside aria-label="Project tools">
        <section aria-labelledby="project-guide">
          <p class="project-muted">Guided lab 01</p>
          <h2 id="project-guide">One wall, same tick</h2>
          <p>Pin the open field, add one wall, then compare the two measurements at tick 7.</p>
          <a class="project-button" href="/studio/labs/one-wall">Start guided lab</a>
        </section>
        <section aria-labelledby="project-import">
          <h2 id="project-import">Import a project</h2>
          <p>Open a portable checkpoint as a new local project. Existing projects are not changed.</p>
          <form class="project-fields" method="post" action="/studio/projects/import" enctype="multipart/form-data">
            <input type="hidden" name="_csrf_token" value={@csrf} />
            <label>Project name <input name="name" type="text" maxlength="160" required /></label>
            <label>Portable JSON <input name="file" type="file" accept=".json,application/json" required /></label>
            <button type="submit" class="project-button">Import copy</button>
          </form>
        </section>
      </aside>
    </div>
    """
  end

  defp project_list(assigns) do
    ~H"""
    <ul class="project-rows">
      <li :for={item <- @items}>
        <%= if item.status == :unavailable do %>
          <div>
            <strong>Unavailable project</strong>
            <p class="project-muted"><%= item.error.message %></p>
          </div>
        <% else %>
          <% action = if(item.autosave_revision, do: "Review", else: "Open") %>
          <div>
            <strong><%= item.name %></strong>
            <p class="project-muted">
              <span :if={item.saved_revision}>Saved revision <%= item.saved_revision %></span>
              <span :if={!item.saved_revision}>Not manually saved</span>
              <span :if={item.autosave_revision}> · Recovery revision <%= item.autosave_revision %></span>
            </p>
          </div>
          <a
            class="project-button"
            href={if(@recent && !item.autosave_revision, do: bench_path(item.id), else: project_path(item.id))}
            aria-label={"#{action} #{item.name}"}
          ><%= action %></a>
        <% end %>
      </li>
    </ul>
    """
  end

  defp project(assigns) do
    diff = RecoveryDiff.between(assigns.versions.saved, assigns.versions.autosave)
    assigns = assign(assigns, :diff, diff)

    ~H"""
    <p class="project-muted"><a href="/studio/projects">Projects</a> / <%= display_name(@versions) %></p>
    <div class="project-heading">
      <h1><%= display_name(@versions) %></h1>
      <div :if={readable?(@versions.saved)} class="project-actions">
        <a class={["project-button", !@versions.autosave && "is-primary"]} href={bench_path(@id)}>Open saved project</a>
        <a class="project-button" href={export_path(@id, @versions.saved.revision)}>Export saved JSON</a>
      </div>
    </div>
    <section aria-labelledby="project-versions">
      <h2 id="project-versions"><%= if(@versions.autosave, do: "Compare before recovering", else: "Project versions") %></h2>
      <p :if={@versions.autosave}>Recovery makes a separate project. Your original and its recovery copy stay as they are.</p>
      <div class="project-version-grid">
        <.preview label="Manual save" version={@versions.saved} />
        <.preview :if={@versions.autosave} label="Newest autosave" version={@versions.autosave} />
      </div>
      <.changes :if={@versions.autosave} diff={@diff} />
      <.recover_form :if={readable?(@versions.autosave)} id={@id} source="autosave" label="Recover as copy" version={@versions.autosave} csrf={@csrf} />
    </section>
    <section :if={@versions.backup} aria-labelledby="project-backup">
      <h2 id="project-backup">Previous manual save</h2>
      <.preview label="Backup" version={@versions.backup} />
      <.recover_form :if={readable?(@versions.backup)} id={@id} source="backup" label="Restore backup as copy" version={@versions.backup} csrf={@csrf} />
    </section>
    <details class="project-local-id">
      <summary>Local project ID</summary>
      <code><%= @id %></code>
    </details>
    """
  end

  defp changes(assigns) do
    ~H"""
    <p :if={@diff.note} class="project-muted"><%= @diff.note %></p>
    <table :if={@diff.changes != []} class="project-recovery-table">
      <caption>Changed inputs for the selected case</caption>
      <thead><tr><th scope="col">Input</th><th scope="col">Manual save</th><th scope="col">Autosave</th></tr></thead>
      <tbody>
        <tr :for={{label, saved, draft} <- @diff.changes}>
          <th scope="row"><%= label %></th>
          <td><%= saved %></td>
          <td><%= draft %></td>
        </tr>
      </tbody>
    </table>
    <p :if={@diff.changes != []} class="project-muted">
      Values are shown to six decimal places at most. Portable JSON keeps full precision.
    </p>
    <p :if={@diff.different_ticks} class="project-muted">
      The checkpoints are at different ticks. Position differences may reflect motion between observations.
    </p>
    <p :if={@diff.remaining > 0} class="project-muted"><%= @diff.remaining %> more changed inputs not shown.</p>
    """
  end

  defp display_name(%{saved: %{snapshot: %{name: name}}}), do: name
  defp display_name(%{autosave: %{snapshot: %{name: name}}}), do: name
  defp display_name(_), do: "Unavailable project"

  defp preview(%{version: nil} = assigns) do
    ~H"""
    <div class="project-version">
      <h3><%= @label %></h3>
      <p class="project-muted">No manual save was made.</p>
    </div>
    """
  end

  defp preview(%{version: %{error: _error}} = assigns) do
    ~H"""
    <div class="project-version">
      <h3><%= @label %> · revision <%= @version.revision %></h3>
      <p class="project-warning" role="alert"><%= @version.error.message %></p>
    </div>
    """
  end

  defp preview(%{version: version} = assigns) do
    {:ok, item} = Project.case_for(version.snapshot.project, nil)
    assigns = assign(assigns, :item, item)

    ~H"""
    <div class="project-version">
      <h3><%= @label %> · revision <%= @version.revision %></h3>
      <dl>
        <div><dt>Case</dt><dd><%= @item.id %></dd></div>
        <div><dt>Scenario</dt><dd><%= @item.settings.scenario %></dd></div>
        <div><dt>Checkpoint</dt><dd>Tick <%= @item.settings.tick %> · receiver <%= @item.receiver_id %></dd></div>
        <div><dt>Walls</dt><dd><%= map_size(@item.checkpoint.world.walls) %></dd></div>
        <div><dt>Effective seed</dt><dd><%= @item.expected["effective_seed"] %></dd></div>
        <div><dt>Recorded DSP</dt><dd><%= @item.provenance["engine"] %></dd></div>
        <div><dt>Notes</dt><dd class="project-notes-preview"><%= empty_notes(@version.snapshot.notes) %></dd></div>
      </dl>
    </div>
    """
  end

  defp readable?(%{snapshot: _}), do: true
  defp readable?(_), do: false

  defp empty_notes(""), do: "No notes"
  defp empty_notes(notes), do: notes

  defp recover_form(assigns) do
    ~H"""
    <form class="project-recovery-form project-fields" method="post" action={"#{project_path(@id)}/recover"}>
      <input type="hidden" name="_csrf_token" value={@csrf} />
      <input type="hidden" name="source" value={@source} />
      <input type="hidden" name="revision" value={@version.revision} />
      <label>
        Name for the separate project
        <input type="text" name="name" placeholder="Recovered project" maxlength="160" required />
      </label>
      <button type="submit" class="project-button is-primary"><%= @label %></button>
    </form>
    """
  end
end
