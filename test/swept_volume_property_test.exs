defmodule OCEx.SweptVolumePropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  import OCEx.TestHelpers

  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "40"))
  if @runs < 1, do: raise("OCEX_PROPERTY_RUNS must be positive")

  defp placement do
    gen all(
          a <- integer(-5..5),
          b <- integer(-5..5),
          c <- integer(1..5),
          degrees <- integer(-180..180),
          x <- integer(-100..100),
          y <- integer(-100..100),
          z <- integer(-100..100)
        ) do
      {{a, b, c}, degrees, {x, y, z}}
    end
  end

  defp place(shape, {axis, degrees, shift}) do
    shape |> OCEx.rotate({0, 0, 0}, axis, degrees) |> ok() |> OCEx.translate(shift) |> ok()
  end

  defp rotate_vector(vector, {axis, degrees, _}) do
    edge = ok(OCEx.edge({0, 0, 0}, vector))
    rotated = ok(OCEx.rotate(edge, {0, 0, 0}, axis, degrees))
    ok(OCEx.edge_info(rotated)).end
  end

  property "placed boxes gain the projected face volumes and contain intermediate poses" do
    check all(
            placement <- placement(),
            a <- integer(1..15),
            b <- integer(1..15),
            c <- integer(1..15),
            dx <- integer(-25..25),
            dy <- integer(-25..25),
            dz <- integer(1..25),
            t <- integer(1..99),
            max_runs: @runs
          ) do
      box = place(ok(OCEx.box(a, b, c)), placement)
      {u, v, w} = delta = rotate_vector({dx, dy, dz}, placement)
      swept = ok(OCEx.swept_volume(box, delta))
      assert_valid(swept)
      gain = b * c * abs(dx) + a * c * abs(dy) + a * b * dz
      assert_in_delta volume(swept), a * b * c + gain, 1.0e-6
      pose = ok(OCEx.translate(box, {u * t / 100, v * t / 100, w * t / 100}))
      assert_in_delta volume(ok(OCEx.cut(pose, swept))), 0, 1.0e-6
    end
  end

  property "a lateral sweep preserves the stadium section at arbitrary cylinder placements" do
    check all(
            placement <- placement(),
            r <- integer(1..8),
            h <- integer(1..20),
            dx <- integer(-15..15),
            dy <- integer(1..15),
            max_runs: @runs
          ) do
      cylinder = place(ok(OCEx.cylinder(r, h)), placement)
      delta = rotate_vector({dx, dy, 0}, placement)
      swept = ok(OCEx.swept_volume(cylinder, delta))
      assert_valid(swept)
      length = :math.sqrt(dx * dx + dy * dy)
      section = :math.pi() * r * r + 2 * r * length
      perimeter = 2 * (:math.pi() * r + length)
      {cx, cy, cz} = ok(OCEx.center_of_mass(cylinder))
      {u, v, w} = delta
      close_point(ok(OCEx.center_of_mass(swept)), {cx + u / 2, cy + v / 2, cz + w / 2})
      assert_in_delta volume(swept), h * section, 1.0e-6
      assert_in_delta ok(OCEx.area(swept)), 2 * section + h * perimeter, 1.0e-6
    end
  end

  property "a lateral sweep closes an eccentric bore by the overlap of its end positions" do
    check all(
            placement <- placement(),
            seam <- integer(0..359),
            r <- integer(1..4),
            h <- integer(1..20),
            dx <- integer(-9..9),
            dy <- integer(1..9),
            max_runs: @runs
          ) do
      # Wide enough that the path of the bore never reaches the outer wall.
      outer = ok(OCEx.cylinder(20, h))
      # Measured from the direction of travel, so 90 and 270 are on the silhouette.
      turn = :math.atan2(dy, dx) * 180 / :math.pi() + seam
      bore = ok(OCEx.cylinder(r, h)) |> OCEx.rotate({0, 0, 0}, {0, 0, 1}, turn) |> ok()
      tube = ok(OCEx.cut(outer, ok(OCEx.translate(bore, {2, -1, 0})))) |> place(placement)
      swept = ok(OCEx.swept_volume(tube, rotate_vector({dx, dy, 0}, placement)))
      assert_valid(swept)
      travel = :math.sqrt(dx * dx + dy * dy)

      open =
        if travel < 2 * r,
          do:
            2 * r * r * :math.acos(travel / (2 * r)) -
              travel / 2 * :math.sqrt(4 * r * r - travel * travel),
          else: 0

      assert_in_delta volume(swept), h * (400 * :math.pi() + 40 * travel - open), 1.0e-5
    end
  end
end
