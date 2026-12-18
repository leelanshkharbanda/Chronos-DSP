defmodule ChronosWeb.SimLiveLinkHUDTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers, only: [pause_and_drain: 1]

  test "server HTML keeps the HUD dot in sync before chart JS and across frame patches", %{
    conn: conn
  } do
    html = conn |> get("/?link_budget=normalized") |> html_response(200)

    assert [_dot] =
             Floki.find(
               Floki.parse_document!(html),
               "[data-hud-dot].is-neutral[data-status=neutral]"
             )

    {:ok, view, _html} = live(build_conn(), "/?seed=1")
    pause_and_drain(view)
    render_click(view, "reset")

    assert has_element?(view, "[data-hud-dot].is-warn[data-status=warn]")
    render_change(view, "link_budget", %{"value" => "normalized"})
    assert has_element?(view, "[data-hud-dot].is-neutral[data-status=neutral]")
    render_click(view, "step")
    assert has_element?(view, "[data-hud-dot].is-neutral[data-status=neutral]")
    render_change(view, "link_budget", %{"value" => "absolute"})
    assert has_element?(view, "[data-hud-dot].is-warn[data-status=warn]")
  end
end
