defmodule ChronosWeb.SimLiveSelectedShareTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers, only: [assigns: 1, pause_and_drain: 1]

  test "bare and legacy URLs play, but a fresh versioned zero tick starts paused" do
    for url <- ["/", "/?tick=0", "/?scenario=open_field"] do
      {:ok, view, _html} = live(build_conn(), url)
      assert assigns(view).running, url
    end

    for url <- ["/?settings_version=1", "/?settings_version=1&tick=0"] do
      {:ok, view, _html} = live(build_conn(), url)
      assert_stays_paused_at_zero(view)
    end
  end

  test "an edited zero-tick copy marks selection and both old and current links keep the edited frame" do
    {:ok, view, _html} = live(build_conn(), "/?scenario=open_field")
    pause_and_drain(view)
    render_click(view, "reset")
    render_click(view, "add_wall")
    selected = assigns(view).frame
    assert [_wall] = selected.walls
    assert selected.tick == 0

    render_click(view, "copy_share_url")
    assert_push_event(view, "copy_share_url", %{url: url})
    query = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert %{"settings_version" => "1", "tick" => "0", "world" => _encoded} = query

    for shared <- [url, "/?" <> URI.encode_query(Map.delete(query, "tick"))] do
      {:ok, restored, _html} = live(build_conn(), shared)
      assert_stays_paused_at_zero(restored)
      frame = assigns(restored).frame
      assert frame.nodes == selected.nodes
      assert frame.walls == selected.walls
      assert frame.bounds == selected.bounds
      assert frame.dsp == selected.dsp
    end
  end

  test "Copy can patch the current URL without pausing or rewinding a playing source" do
    {:ok, view, _html} = live(build_conn(), "/")
    pid = assigns(view).sim
    send(view.pid, :tick)
    before = assigns(view).frame.tick

    render_click(view, "copy_share_url")
    assert_push_event(view, "copy_share_url", %{url: url})
    assert_patch(view, url)
    assert assigns(view).running
    assert assigns(view).sim == pid
    assert assigns(view).frame.tick >= before

    {:ok, copied, _html} = live(build_conn(), url)
    refute assigns(copied).running
    copied_tick = assigns(copied).frame.tick
    assert copied_tick >= before

    send(view.pid, :tick)
    assert assigns(view).frame.tick > copied_tick
    render_patch(view, url)
    refute assigns(view).running
    assert assigns(view).frame.tick == copied_tick
  end

  defp assert_stays_paused_at_zero(view) do
    refute assigns(view).running
    assert assigns(view).frame.tick == 0
    send(view.pid, :tick)
    assert assigns(view).frame.tick == 0
  end
end
