defmodule OCEx.CentroidPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  import OCEx.TestHelpers

  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "40"))
  if @runs < 1, do: raise("OCEX_PROPERTY_RUNS must be positive")

  # Choose the relation once for all three axes so inner shells and complete
  # subtraction each occur in about one fifth of cases.
  defp relation do
    frequency([{3, constant(:general)}, {1, constant(:enclosed)}, {1, constant(:covering)}])
  end

  defp axis(:general) do
    gen all(
          a <- integer(1..40),
          b <- integer(1..40),
          start <-
            frequency([
              {2, integer((1 - b)..(a - 1))},
              {1, member_of([-b, 0, a - b, a, a + 1])}
            ])
        ) do
      overlap(a, b, start)
    end
  end

  defp axis(relation) do
    gen all(inner <- integer(1..24), low <- integer(1..8), high <- integer(1..8)) do
      outer = low + inner + high

      case relation do
        :enclosed -> overlap(outer, inner, low)
        :covering -> overlap(inner, outer, -low)
      end
    end
  end

  # Keep lengths integral so even complete subtraction gives exactly zero.
  defp overlap(a, b, start) do
    lo = max(0, start)
    hi = min(a, start + b)
    {a, b, start, max(0, hi - lo), (lo + hi) / 2}
  end

  property "box Booleans preserve signed moments through scaling, reflection and translation" do
    check all(
            mode <- relation(),
            {a, u, x, dx, cx} <- axis(mode),
            {b, v, y, dy, cy} <- axis(mode),
            {c, w, z, dz, cz} <- axis(mode),
            scale <- member_of([0.1, 0.5, 1, 2]),
            tx <- integer(-200..200),
            ty <- integer(-200..200),
            tz <- integer(-200..200),
            max_runs: @runs
          ) do
      left = ok(OCEx.box(a, b, c))
      right = ok(OCEx.box(u, v, w)) |> OCEx.translate({x, y, z}) |> ok()
      first = {a * b * c, {a / 2, b / 2, c / 2}}
      second = {u * v * w, {x + u / 2, y + v / 2, z + w / 2}}
      shared = dx * dy * dz
      overlap = {cx, cy, cz}

      for {op, terms} <- [
            {&OCEx.common/2, [{shared, overlap}]},
            {&OCEx.cut/2, [first, {-shared, overlap}]},
            {&OCEx.fuse/2, [first, second, {-shared, overlap}]}
          ] do
        shape = ok(op.(left, right))
        assert_valid(shape)
        mass = Enum.sum_by(terms, &elem(&1, 0))
        assert_in_delta volume(shape), mass, 1.0e-6

        if mass == 0 do
          assert {:error, :empty_shape} = OCEx.center_of_mass(shape)
        else
          [i, j, k] =
            for d <- 0..2 do
              Enum.sum_by(terms, fn {weight, center} -> weight * elem(center, d) end) / mass
            end

          close_point(ok(OCEx.center_of_mass(shape)), {i, j, k})

          scaled = ok(OCEx.scale(shape, scale))
          mirrored = ok(OCEx.mirror(scaled, {0, 0, 0}, {0, 1, 0}))
          placed = ok(OCEx.translate(mirrored, {tx, ty, tz}))
          assert_valid(placed)
          assert_in_delta volume(placed), mass * scale ** 3, 1.0e-6

          close_point(
            ok(OCEx.center_of_mass(placed)),
            {i * scale + tx, -j * scale + ty, k * scale + tz}
          )
        end
      end
    end
  end

  property "a stepped wall retains its first moments when adjacent face masses cancel" do
    check all(
            s <- integer(1..12),
            p <- integer(1..12),
            g <- integer(1..12),
            dz <- integer(1..20),
            max_runs: @runs
          ) do
      # Stacked bars run from X = 0 to 2s, 3s and s. Relative to the vertex
      # mean, the first two walls contribute opposite signed volumes.
      mid = 2 * p + g
      top = mid + p + g

      path = [
        {s, top},
        {s, mid},
        {3 * s, mid},
        {3 * s, 2 * p},
        {2 * s, 2 * p},
        {2 * s, 0},
        {0, 0},
        {0, top},
        {s, top}
      ]

      a = 4 * s * p
      b = 3 * s * g
      c = s * (p + g)
      area = a + b + c
      solid = extrude(segments(path), dz, area)
      x = (a * s + b * 1.5 * s + c * s / 2) / area
      y = (a * p + b * (2 * p + g / 2) + c * (mid + top) / 2) / area
      close_point(ok(OCEx.center_of_mass(solid)), {x, y, dz / 2})
    end
  end

  property "independent stretches and reflections preserve a cubic wall's moment" do
    check all(
            x <- integer(1..40),
            y <- integer(1..40),
            sign <- member_of([1, -1]),
            dz <- integer(1..10),
            max_runs: @runs
          ) do
      # In unit coordinates the cubic is y = x³. Integrating above y = -2
      # gives area 16 and first moments -14/15 and -179/21.
      y = sign * y
      curve = ok(OCEx.bezier([{-x, -y, 0}, {-x / 3, y, 0}, {x / 3, -y, 0}, {x, y, 0}]))
      path = [{x, y}, {3 * x, y}, {3 * x, -2 * y}, {-3 * x, -2 * y}, {-3 * x, 3 * y}, {-x, -y}]
      solid = extrude([curve | segments(path)], dz, 16 * x * abs(y))
      close_point(ok(OCEx.center_of_mass(solid)), {-7 * x / 120, -179 * y / 336, dz / 2})
    end
  end

  defp segments(path) do
    for [{x, y}, {u, v}] <- Enum.chunk_every(path, 2, 1, :discard) do
      ok(OCEx.edge({x, y, 0}, {u, v, 0}))
    end
  end

  defp extrude(edges, dz, area) do
    profile = ok(OCEx.face(ok(OCEx.wire(edges))))
    assert_in_delta ok(OCEx.area(profile)), area, 1.0e-6
    body = ok(OCEx.extrude(profile, {0, 0, dz}))
    assert_valid(body)
    assert_in_delta volume(body), area * dz, 1.0e-6
    body
  end
end
