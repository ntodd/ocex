defmodule OCEx.GeometryPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  import OCEx.TestHelpers

  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "40"))
  if @runs < 1, do: raise("OCEX_PROPERTY_RUNS must be positive")

  # Work in tenths so that shared endpoints are intentional. Pick boundary
  # cases directly instead of hoping two independent floats will coincide.
  defp axis do
    gen all(
          a <- integer(1..200),
          b <- integer(1..200),
          start <- one_of([member_of([-b, 0, a - b, a]), integer((-b - 10)..(a + 10))])
        ) do
      overlap = max(0, min(a, start + b) - max(0, start))
      {a / 10, b / 10, start / 10, overlap / 10}
    end
  end

  property "translated boxes obey intersection, subtraction and union volumes" do
    check all(
            {a, u, x, dx} <- axis(),
            {b, v, y, dy} <- axis(),
            {c, w, z, dz} <- axis(),
            max_runs: @runs
          ) do
      left = ok(OCEx.box(a, b, c))
      right = ok(OCEx.box(u, v, w)) |> OCEx.translate({x, y, z}) |> ok()
      shared = dx * dy * dz

      for {op, expected} <- [
            {&OCEx.common/2, shared},
            {&OCEx.cut/2, a * b * c - shared},
            {&OCEx.fuse/2, a * b * c + u * v * w - shared}
          ] do
        result = ok(op.(left, right))
        assert_valid(result)
        assert_in_delta volume(result), expected, 1.0e-6
      end

      assert_in_delta volume(left), a * b * c, 1.0e-6
      assert_in_delta volume(right), u * v * w, 1.0e-6
    end
  end

  property "a translated annulus keeps one through hole after signed extrusion and BREP round trip" do
    check all(
            inner <- integer(1..80),
            thickness <- integer(1..40),
            height <- integer(1..90),
            sign <- member_of([-1, 1]),
            x <- integer(-200..200),
            y <- integer(-200..200),
            max_runs: @runs
          ) do
      outer = (inner + thickness) / 10
      area = :math.pi() * (outer * outer - (inner / 10) ** 2)
      dz = sign * height / 10

      rings =
        for radius <- [outer, inner / 10] do
          ok(OCEx.wire([ok(OCEx.circle(radius))])) |> OCEx.translate({x, y, 0}) |> ok()
        end

      profile = ok(OCEx.planar_fill(rings, :evenodd))
      assert_in_delta ok(OCEx.area(profile)), area, 1.0e-6
      body = ok(OCEx.extrude(profile, {0, 0, dz}))
      copy = ok(OCEx.from_brep(ok(OCEx.to_brep(body))))

      for solid <- [body, copy] do
        assert_valid(solid)
        assert [_] = ok(OCEx.solids(solid))
        assert_in_delta volume(solid), area * abs(dz), 1.0e-6
        close_point(ok(OCEx.center_of_mass(solid)), {x, y, dz / 2})
      end

      probe = ok(OCEx.cylinder(inner / 20, abs(dz))) |> OCEx.translate({x, y, min(0, dz)}) |> ok()
      assert_in_delta volume(ok(OCEx.common(copy, probe))), 0, 1.0e-7
    end
  end

  property "a plane through the center bisects a box and the two sides reconstruct it" do
    check all(
            x <- integer(1..40),
            y <- integer(1..40),
            z <- integer(1..40),
            a <- integer(-5..5),
            b <- integer(-5..5),
            c <- integer(1..5),
            max_runs: @runs
          ) do
      body = ok(OCEx.box(x, y, z))
      original = ok(OCEx.to_brep(body))

      [left, right] =
        for side <- [:positive, :negative] do
          piece = ok(OCEx.split(body, {x / 2, y / 2, z / 2}, {a, b, c}, keep: side))
          assert_valid(piece)
          assert [_] = ok(OCEx.solids(piece))
          assert_in_delta volume(piece), x * y * z / 2, 1.0e-6
          piece
        end

      assert_in_delta volume(ok(OCEx.common(left, right))), 0, 1.0e-7
      restored = ok(OCEx.fuse(left, right))
      assert_in_delta volume(ok(OCEx.cut(body, restored))), 0, 1.0e-7
      assert_in_delta volume(ok(OCEx.cut(restored, body))), 0, 1.0e-7
      assert ok(OCEx.to_brep(body)) == original
    end
  end
end
