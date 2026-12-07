defmodule ChronosWeb.VendorAssetsTest do
  @moduledoc """
  Pins the vendored three.js r185 artifacts (#72): the files exist, the
  module/core pair stays consistent, the license ships, and the vendor README
  records exactly what was fetched. Static-asset checks only; there is no JS
  test harness.
  """
  use ExUnit.Case, async: true

  @vendor "priv/static/vendor"

  test "vendored three.js r185 files are present and non-empty" do
    for file <-
          ~w(three.module.min.js three.core.min.js OrbitControls.js ViewHelper.js CSS2DRenderer.js THREE-LICENSE.txt) do
      path = Path.join(@vendor, file)
      assert File.exists?(path), "missing vendored asset #{path}"
      assert File.stat!(path).size > 0
    end
  end

  test "the module entry imports the vendored core file" do
    module = File.read!(Path.join(@vendor, "three.module.min.js"))

    assert module =~ ~s(from"./three.core.min.js")
    assert File.exists?(Path.join(@vendor, "three.core.min.js"))
  end

  test "the three.js license is the MIT text" do
    license = File.read!(Path.join(@vendor, "THREE-LICENSE.txt"))

    assert license =~ "The MIT License"
    assert license =~ "Permission is hereby granted"
  end

  test "the vendor README records every artifact with URL, size, and sha256" do
    readme = File.read!(Path.join(@vendor, "README.md"))

    for {file, url, sha} <- [
          {"three.module.min.js", "https://unpkg.com/three@0.185.0/build/three.module.min.js",
           "86bcee248b64f44bcfc23c331ae74619061957d59cab040171dcb6fb5900beb6"},
          {"three.core.min.js", "https://unpkg.com/three@0.185.0/build/three.core.min.js",
           "0e9dd2793e01d0d9eb4f2ab00b4ffcdd4488275ebebee5c31fa8d347bc29f0bf"},
          {"OrbitControls.js",
           "https://unpkg.com/three@0.185.0/examples/jsm/controls/OrbitControls.js",
           "faabb4e8dfd9235ee4a9fd7c9a3d75f90f1689dbd4944bd6fd32117dacec5f93"},
          {"ViewHelper.js", "https://unpkg.com/three@0.185.0/examples/jsm/helpers/ViewHelper.js",
           "3572685243e0e532c09bb7498d5802459ddabf2d8ef41450f4013e78faba1ddf"},
          {"CSS2DRenderer.js",
           "https://unpkg.com/three@0.185.0/examples/jsm/renderers/CSS2DRenderer.js",
           "dc5f4c5075a3a330b7e679da943343dd86a0f2d745422194b5287e48d7204197"},
          {"THREE-LICENSE.txt", "https://unpkg.com/three@0.185.0/LICENSE",
           "8b378ebe60e2fe500158cb0ac71cb5e8b7d92953c2abcc63a0eb90499653b5bc"}
        ] do
      assert readme =~ file
      assert readme =~ url
      assert readme =~ sha
    end

    # Recorded sizes are exact byte counts.
    for {file, size} <- [
          {"three.module.min.js", 365_552},
          {"three.core.min.js", 385_390},
          {"OrbitControls.js", 40_504},
          {"ViewHelper.js", 12_826},
          {"CSS2DRenderer.js", 7_384},
          {"THREE-LICENSE.txt", 1_081}
        ] do
      assert File.stat!(Path.join(@vendor, file)).size == size
    end
  end
end
