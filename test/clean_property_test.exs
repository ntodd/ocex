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

  # A bar in two halves, and the same bar in one piece.
  defp bars do
    half = ok(OCEx.box(10, 10, 10))
    {ok(OCEx.fuse(half, ok(OCEx.translate(half, {10, 0, 0})))), ok(OCEx.box(20, 10, 10))}
  end

  # Half an ellipsoid across the joint of the bar. Its outline is on the seam of the
  # surface, once the halves are merged.
  defp bulge do
    ball = ok(OCEx.affine_transform(ok(OCEx.sphere(3)), {1.5, 0, 0, 1, 0, 0}))
    ok(OCEx.fuse(elem(bars(), 0), ok(OCEx.translate(ball, {8, 0, 5}))))
  end

  defp bulge_volume, do: 2000 + 27 * :math.pi()

  defp assert_near(value, expected), do: assert_in_delta(value, expected, 1.0e-6 * expected)

  # Moves a tool that was made around the origin.
  defp place(body, turns, vector) do
    turned =
      for {axis, angle} <- turns, reduce: body do
        body -> ok(OCEx.rotate(body, {0, 0, 0}, axis, angle))
      end

    ok(OCEx.translate(turned, vector))
  end

  # Three boxes in one body.
  defp block do
    box = ok(OCEx.box(10, 10, 10))
    upper = ok(OCEx.translate(box, {0, 0, 10}))
    side = ok(OCEx.translate(ok(OCEx.box(10, 10, 20)), {0, 10, 0}))
    ok(OCEx.fuse(ok(OCEx.fuse(box, upper)), side))
  end

  test "a seam keeps its sides if the faces beside it do not merge" do
    # The rod leaves two pieces of the cone that only meet at the seam.
    cone = ok(OCEx.translate(ok(OCEx.cone(3.9, 1.87, 6)), {0, 0, -3}))
    cone = place(cone, [{@z, -90}, {{1, 0, 0}, -90}], {5, 5, 10})
    rod = place(ok(OCEx.cylinder(3, 9)), [{@z, 177.1}], {8, 5, 4.47832})

    body = ok(OCEx.cut(block(), ok(OCEx.fuse(cone, rod))))
    clean = ok(OCEx.clean(body))
    assert length(ok(OCEx.faces(clean))) == 15
    assert_near(ok(OCEx.volume(clean)), ok(OCEx.volume(body)))
  end

  test "cleanup ends if edges inside of a face form a ring" do
    rod = ok(OCEx.translate(ok(OCEx.cylinder(2, 6)), {0, 0, -3}))
    rod = place(rod, [{@z, -90}, {{1, 0, 0}, 90}], {8, 5.8199, 10})
    ball = place(ok(OCEx.sphere(3.561075)), [{@z, 63.86}, {{1, 0, 0}, -90}], {10, 5, 10})

    # OCCT loses the block here and returns the walls of the hole, with loose edges in
    # them. Cleanup can't make sense of that, and used to add edges until memory ran out.
    body = ok(OCEx.cut(block(), ok(OCEx.fuse(rod, ball))))
    result = OCEx.clean(body)
    assert match?({:ok, _}, result) or result == {:error, :clean_failed}
  end

  test "sectors of a ball that share a pole can be cleaned" do
    arc = ok(OCEx.arc({0, 0, 0}, {0, -1, 0}, {1, 0, 0}, 5, -90, 180))
    half = ok(OCEx.face(ok(OCEx.wire([arc, ok(OCEx.edge({0, 0, 5}, {0, 0, -5}))]))))
    [wide, narrow] = for angle <- [90, 45], do: ok(OCEx.revolve(half, {0, 0, 0}, @z, angle))
    body = ok(OCEx.fuse(wide, ok(OCEx.rotate(narrow, {0, 0, 0}, @z, 90))))
    assert_near(ok(OCEx.volume(ok(OCEx.clean(body)))), 62.5 * :math.pi())
  end

  test "a stretched bulge keeps its side when the edges around it are joined" do
    body = bulge()
    before = ok(OCEx.to_brep(body))
    clean = ok(OCEx.clean(body))
    assert length(ok(OCEx.faces(body))) == 11
    assert length(ok(OCEx.faces(clean))) == 7
    # Twelve edges of the bar, two around the bulge and one at each of its poles.
    assert length(ok(OCEx.edges(clean))) == 16
    assert_near(ok(OCEx.volume(clean)), bulge_volume())
    assert ok(OCEx.to_brep(body)) == before
  end

  test "a part with a stretched bulge can be cut and fused, before and after cleanup" do
    body = bulge()
    hole = ok(OCEx.translate(ok(OCEx.cylinder(1, 12)), {16, 5, -1}))
    boss = ok(OCEx.translate(ok(OCEx.box(4, 4, 4)), {14, 3, 8}))

    for part <- [body, ok(OCEx.clean(body))],
        {operation, tool, change} <- [{:cut, hole, -10 * :math.pi()}, {:fuse, boss, 32}] do
      clean = ok(OCEx.clean(ok(apply(OCEx, operation, [part, tool]))))
      assert_near(ok(OCEx.volume(clean)), bulge_volume() + change)
    end
  end

  defp round_tool(:sphere, size), do: OCEx.sphere(size)
  # A stretched torus that only touches a side of the bar gives :clean_failed. No size does here.
  defp round_tool(:torus, size), do: OCEx.torus(size, 0.37 * size)
  defp round_tool(:cylinder, size), do: OCEx.cylinder(size, 2 * size)
  defp round_tool(:cone, size), do: OCEx.cone(size, 0.5 * size, 2 * size)

  @tag timeout: :infinity
  property "a joint in a body changes nothing after cleanup, whatever crosses it" do
    turn = one_of([member_of([0, 90, 180, 270]), integer(0..359)])

    check all(
            kind <- member_of([:sphere, :torus, :cylinder, :cone]),
            size <- member_of([2, 2.5, 3, 3.7]),
            stretch <- member_of([1, 1.5, 0.7]),
            {spin, tilt} <- {turn, turn},
            place <-
              {member_of([8, 10, 11, 12.3]), member_of([0, 5, 9, 10]), member_of([0, 5, 10])},
            operation <- member_of([:cut, :fuse]),
            max_runs: @runs
          ) do
      tool =
        round_tool(kind, size)
        |> ok()
        |> OCEx.rotate({0, 0, 0}, @z, spin)
        |> ok()
        |> OCEx.affine_transform({stretch, 0, 0, 1, 0, 0})
        |> ok()
        |> OCEx.rotate({0, 0, 0}, {1, 0, 0}, tilt)
        |> ok()
        |> OCEx.translate(place)
        |> ok()

      {joined, whole} = bars()

      # OCCT's boolean refuses a few of these, which leaves nothing to clean.
      with {:ok, with_joint} <- apply(OCEx, operation, [joined, tool]),
           {:ok, without} <- apply(OCEx, operation, [whole, tool]) do
        clean = ok(OCEx.clean(with_joint))
        [volume, expected] = for body <- [with_joint, without], do: ok(OCEx.volume(body))
        assert_near(ok(OCEx.volume(clean)), volume)

        # It can also lose a tool whose seam points at the joint. Then the bodies differ. And
        # it can leave a round face in two pieces if its seam runs along the cut.
        if abs(volume - expected) <= 1.0e-6 * expected do
          assert length(ok(OCEx.faces(clean))) >= length(ok(OCEx.faces(ok(OCEx.clean(without)))))
        end
      end
    end
  end
end
