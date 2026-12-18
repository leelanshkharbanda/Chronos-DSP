defmodule ChronosWeb.StudioController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]
  use Phoenix.Component

  def show(conn, _params) do
    assigns = %{local_projects?: ChronosWeb.LocalProjects.local_request?(conn)}
    html(conn, entry(assigns) |> Phoenix.HTML.Safe.to_iodata())
  end

  defp entry(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Chronos Studio · Start</title>
        <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
        <link rel="stylesheet" href="/assets/app.css" />
      </head>
      <body class="studio-entry">
        <header class="studio-entry-header">
          <strong>Chronos Studio</strong>
          <span>Wireless propagation lab</span>
        </header>
        <main id="studio-start" class="studio-entry-main">
          <h1>Start a session</h1>
          <div class="studio-entry-layout">
            <section class="studio-entry-session" aria-labelledby="studio-workbench-title">
              <h2 id="studio-workbench-title"><%= if @local_projects?, do: "Projects", else: "Workbench" %></h2>
              <%= if @local_projects? do %>
                <p>Start a project, reopen a saved measurement or recover an interrupted draft. Projects stay on this computer.</p>
                <a id="open-local-projects" class="studio-entry-link is-primary" href="/studio/projects">
                  Open projects <span aria-hidden="true">→</span>
                </a>
              <% else %>
                <p>Open the simulator, choose a scene or import a configuration from Config.</p>
                <a id="open-workbench" class="studio-entry-link" href="/">Open workbench <span aria-hidden="true">→</span></a>
              <% end %>
            </section>
            <section class="studio-entry-lab" aria-labelledby="studio-entry-lab-title">
              <div class="studio-entry-diagram">
                <svg
                  viewBox="0 0 480 194"
                  role="img"
                  aria-label="Schematic of a transmitter and receiver separated by a concrete wall"
                >
                  <path class="studio-entry-grid" d="M23 125 369 48 462 107 115 182Z M50 143l346-78m-315 95 345-78 M89 110l91 58m-22-74 91 58m-22-73 91 57m-23-72 92 57" />
                  <path class="studio-entry-wall" d="M209 49 248 73v66l-39-24Z" />
                  <path class="studio-entry-path" d="M140 119 359 93" />
                  <circle class="studio-entry-node" cx="140" cy="119" r="7" />
                  <rect class="studio-entry-node" x="352" y="86" width="14" height="14" rx="2" />
                  <text x="107" y="106">TX</text>
                  <text x="374" y="86">RX</text>
                </svg>
              </div>
              <div class="studio-entry-lab-copy">
                <span class="studio-entry-label">Guided lab 01</span>
                <h2 id="studio-entry-lab-title">One wall, same tick</h2>
                <p>Pin the open field, add a concrete wall, then compare without advancing the clock.</p>
                <a id="start-wall-lab" class="studio-entry-link is-primary" href="/studio/labs/one-wall">
                  Start at tick 7 <span aria-hidden="true">→</span>
                </a>
              </div>
            </section>
          </div>
          <a id="open-saved-labs" class="studio-entry-link" href="/studio/labs">
            Browse saved labs <span aria-hidden="true">→</span>
          </a>
        </main>
      </body>
    </html>
    """
  end
end
