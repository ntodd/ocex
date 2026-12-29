defmodule OCEx.SweptVolumeTest do
  use ExUnit.Case, async: true
  import OCEx.TestHelpers

  defp assert_same_material(actual, expected) do
    assert_valid(actual)
    assert_in_delta volume(ok(OCEx.cut(actual, expected))), 0, 1.0e-6
    assert_in_delta volume(ok(OCEx.cut(expected, actual))), 0, 1.0e-6
  end

  test "an oblique sweep includes the entire path without changing the source" do
    box = ok(OCEx.box(2, 3, 4))
    before = ok(OCEx.to_brep(box))
    swept = ok(OCEx.swept_volume(box, {-12, 9, 20}))
    assert_valid(swept)
    assert [_] = ok(OCEx.solids(swept))
    assert_in_delta volume(swept), 24 + 12 * 12 + 9 * 8 + 20 * 6, 1.0e-6
    close_point(ok(OCEx.center_of_mass(swept)), {-5, 6, 12})

    for shift <- [{0, 0, 0}, {-4, 3, 20 / 3}, {-12, 9, 20}] do
      pose = ok(OCEx.translate(box, shift))
      assert_in_delta volume(ok(OCEx.cut(pose, swept))), 0, 1.0e-6
    end

    assert ok(OCEx.to_brep(box)) == before
  end

  test "nearly tangent motion retains the small signed transverse component" do
    box = ok(OCEx.box(3, 4, 5))

    for dy <- [-0.001, 0.001] do
      swept = ok(OCEx.swept_volume(box, {20, dy, 0}))
      assert_valid(swept)
      assert_in_delta volume(swept), 23 * 4 * 5 + abs(dy) * 3 * 5, 1.0e-6
      close_point(ok(OCEx.center_of_mass(swept)), {11.5, 2 + dy / 2, 2.5})
    end
  end

  test "a sideways cylinder makes a stadium with cylindrical end walls" do
    cylinder = ok(OCEx.cylinder(2, 7))
    swept = ok(OCEx.swept_volume(cylinder, {10, 0, 0}))
    bridge = ok(OCEx.box(10, 4, 7)) |> OCEx.translate({0, -2, 0}) |> ok()
    tip = ok(OCEx.translate(cylinder, {10, 0, 0}))
    assert_same_material(swept, ok(OCEx.fuse_many(bridge, [cylinder, tip])))
    assert_in_delta volume(swept), 7 * (4 * :math.pi() + 40), 1.0e-6

    # OCCT can split a cylindrical wall at its periodic parameter boundary.
    walls =
      for face <- ok(OCEx.faces(swept)),
          info = ok(OCEx.face_info(face)),
          info.type == :cylinder do
        assert_in_delta info.radius, 2, 1.0e-7
        info.area
      end

    assert_in_delta Enum.sum(walls), 2 * :math.pi() * 2 * 7, 1.0e-6
  end

  test "an oblique sphere sweep is a capsule with two hemispherical ends" do
    sphere = ok(OCEx.sphere(3)) |> OCEx.translate({-4, 1, 2}) |> ok()
    swept = ok(OCEx.swept_volume(sphere, {3, -4, 12}))
    assert_valid(swept)
    assert [_] = ok(OCEx.solids(swept))
    assert_in_delta volume(swept), :math.pi() * (36 + 9 * 13), 1.0e-6
    assert_in_delta ok(OCEx.area(swept)), :math.pi() * (36 + 6 * 13), 1.0e-6
    close_point(ok(OCEx.center_of_mass(swept)), {-2.5, -1, 8})
  end

  test "an axial sweep leaves an annular through hole open along the entire path" do
    ring = ok(OCEx.cut(ok(OCEx.cylinder(5, 3)), ok(OCEx.cylinder(2, 3))))
    swept = ok(OCEx.swept_volume(ring, {0, 0, -8}))
    assert_valid(swept)
    assert_in_delta volume(swept), 11 * :math.pi() * (25 - 4), 1.0e-6
    bore = ok(OCEx.cylinder(2, 11)) |> OCEx.translate({0, 0, -8}) |> ok()
    assert_in_delta volume(ok(OCEx.common(swept, bore))), 0, 1.0e-7
    close_point(ok(OCEx.center_of_mass(swept)), {0, 0, -2.5})
  end

  test "a wide foot sweeps the undercut beneath the moving narrow stem" do
    foot = ok(OCEx.box(9, 6, 2))
    stem = ok(OCEx.box(3, 6, 5)) |> OCEx.translate({2, 0, 2}) |> ok()
    stepped = ok(OCEx.fuse(foot, stem))
    swept = ok(OCEx.swept_volume(stepped, {0, 0, 8}))
    tip = ok(OCEx.translate(stem, {0, 0, 8}))
    assert_same_material(swept, ok(OCEx.fuse(ok(OCEx.box(9, 6, 10)), tip)))
  end

  test "a reentrant notch narrows by the travel and closes only after crossing the gap" do
    blank = ok(OCEx.box(10, 8, 3))
    slot = ok(OCEx.box(4, 5, 5)) |> OCEx.translate({3, 4, -1}) |> ok()
    notched = ok(OCEx.cut(blank, slot))
    remaining = ok(OCEx.box(2, 5, 5)) |> OCEx.translate({5, 4, -1}) |> ok()
    expected = ok(OCEx.cut(ok(OCEx.box(12, 8, 3)), remaining))
    assert_same_material(ok(OCEx.swept_volume(notched, {2, 0, 0})), expected)
    assert_same_material(ok(OCEx.swept_volume(notched, {6, 0, 0})), ok(OCEx.box(16, 8, 3)))
  end

  test "a compound merges overlapping paths once and preserves disconnected material" do
    block = ok(OCEx.box(2, 3, 4))
    overlapping = ok(OCEx.translate(block, {-1, 0, 0}))
    ahead = ok(OCEx.translate(block, {5, 0, 0}))
    separate = ok(OCEx.translate(block, {0, 8, 0}))
    source = ok(OCEx.compound([block, overlapping, ahead, separate]))
    swept = ok(OCEx.swept_volume(source, {4, 0, 0}))
    assert [_, _] = ok(OCEx.solids(swept))
    assert_in_delta volume(swept), (12 + 6) * 3 * 4, 1.0e-6
    merged = ok(OCEx.box(12, 3, 4)) |> OCEx.translate({-1, 0, 0}) |> ok()
    far = ok(OCEx.box(6, 3, 4)) |> OCEx.translate({0, 8, 0}) |> ok()
    assert_same_material(swept, ok(OCEx.compound([merged, far])))
  end

  test "invalid resources, empty and mixed topology, and invalid displacements are rejected" do
    box = ok(OCEx.box(1, 2, 3))
    face = ok(OCEx.face(rectangle()))
    step = {0, 0, 1}

    for bad <- [nil, %OCEx.Shape{ref: make_ref()}] do
      assert {:error, :invalid_argument} = OCEx.swept_volume(bad, step)
    end

    for bad <- [face, rectangle(), ok(OCEx.compound([box, face]))] do
      assert {:error, :wrong_shape_type} = OCEx.swept_volume(bad, step)
    end

    assert {:error, :empty_shape} = OCEx.swept_volume(ok(OCEx.compound([])), step)

    for bad <- [{0, 0, 0}, {0, 0, 1.0e-7}, {0, 0}, {1, :bad, 2}, [1, 2, 3]] do
      assert {:error, :invalid_argument} = OCEx.swept_volume(box, bad)
    end
  end
end
