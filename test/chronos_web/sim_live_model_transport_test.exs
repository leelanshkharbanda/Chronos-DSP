defmodule ChronosWeb.SimLiveModelTransportTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers, only: [assigns: 1]

  alias Chronos.{Project, RunState}
  alias Chronos.Channel.Version

  @fixture Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup do
    {:ok, project} = Project.read(@fixture)
    {:ok, item} = Project.case_for(project, "baseline")
    {:ok, %{frame: published}} = Project.render(project, item.id)
    %{settings: item.settings, expected: published}
  end

  test "old versionless Studio experiment URL replays the moving v1 reference", %{
    settings: v1,
    expected: expected
  } do
    old = v1 |> RunState.to_selected_query() |> Map.delete("model_version")
    {:ok, view, _html} = live(build_conn(), "/?" <> URI.encode_query(old))
    assert_frozen_reference(view, expected)
  end

  test "Copy and text preserve a moving v1 selection in separate Studio windows", %{
    settings: v1,
    expected: expected
  } do
    selected = RunState.to_selected_query(v1)
    assert selected["model_version"] == Version.legacy()
    {:ok, original, _html} = live(build_conn(), "/?" <> URI.encode_query(selected))
    assert_frozen_reference(original, expected)

    render_click(original, "copy_share_url")
    assert_push_event(original, "copy_share_url", %{url: copied})
    {:ok, replayed, _html} = live(build_conn(), copied)
    assert_frozen_reference(replayed, expected)

    exported = assigns(original).config_text
    assert exported =~ "model_version=chronos-propagation-1"
    old_config = Regex.replace(~r/^model_version=.*\n/m, exported, "")

    for text <- [exported, old_config] do
      {:ok, imported, _html} = live(build_conn(), "/")
      render_submit(imported, "import_config", %{"config" => text})
      assert_frozen_reference(imported, expected)
    end
  end

  test "bare new Studio stays current, while new exports and bad models are explicit" do
    {:ok, view, _html} = live(build_conn(), "/")
    assert assigns(view).frame.model_version == Version.current()
    assert assigns(view).running
    render_click(view, "copy_share_url")
    assert_push_event(view, "copy_share_url", %{url: copied})
    assert URI.decode_query(URI.parse(copied).query)["model_version"] == Version.current()
    assert assigns(view).running

    for bad <- ["future", "1", ""] do
      query = %{"model_version" => bad}
      assert {:error, error} = RunState.from_query(query)
      assert error =~ "model_version"
      assert {:error, error} = RunState.from_text("model_version=#{bad}\n")
      assert error =~ "model_version"
    end
  end

  defp assert_frozen_reference(view, expected) do
    refute assigns(view).running
    actual = assigns(view).frame
    assert actual.model_version == Version.legacy()
    assert actual.tick == expected.tick
    assert actual.paths == expected.paths
    assert actual.dsp == expected.dsp
  end
end
