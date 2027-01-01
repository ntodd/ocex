defmodule OCEx.SweepSilhouetteTest do
  use ExUnit.Case, async: true
  import OCEx.TestHelpers

  test "a transverse tapered handle adds its trapezoidal shadow without flattening its ends" do
    handle = ok(OCEx.cone(4, 2, 9))
    sweep = ok(OCEx.swept_volume(handle, {0, 13, 0}))
    assert_in_delta volume(sweep), volume(handle) + 13 * (4 + 2) * 9, 1.0e-5
    upper = ok(OCEx.section(sweep, {0, 0, 6}, {0, 0, 1}))
    radius = 4 - 2 * 6 / 9
    assert_in_delta ok(OCEx.area(upper)), :math.pi() * radius ** 2 + 26 * radius, 1.0e-5
  end

  test "a tilted pull includes the end cap as well as the side of the cylinder" do
    cylinder = ok(OCEx.cylinder(2, 6))
    sweep = ok(OCEx.swept_volume(cylinder, {-4, 3, -7}))
    assert_in_delta volume(sweep), 4 * :math.pi() * (6 + 7) + 4 * 6 * 5, 1.0e-5
    mid = ok(OCEx.translate(cylinder, {-2, 1.5, -3.5}))
    assert_in_delta volume(ok(OCEx.cut(mid, sweep))), 0, 1.0e-7
  end

  test "a small advance at a tapered tip cannot be silently dropped" do
    points = [
      {0, -1, 0},
      {20, -1, 0},
      {2020, 0, 0},
      {20, 1, 0},
      {10, 1, 0},
      {10, 2, 0},
      {0, 2, 0}
    ]

    edges = for {a, b} <- Enum.zip(points, tl(points) ++ [hd(points)]), do: ok(OCEx.edge(a, b))
    face = ok(OCEx.face(ok(OCEx.wire(edges))))
    wedge = ok(OCEx.extrude(face, {0, 0, 10}))
    assert {:error, :sweep_failed} = OCEx.swept_volume(wedge, {0.0001, 0, 0})
  end

  test "the axial component of an oblique pull changes the conical silhouette" do
    source = ok(OCEx.cone(4, 2, 9))
    before = ok(OCEx.to_brep(source))
    sweep = ok(OCEx.swept_volume(source, {3, 4, 3}))
    slope = -2 / 9
    phi = :math.acos(3 * slope / 5)
    side = (4 + 2) * 9 * (5 * :math.sin(phi) - 3 * slope * phi)
    assert_in_delta volume(sweep), volume(source) + side + 12 * :math.pi(), 1.0e-5
    assert ok(OCEx.to_brep(source)) == before
  end

  test "a trimmed half cylinder crosses the angular parameter boundary" do
    body = ok(OCEx.cylinder(2, 7))
    half = ok(OCEx.split(body, {0, 0, 0}, {1, 0, 0}, keep: :positive))
    swept = ok(OCEx.swept_volume(half, {3, 4, 0}))
    # The projected half disk spans the extrema of -4x + 3y from -5r to 3r.
    assert_in_delta volume(swept), 7 * (2 * :math.pi() + 16), 1.0e-5
  end

  test "a nearly axial pull on a long rotated cylinder cannot lose side material" do
    c = ok(OCEx.rotate(ok(OCEx.cylinder(1, 1_000_000)), {0, 0, 0}, {0, 1, 0}, 45))

    case OCEx.swept_volume(c, {-1_000_000.0001, 0, -999_999.9999}) do
      {:ok, swept} ->
        expected = :math.pi() * 1_000_000 * (1 + :math.sqrt(2)) + 200 * :math.sqrt(2)
        assert_in_delta volume(swept), expected, 0.01

      {:error, :sweep_failed} ->
        :ok
    end
  end

  test "face-adjacent solids are united for pulls along and across their shared face" do
    pair = ok(OCEx.split(ok(OCEx.box(2, 2, 2)), {1, 0, 0}, {1, 0, 0}))
    before = ok(OCEx.to_brep(pair))

    for delta <- [{1, 0, 0}, {0, 1, 0}] do
      path = ok(OCEx.swept_volume(pair, delta))
      assert [_] = ok(OCEx.solids(path))
      assert_in_delta volume(path), 12, 1.0e-7
    end

    assert ok(OCEx.to_brep(pair)) == before
  end

  test "a freeform silhouette is rejected instead of sweeping just the planar caps" do
    ring = ok(OCEx.torus(5, 2))
    assert {:error, :unsupported_sweep_surface} = OCEx.swept_volume(ring, {1, 2, 3})
  end

  # A lateral pull closes a hole of radius r by 2r per unit of travel until the
  # shifted holes stop overlapping. What stays open is a lens-shaped prism.
  defp lens(r, travel) when travel >= 2 * r, do: 0.0

  defp lens(r, travel) do
    2 * r * r * :math.acos(travel / (2 * r)) - travel / 2 * :math.sqrt(4 * r * r - travel ** 2)
  end

  # The cavity left open by a pull is the intersection of both end positions.
  defp ball_lens(r, travel) when travel >= 2 * r, do: 0.0
  defp ball_lens(r, travel), do: :math.pi() * (4 * r + travel) * (2 * r - travel) ** 2 / 12

  test "a transverse round hole closes the same way wherever its seam lies" do
    block = ok(OCEx.box(10, 10, 10))

    for turn <- [0, 45, 90, 135, 180, 225, 270, 315], travel <- [-5, -1.5, 1.5, 5] do
      rod =
        ok(OCEx.cylinder(2, 30))
        |> OCEx.rotate({0, 0, 0}, {0, 0, 1}, turn)
        |> ok()
        |> OCEx.rotate({0, 0, 0}, {0, 1, 0}, 90)
        |> ok()
        |> OCEx.translate({-10, 5, 5})
        |> ok()

      drilled = ok(OCEx.cut(block, rod))
      before = ok(OCEx.to_brep(drilled))
      swept = ok(OCEx.swept_volume(drilled, {0, 0, travel}))
      assert_valid(swept)
      assert [_] = ok(OCEx.solids(swept))
      expected = 100 * (10 + abs(travel)) - 10 * lens(2, abs(travel))
      assert_in_delta volume(swept), expected, 1.0e-5
      close_point(ok(OCEx.center_of_mass(swept)), {5, 5, 5 + travel / 2})

      for t <- [0, 0.5, 1] do
        pose = ok(OCEx.translate(drilled, {0, 0, travel * t}))
        assert_in_delta volume(ok(OCEx.cut(pose, swept))), 0, 1.0e-6
      end

      assert ok(OCEx.to_brep(drilled)) == before
    end
  end

  test "a conical hole closes the same way wherever its seam lies" do
    block = ok(OCEx.box(10, 10, 9)) |> OCEx.translate({-5, -5, 0}) |> ok()

    for turn <- [0, 90, 180, 270] do
      plug = ok(OCEx.rotate(ok(OCEx.cone(3, 1, 9)), {0, 0, 0}, {0, 0, 1}, turn))
      swept = ok(OCEx.swept_volume(ok(OCEx.cut(block, plug)), {7, 0, 0}))
      assert_valid(swept)
      assert_in_delta volume(swept), 17 * 10 * 9, 1.0e-5
    end
  end

  test "a spherical cavity closes the same way in every direction" do
    ball = ok(OCEx.sphere(5))
    hollow = ok(OCEx.cut(ball, ok(OCEx.sphere(2))))

    directions = [
      {1, 0, 0},
      {-1, 0, 0},
      {0, 1, 0},
      {0, -1, 0},
      {0, 0, 1},
      {0, 0, -1},
      {2 / 3, -1 / 3, 2 / 3}
    ]

    for {x, y, z} <- directions, travel <- [1.5, 6] do
      swept = ok(OCEx.swept_volume(hollow, {x * travel, y * travel, z * travel}))
      assert_valid(swept)
      assert [_] = ok(OCEx.solids(swept))
      capsule = :math.pi() * (4 / 3 * 125 + 25 * travel)
      assert_in_delta volume(swept), capsule - ball_lens(2, travel), 1.0e-5

      close_point(
        ok(OCEx.center_of_mass(swept)),
        {x * travel / 2, y * travel / 2, z * travel / 2}
      )
    end
  end
end
