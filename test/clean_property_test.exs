defmodule OCEx.CleanPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "40"))
  @z {0, 0, 1}

  defp ok({:ok, value}), do: value

  # A cone or cylinder that is lower wide at z and upper wide at z + height, with its
  # axis pointing down if flipped.
  defp frustum(lower, upper, height, z, {flipped, turn}) do
    body =
      if flipped do
        standing = round_body(upper, lower, height)
        ok(OCEx.translate(ok(OCEx.rotate(standing, {0, 0, 0}, {1, 0, 0}, 180)), {0, 0, height}))
      else
        round_body(lower, upper, height)
      end

    body |> OCEx.rotate({0, 0, 0}, @z, turn) |> ok() |> OCEx.translate({0, 0, z}) |> ok()
  end

  defp round_body(radius, radius, height), do: ok(OCEx.cylinder(radius, height))
  defp round_body(lower, upper, height), do: ok(OCEx.cone(lower, upper, height))

  # Keeps x > 0.2 and y > 0.2, turned about the axis.
  defp quarter(body, turn) do
    corner = ok(OCEx.translate(ok(OCEx.box(50, 50, 100)), {0.2, 0.2, -20}))
    ok(OCEx.common(body, ok(OCEx.rotate(corner, {0, 0, 0}, @z, turn))))
  end

  defp frustum_volume(a, b, height), do: :math.pi() * height * (a * a + a * b + b * b) / 3

  defp frustum_area(a, b, height),
    do: :math.pi() * (a * a + b * b + (a + b) * :math.sqrt(height * height + (a - b) ** 2))

  defp assert_close(value, expected), do: assert_in_delta(value, expected, 1.0e-9 * expected)

  defp slab(z), do: ok(OCEx.translate(ok(OCEx.box(50, 50, 50)), {-25, -25, z}))

  test "stacked cones become one cone that cuts like one" do
    pair = ok(OCEx.fuse(ok(OCEx.cone(9, 7, 5)), frustum(7, 5, 5, 5, {false, 0})))
    cone = ok(OCEx.clean(pair))
    assert length(ok(OCEx.faces(cone))) == 3
    assert_close(ok(OCEx.volume(cone)), frustum_volume(9, 5, 10))
    assert_close(ok(OCEx.area(cone)), frustum_area(9, 5, 10))

    # The radius shrinks by 0.4 per unit of height, so it is 5.12 at z = 9.7.
    tip = frustum_volume(5.12, 5, 0.3)
    assert_close(ok(OCEx.volume(ok(OCEx.common(cone, slab(9.7))))), tip)
    rest = ok(OCEx.cut(cone, slab(9.7)))
    assert_close(ok(OCEx.volume(rest)), frustum_volume(9, 5, 10) - tip)
  end

  test "a merged face that covers more than one turn keeps its cuts" do
    pair = ok(OCEx.fuse(ok(OCEx.cone(7, 8.5, 5)), frustum(8.5, 9.4, 3, 5, {false, 325})))
    cone = ok(OCEx.clean(pair))
    assert length(ok(OCEx.faces(cone))) == 3

    for height <- [0.25, 0.5, 1, 2] do
      tip = frustum_volume(9.4 - 0.3 * height, 9.4, height)
      assert_close(ok(OCEx.volume(ok(OCEx.common(cone, slab(8 - height))))), tip)
      rest = frustum_volume(7, 9.4, 8) - tip
      assert_close(ok(OCEx.volume(ok(OCEx.cut(cone, slab(8 - height))))), rest)
    end
  end

  property "coaxial pieces of a cone or cylinder merge in any placement" do
    placement = {boolean(), one_of([constant(0), integer(-179..180)])}

    check all(
            lower <- integer(4..9),
            slope <- member_of([0, 0.1, -0.1, 0.3, -0.3, 0.7]),
            heights <- {integer(1..6), integer(1..6)},
            placements <- {placement, placement},
            cut <- one_of([constant(nil), integer(0..359)]),
            max_runs: @runs
          ) do
      {below, above} = heights
      {first, second} = placements
      middle = lower + slope * below
      upper = middle + slope * above

      pieces = [
        frustum(lower, middle, below, 0, first),
        frustum(middle, upper, above, below, second)
      ]

      [a, b] = if cut, do: Enum.map(pieces, &quarter(&1, cut)), else: pieces

      pair = ok(OCEx.fuse(a, b))
      clean = ok(OCEx.clean(pair))
      assert_close(ok(OCEx.volume(clean)), ok(OCEx.volume(a)) + ok(OCEx.volume(b)))

      if cut == nil do
        # OCCT can leave pieces apart if their seams are on exactly opposite sides.
        opposite = rem(elem(first, 1) - elem(second, 1), 360) in [-180, 180]
        unless opposite, do: assert(length(ok(OCEx.faces(clean))) == 3)
        assert_close(ok(OCEx.volume(clean)), frustum_volume(lower, upper, below + above))
        assert_close(ok(OCEx.area(clean)), frustum_area(lower, upper, below + above))
      end

      # A cut near the top fails if the top edge is kept in the wrong place. The curves
      # of the cut are approximations.
      top = slab(below + above - 0.25)
      [merged, apart] = for body <- [clean, pair], do: ok(OCEx.volume(ok(OCEx.common(body, top))))
      assert_in_delta merged, apart, 1.0e-7 * apart
    end
  end
end
