defmodule ChronosWeb.Layouts do
  @moduledoc "Shared HTML shell for the dashboard."
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="color-scheme" content="dark" />
        <meta name="theme-color" content="#08090a" />
        <meta
          name="description"
          content="Chronos-DSP is a real-time wireless propagation simulator with an Elixir control plane and Rust DSP data plane."
        />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Chronos-DSP · Wireless propagation lab</title>
        <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
        <link rel="stylesheet" href="/assets/app.css" />
        <link rel="stylesheet" href="/assets/local_projects.css" />
        <link rel="stylesheet" href="/assets/local_sweeps.css" />
        <!-- Same-origin import map for the vendored three.js r185 escape
             hatch (#72). Import maps must precede any module script; the
             ThreeScene hook imports "three" lazily only when 3D is chosen. -->
        <script type="importmap">
          {
            "imports": {
              "three": "/assets/vendor/three.module.min.js"
            }
          }
        </script>
      </head>
      <body>
        <div id="toast" class="toast" role="status" aria-live="polite" aria-atomic="true"></div>
        <%= @inner_content %>

        <script src="/phoenix/phoenix.js"></script>
        <script src="/live/phoenix_live_view.js"></script>
        <script src="/assets/vendor/echarts.min.js"></script>
        <script type="module" src="/assets/app.js"></script>
      </body>
    </html>
    """
  end
end
