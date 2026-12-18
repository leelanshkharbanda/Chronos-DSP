defmodule ChronosWeb.StudioComparisonTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  @fixture Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  @tag :tmp_dir
  test "the guided HTML comparison matches both selected headless exports", %{
    conn: conn,
    tmp_dir: tmp
  } do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    render_click(element(view, "#wall-lab-pin"))
    render_click(element(view, "#wall-lab-add"))
    render_click(element(view, "#wall-lab-compare"))

    assert has_element?(view, "#bench-comparison-title", "What changed?")
    assert has_element?(view, "#bench-input-comparison [data-input=wall] [data-changed=true]")
    assert has_element?(view, "#bench-path-summary [data-path-side=baseline]", "1")
    assert has_element?(view, "#bench-path-summary [data-path-side=variant]", "2")
    refute has_element?(view, "#bench-power-comparison [data-quantity=path_count]")

    for {case_id, side} <- [{"baseline", "baseline"}, {"concrete-wall", "variant"}] do
      output = Path.join(tmp, case_id <> ".json")
      assert :ok = Chronos.CLI.run([@fixture, "--variant", case_id, "--output", output])

      assert %{"observations" => [%{"frame" => %{"metrics" => %{"radio" => radio}}}]} =
               output |> File.read!() |> Jason.decode!()

      for property <-
            ~w(path_power_sum expected_clean_signal_power observed_block_power expected_noise_power) do
        expected = :erlang.float_to_binary(radio[property], decimals: 2) <> " dBm"

        assert has_element?(
                 view,
                 "#bench-power-comparison [data-quantity=#{property}] td[data-side=#{side}]",
                 expected
               )
      end
    end

    assert has_element?(view, "[data-quantity=path_power_sum] td[data-side=delta]", "-13.29 dB")

    assert has_element?(
             view,
             "[data-quantity=observed_block_power] td[data-side=delta]",
             "-10.04 dB"
           )

    assert has_element?(
             view,
             "[data-quantity=expected_noise_power] td[data-side=delta]",
             "0.00 dB"
           )
  end

  test "different link-budget units retain each value's unit and withhold deltas", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    render_click(element(view, "#wall-lab-pin"))
    render_click(element(view, "#wall-lab-add"))
    render_change(view, "link_budget", %{"value" => "normalized"})
    render_click(element(view, "#bench-open-compare"))

    assert has_element?(view, "#bench-comparison-warning", "Link budget")
    assert has_element?(view, "[data-quantity=path_power_sum] td[data-side=baseline]", "dBm")
    assert has_element?(view, "[data-quantity=path_power_sum] td[data-side=variant]", "relative")
    refute has_element?(view, "[data-quantity=path_power_sum] td[data-side=variant]", "dBm")
    assert has_element?(view, "[data-quantity=path_power_sum] td[data-side=delta]", "—")
  end

  test "either comparison case reopens with its exact state and its own history", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/labs/one-wall")
    baseline = assigns(view).frame
    render_click(element(view, "#wall-lab-pin"))
    render_click(view, "view_mode", %{"mode" => "top_down"})
    render_click(element(view, "#wall-lab-add"))
    variant = assigns(view).frame
    render_click(element(view, "#wall-lab-compare"))

    refute has_element?(view, "#bench-transport")

    render_click(
      element(view, ~s(button[phx-click="bench_open_case"][phx-value-side="baseline"]))
    )

    assert assigns(view).frame == baseline
    assert assigns(view).view_mode == "three_d"
    refute assigns(view).running

    render_click(element(view, "#bench-open-compare"))
    render_click(element(view, ~s(button[phx-click="bench_open_case"][phx-value-side="variant"])))
    assert assigns(view).frame == variant
    assert assigns(view).view_mode == "top_down"
    assert assigns(view).scene_dirty
    refute assigns(view).running

    render_click(element(view, "#wall-lab-undo"))
    assert assigns(view).frame == baseline
    refute assigns(view).scene_dirty
  end
end
