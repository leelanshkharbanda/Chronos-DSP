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
    test "modes are normalized and physical, defaulting to normalized" do
      assert ApiParams.link_budget_modes() == [:normalized, :physical]
      assert ApiParams.default_link_budget() == :normalized
    end

    test "accepts the mode as a string or an atom" do
      assert {:ok, :normalized} = ApiParams.validate_link_budget("normalized")
      assert {:ok, :physical} = ApiParams.validate_link_budget("physical")
      assert {:ok, :normalized} = ApiParams.validate_link_budget(:normalized)
      assert {:ok, :physical} = ApiParams.validate_link_budget(:physical)
    end

    test "rejects anything else uniformly" do
      for value <- ["", "Normalized", "PHYSICAL", "bogus", :bogus, nil, 1, true] do
        assert {:error, message} = ApiParams.validate_link_budget(value)
        assert message == "link_budget must be one of: normalized, physical"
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
