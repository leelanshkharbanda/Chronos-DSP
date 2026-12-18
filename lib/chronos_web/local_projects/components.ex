defmodule ChronosWeb.LocalProjects.Components do
  @moduledoc false
  use Phoenix.Component

  alias Chronos.Project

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
          <.index :if={@kind == :index} items={@items} csrf={@csrf} />
          <.project :if={@kind == :project} id={@id} versions={@versions} csrf={@csrf} />
          <a :if={@kind == :error} href="/studio/projects">Back to projects</a>
        </main>
      </body>
    </html>
    """
  end

  defp index(assigns) do
    assigns =
      assigns
      |> assign(:recent, Enum.filter(assigns.items, & &1[:saved_revision]) |> Enum.take(5))
      |> assign(:interrupted, Enum.filter(assigns.items, & &1[:autosave_revision]))

    ~H"""
    <div class="project-heading">
      <h1>Projects</h1>
      <div class="project-actions">
        <a class="project-button is-primary" id="project-new" href="/studio/projects/new">New project</a>
        <a class="project-button" href="#project-open">Open</a>
        <a class="project-button" href="#project-recover">Recover</a>
      </div>
    </div>
    <div class="project-spine">
      <div>
        <section aria-labelledby="project-recent">
          <h2 id="project-recent">Recent saves</h2>
          <p :if={@recent == []} class="project-muted">Your latest manual saves will appear here.</p>
          <.project_list :if={@recent != []} items={@recent} recent={true} />
        </section>
        <section aria-labelledby="project-open">
          <h2 id="project-open">All projects</h2>
          <p :if={@items == []} class="project-muted">No local projects yet.</p>
          <.project_list :if={@items != []} items={@items} recent={false} />
        </section>
        <section aria-labelledby="project-recover">
          <h2 id="project-recover">Recover</h2>
          <p :if={@interrupted == []} class="project-muted">No interrupted drafts to review.</p>
          <.project_list :if={@interrupted != []} items={@interrupted} recent={false} />
        </section>
      </div>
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
        <div :if={item.status == :unavailable}>
          <strong>Unavailable project</strong>
          <p class="project-muted"><%= item.error.message %></p>
        </div>
        <div :if={item.status != :unavailable}>
          <strong><%= item.name %></strong>
          <p class="project-muted">
            <span :if={item.saved_revision}>Saved revision <%= item.saved_revision %></span>
            <span :if={!item.saved_revision}>Not manually saved</span>
            <span :if={item.autosave_revision}> · Recovery revision <%= item.autosave_revision %></span>
          </p>
        </div>
        <a
          :if={item.status != :unavailable}
          class="project-button"
          href={if(@recent && !item.autosave_revision, do: bench_path(item.id), else: project_path(item.id))}
          aria-label={"Open #{item.name}"}
        ><%= if(item.autosave_revision, do: "Review", else: "Open") %></a>
      </li>
    </ul>
    """
  end

  defp project(assigns) do
    ~H"""
    <p class="project-muted"><a href="/studio/projects">Projects</a> / <%= display_name(@versions) %></p>
    <div class="project-heading">
      <h1><%= display_name(@versions) %></h1>
      <div :if={readable?(@versions.saved)} class="project-actions">
        <a class="project-button is-primary" href={bench_path(@id)}>Open saved project</a>
        <a class="project-button" href={export_path(@id, @versions.saved.revision)}>Export saved JSON</a>
      </div>
    </div>
    <p class="project-muted">Local ID <code><%= @id %></code></p>
    <section aria-labelledby="project-versions">
      <h2 id="project-versions"><%= if(@versions.autosave, do: "Compare before recovering", else: "Project versions") %></h2>
      <p :if={@versions.autosave}>Recovery makes a separate project. Your original and its recovery copy stay as they are.</p>
      <div class="project-version-grid">
        <.preview label="Manual save" version={@versions.saved} />
        <.preview :if={@versions.autosave} label="Newest autosave" version={@versions.autosave} />
      </div>
      <.recover_form :if={readable?(@versions.autosave)} id={@id} source="autosave" label="Recover as copy" version={@versions.autosave} csrf={@csrf} />
    </section>
    <section :if={@versions.backup} aria-labelledby="project-backup">
      <h2 id="project-backup">Previous manual save</h2>
      <.preview label="Backup" version={@versions.backup} />
      <.recover_form :if={readable?(@versions.backup)} id={@id} source="backup" label="Restore backup as copy" version={@versions.backup} csrf={@csrf} />
    </section>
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
