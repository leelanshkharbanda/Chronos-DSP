defmodule ChronosWeb.ApiParamsTest do
  @moduledoc """
  Shared validation rules for the editing panel (#35): attenuation override
  0..40 dB, z height -5..+5 m, and material ids restricted to the catalogue.
  """
  use ExUnit.Case, async: true

  alias Chronos.Material
  alias ChronosWeb.ApiParams

  describe "attenuation override" do
    test "range is 0..40 dB" do
      assert ApiParams.attenuation_range() == {0.0, 40.0}
    end

    test "accepts finite numbers in range, including the boundaries" do
      for value <- [0, 0.0, 40, 40.0, 12.5, 6] do
        assert {:ok, ^value} = ApiParams.validate_attenuation(value)
      end
    end

    test "rejects out-of-range, negative, non-finite-scale, and non-number values" do
      for value <- [-0.1, -1, 40.1, 1000, 1.0e308, "12", nil, :foo, true] do
        assert {:error, message} = ApiParams.validate_attenuation(value)
        assert message =~ "attenuation"
      end
    end
  end

  describe "z height" do
    test "range is -5..+5 m" do
      assert ApiParams.z_range() == {-5.0, 5.0}
    end

    test "accepts finite numbers in range, including the boundaries" do
      for value <- [-5, -5.0, 5, 5.0, 0, 2.5, -1.25] do
        assert {:ok, ^value} = ApiParams.validate_z(value)
      end
    end

    test "rejects out-of-range and non-number values" do
      for value <- [-5.01, 5.01, 100, -100, 1.0e308, "1", nil, :foo] do
        assert {:error, message} = ApiParams.validate_z(value)
        assert message =~ "z must"
      end
    end
  end

  describe "link budget" do
    test "modes are normalized, physical, and absolute, defaulting to absolute" do
      assert ApiParams.link_budget_modes() == [:normalized, :physical, :absolute]
      assert ApiParams.default_link_budget() == :absolute
    end

    test "accepts the mode as a string or an atom" do
      assert {:ok, :normalized} = ApiParams.validate_link_budget("normalized")
      assert {:ok, :physical} = ApiParams.validate_link_budget("physical")
      assert {:ok, :absolute} = ApiParams.validate_link_budget("absolute")
      assert {:ok, :normalized} = ApiParams.validate_link_budget(:normalized)
      assert {:ok, :physical} = ApiParams.validate_link_budget(:physical)
      assert {:ok, :absolute} = ApiParams.validate_link_budget(:absolute)
    end

    test "rejects anything else uniformly" do
      for value <- ["", "Normalized", "PHYSICAL", "bogus", :bogus, nil, 1, true] do
        assert {:error, message} = ApiParams.validate_link_budget(value)
        assert message == "link_budget must be one of: normalized, physical, absolute"
      end
    end

    test "noise figure, bandwidth, and cable loss validate against their ranges" do
      assert {:ok, 5.0} = ApiParams.validate_noise_figure(5)
      assert {:ok, zero} = ApiParams.validate_noise_figure(0.0)
      assert zero == 0.0
      assert {:ok, 100.0} = ApiParams.validate_noise_figure(100.0)
      assert {:ok, 20_000_000.0} = ApiParams.validate_bandwidth(20_000_000)
      assert {:ok, 2.0} = ApiParams.validate_cable_loss(2)

      for {fun, value} <- [
            {&ApiParams.validate_noise_figure/1, -0.1},
            {&ApiParams.validate_noise_figure/1, 100.1},
            {&ApiParams.validate_noise_figure/1, "5"},
            {&ApiParams.validate_noise_figure/1, nil},
            {&ApiParams.validate_bandwidth/1, 0.0},
            {&ApiParams.validate_bandwidth/1, 1.0e12 + 1.0},
            {&ApiParams.validate_bandwidth/1, "20e6"},
            {&ApiParams.validate_bandwidth/1, nil},
            {&ApiParams.validate_cable_loss/1, -0.1},
            {&ApiParams.validate_cable_loss/1, 1000.1},
            {&ApiParams.validate_cable_loss/1, "2"},
            {&ApiParams.validate_cable_loss/1, nil}
          ] do
        assert {:error, message} = fun.(value)
        assert is_binary(message)
      end
    end
  end

  describe "antenna gains" do
    test "range is -10..30 dBi, matching the physics module" do
      assert ApiParams.antenna_gain_range() == {-10.0, 30.0}
      assert ApiParams.antenna_gain_range() == Chronos.Channel.Physics.antenna_gain_range()
      assert ApiParams.default_antenna_gain() == 0.0
    end

    test "accepts finite numbers in range, including the boundaries" do
      for value <- [-10, -10.0, 0, 0.0, 7.5, 30, 30.0] do
        assert {:ok, gain} = ApiParams.validate_tx_gain(value)
        assert gain == value * 1.0
        assert {:ok, ^gain} = ApiParams.validate_rx_gain(value)
      end
    end

    test "rejects out-of-range and non-number values uniformly" do
      for value <- [-10.1, 30.1, 1000, -1000, "10", nil, :foo, true] do
        assert {:error, tx_message} = ApiParams.validate_tx_gain(value)
        assert tx_message == "tx_gain_dbi must be a number between -10.0 and 30.0 dBi"

        assert {:error, rx_message} = ApiParams.validate_rx_gain(value)
        assert rx_message == "rx_gain_dbi must be a number between -10.0 and 30.0 dBi"
      end
    end
  end

  describe "sample rate" do
    test "range and presets include the 48 kHz default and the high-rate mode" do
      assert ApiParams.sample_rate_range() == {1_000.0, 100_000_000.0}
      assert ApiParams.default_sample_rate() == 48_000.0
      assert ApiParams.sample_rate_presets() == [48_000.0, 10_000_000.0, 100_000_000.0]
    end

    test "accepts finite numbers in range, including the boundaries" do
      for value <- [1_000, 48_000, 10_000_000, 100_000_000, 99_999_999.5] do
        assert {:ok, rate} = ApiParams.validate_sample_rate(value)
        assert rate == value * 1.0
      end
    end

    test "rejects out-of-range and non-number values uniformly" do
      for value <- [0, -1, 999.9, 100_000_001, "48000", nil, :foo, true] do
        assert {:error, message} = ApiParams.validate_sample_rate(value)
        assert message == "sample_rate must be a number between 1000.0 and 100000000.0"
      end
    end
  end

  describe "cable loss default" do
    test "matches the physics default" do
      assert ApiParams.default_cable_loss_db() == 2.0
      assert ApiParams.default_cable_loss_db() == Chronos.Channel.Physics.default_cable_loss_db()
    end
  end

  describe "diffraction model" do
    test "models are knife_edge and utd, defaulting to knife_edge" do
      assert ApiParams.diffraction_models() == [:knife_edge, :utd]
      assert ApiParams.default_diffraction_model() == :knife_edge
    end

    test "accepts the model as a string or an atom" do
      assert {:ok, :knife_edge} = ApiParams.validate_diffraction_model("knife_edge")
      assert {:ok, :utd} = ApiParams.validate_diffraction_model("utd")
      assert {:ok, :knife_edge} = ApiParams.validate_diffraction_model(:knife_edge)
      assert {:ok, :utd} = ApiParams.validate_diffraction_model(:utd)
    end

    test "rejects anything else uniformly" do
      for value <- ["", "Knife_edge", "UTD", "knife-edge", "bogus", :bogus, nil, 1, true] do
        assert {:error, message} = ApiParams.validate_diffraction_model(value)
        assert message == "diffraction_model must be one of: knife_edge, utd"
      end
    end
  end

  describe "max bounces" do
    test "defaults to 2" do
      assert ApiParams.default_max_bounces() == 2
    end

    test "accepts integers between 1 and 4" do
      for value <- [1, 2, 3, 4] do
        assert {:ok, ^value} = ApiParams.validate_max_bounces(value)
      end
    end

    test "rejects values above 4" do
      for value <- [5, 100] do
        assert {:error, message} = ApiParams.validate_max_bounces(value)
        assert message == "max_bounces must be an integer between 1 and 4"
      end
    end

    test "rejects zero, negatives, floats, and non-numbers uniformly" do
      for value <- [0, -1, -100, 0.0, 1.5, 2.0, "2", nil, :foo, true] do
        assert {:error, message} = ApiParams.validate_max_bounces(value)
        assert message == "max_bounces must be an integer between 1 and 4"
      end
    end
  end

  describe "channel model" do
    test "profiles match the statistical TDL catalogue, defaulting to geometric" do
      assert ApiParams.channel_model_profiles() ==
               [:indoor_a, :indoor_b, :pedestrian_a, :vehicular_a]

      assert ApiParams.channel_model_profiles() == Chronos.Channel.StatisticalTDL.profiles()
      assert ApiParams.default_channel_model() == :geometric
    end

    test "accepts geometric as a string or an atom" do
      assert {:ok, :geometric} = ApiParams.validate_channel_model("geometric")
      assert {:ok, :geometric} = ApiParams.validate_channel_model(:geometric)
    end

    test "accepts statistical profiles with colon or slash separators" do
      for profile <- ApiParams.channel_model_profiles() do
        name = Atom.to_string(profile)

        assert {:ok, {:statistical, ^profile}} =
                 ApiParams.validate_channel_model("statistical:" <> name)

        assert {:ok, {:statistical, ^profile}} =
                 ApiParams.validate_channel_model("statistical/" <> name)

        assert {:ok, {:statistical, ^profile}} =
                 ApiParams.validate_channel_model({:statistical, profile})
      end
    end

    test "rejects unknown profiles and malformed values uniformly" do
      expected =
        "channel_model must be \"geometric\" or \"statistical:<profile>\" " <>
          "(indoor_a, indoor_b, pedestrian_a, vehicular_a)"

      for value <- [
            "",
            "Geometric",
            "GEOMETRIC",
            "bogus",
            "statistical",
            "statistical:",
            "statistical:bogus",
            "statistical/bogus",
            "statistical:indoor_a:extra",
            "statistical/indoor_a/extra",
            ":geometric",
            :bogus,
            {:statistical, :bogus},
            {:bogus, :indoor_a},
            nil,
            1,
            true
          ] do
        assert {:error, ^expected} = ApiParams.validate_channel_model(value)
      end
    end
  end

  describe "material id" do
    test "accepts every catalogue id as string or atom and returns the atom" do
      for id <- Material.ids() do
        assert {:ok, ^id} = ApiParams.validate_material(id)
        assert {:ok, ^id} = ApiParams.validate_material(Atom.to_string(id))
      end

      assert length(Material.ids()) == 11
    end

    test "rejects unknown ids instead of defaulting to concrete" do
      for value <- ["unobtainium", "", "Concrete", nil, 123, :vibranium] do
        assert {:error, message} = ApiParams.validate_material(value)
        assert message =~ "catalogue"
      end
    end
  end
end
