defmodule OCEx.MassPropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  import OCEx.TestHelpers

  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "40"))
  @pi :math.pi()

  defp area(shape), do: ok(OCEx.area(shape))
  defp center(shape), do: ok(OCEx.center_of_mass(shape))
  defp move(shape, vector), do: ok(OCEx.translate(shape, vector))
  defp tilt(shape, axis, degrees), do: ok(OCEx.rotate(shape, {0, 0, 0}, axis, degrees))

  defp assert_close(actual, expected, relative \\ 1.0e-10),
    do: assert_in_delta(actual, expected, relative * max(1, abs(expected)))

  # Exact for solids bounded by planes, cylinders, cones, spheres and tori.
  defp assert_mass(shape, volume, area, center) do
    assert_valid(shape)
    assert_close(volume(shape), volume)
    assert_close(area(shape), area)
    close_point(center(shape), center, 1.0e-9)
  end

  test "primitives match their closed forms" do
    assert_mass(ok(OCEx.box(3, 4, 5)), 60, 94, {1.5, 2, 2.5})
    assert_mass(ok(OCEx.cylinder(2, 7)), 28 * @pi, 36 * @pi, {0, 0, 3.5})
    assert_mass(ok(OCEx.sphere(3)), 36 * @pi, 36 * @pi, {0, 0, 0})
    assert_mass(ok(OCEx.torus(5, 2)), 40 * @pi * @pi, 40 * @pi * @pi, {0, 0, 0})

    # Radii 3 and 1 over height 4, so the slant length is sqrt(20).
    frustum = @pi * 4 / 3 * (9 + 3 + 1)
    surface = @pi * (9 + 1 + 4 * :math.sqrt(20))
    height = 4 * (9 + 2 * 3 + 3) / (4 * (9 + 3 + 1))
    assert_mass(ok(OCEx.cone(3, 1, 4)), frustum, surface, {0, 0, height})

    pointed = @pi * 4 * (4 + :math.sqrt(4 * 4 + 6 * 6))
    assert_mass(ok(OCEx.cone(4, 0, 6)), 32 * @pi, pointed, {0, 0, 1.5})
  end

  test "a plate with many holes keeps its exact center" do
    holes =
      for x <- 0..7, y <- 0..4 do
        ok(OCEx.cylinder(2, 10)) |> move({10 + 14 * x, 10 + 15 * y, -2})
      end

    plate = ok(OCEx.box(120, 80, 6)) |> OCEx.cut_many(holes) |> ok()
    removed = 40 * 4 * @pi
    solid = 9600 - removed
    x = (9600 * 60 - removed * 59) / solid

    assert_mass(
      plate,
      6 * solid,
      2 * solid + 400 * 6 + 40 * 4 * @pi * 6,
      {x, 40, 3}
    )
  end

  test "tilting an L-shaped part doesn't slow down its measurements" do
    base = ok(OCEx.box(6, 4, 2))
    step = ok(OCEx.box(1, 2, 3)) |> move({5, 0, 1})
    part = ok(OCEx.clean(ok(OCEx.fuse(base, step))))
    x = (48 * 3 + 4 * 5.5) / 52
    y = (48 * 2 + 4 * 1) / 52
    z = (48 * 1 + 4 * 3) / 52
    assert_mass(part, 52, 100, {x, y, z})

    for degrees <- [5, 37] do
      tilted = tilt(part, {1, 2, 3}, degrees)

      # Adaptive integration took half a minute here and blocked every other call.
      {time, _} =
        :timer.tc(fn ->
          assert_mass(tilted, 52, 100, tilted_point({x, y, z}, {1, 2, 3}, degrees))
        end)

      assert time < 2_000_000
    end
  end

  test "tilted holes and drilled spheres integrate along curved trims" do
    # An oblique cut stretches the hole's section by 1 / cos(35 degrees).
    angle = 35 * @pi / 180
    drill = ok(OCEx.cylinder(3, 100)) |> move({0, 0, -50}) |> tilt({1, 0, 0}, 35)
    plate = ok(OCEx.box(40, 40, 8)) |> move({-20, -20, -4})
    drilled = ok(OCEx.cut(plate, drill))
    assert_valid(drilled)
    assert_close(volume(drilled), 12_800 - 72 * @pi / :math.cos(angle), 1.0e-7)
    close_point(center(drilled), {0, 0, 0}, 1.0e-6)

    # What remains of a drilled sphere depends only on the height of the hole.
    drill = ok(OCEx.cylinder(3, 20)) |> move({0, 0, -10})
    ring = ok(OCEx.cut(ok(OCEx.sphere(5)), drill))
    assert_mass(ring, @pi * 8 ** 3 / 6, 80 * @pi + 48 * @pi, {0, 0, 0})
  end

  test "fillets and chamfers join planes, cylinders, spheres, tori and cones" do
    box = ok(OCEx.box(10, 14, 18))
    rounded = ok(OCEx.fillet(box, ok(OCEx.edges(box)), 2))
    {a, b, c, r} = {6, 10, 14, 2}
    inner = 2 * (a * b + b * c + c * a)

    assert_mass(
      rounded,
      a * b * c + inner * r + @pi * r * r * (a + b + c) + 4 / 3 * @pi * r ** 3,
      inner + 2 * @pi * r * (a + b + c) + 4 * @pi * r * r,
      {5, 7, 9}
    )

    rod = ok(OCEx.cylinder(6, 10))

    rim =
      Enum.filter(ok(OCEx.edges(rod)), fn edge ->
        info = ok(OCEx.edge_info(edge))
        info.type == :circle and elem(info.center, 2) > 5
      end)

    # The rim loses a corner region of area r² (1 - pi / 4), by Pappus.
    rolled = ok(OCEx.fillet(rod, rim, 2))
    lost = 2 * @pi * (4 * 4 + 2 * 2 * 2 / 2 - (4 * @pi + 8 / 3))
    assert_close(volume(rolled), 360 * @pi - lost)
    torus = 2 * @pi * (4 * 2 * @pi / 2 + 2 * 2)
    assert_close(area(rolled), 36 * @pi + 2 * @pi * 6 * 8 + torus + 16 * @pi)

    beveled = ok(OCEx.chamfer(rod, rim, 2))
    assert_close(volume(beveled), 36 * @pi * 8 + @pi * 2 / 3 * (36 + 24 + 16))
    slope = @pi * (6 + 4) * :math.sqrt(8)
    assert_close(area(beveled), 36 * @pi + 96 * @pi + slope + 16 * @pi)
  end

  # The region under y = 4 h t (1 - t), 6 wide and 4 high. Its area is 2/3 of the
  # bounding box, and it is as steep as 8/3 at both ends.
  defp arch do
    curve = ok(OCEx.bezier([{0, 0, 0}, {3, 8, 0}, {6, 0, 0}]))
    base = ok(OCEx.edge({6, 0, 0}, {0, 0, 0}))
    ok(OCEx.face(ok(OCEx.wire([curve, base]))))
  end

  defp arch_length, do: 3 * (:math.sqrt(1 + 64 / 9) + :math.asinh(8 / 3) * 3 / 8)

  defp wall(solid),
    do: Enum.max_by(ok(OCEx.faces(solid)), &elem(ok(OCEx.face_info(&1)).center, 1))

  test "an extruded spline matches its closed form" do
    assert_close(area(arch()), 16)
    lengths = for edge <- ok(OCEx.edges(arch())), do: ok(OCEx.edge_info(edge)).length
    assert_close(Enum.max(lengths), arch_length())

    body = ok(OCEx.extrude(arch(), {0, 0, 5}))
    assert_mass(body, 80, 32 + 5 * (6 + arch_length()), {3, 1.6, 2.5})
  end

  test "a revolved spline follows Pappus" do
    # The middle of the arch and of its outline are 8 from the axis.
    ring = ok(OCEx.revolve(move(arch(), {5, 0, 0}), {0, 0, 0}, {0, 1, 0}, 360))
    assert_mass(ring, 16 * @pi * 16, 16 * @pi * (arch_length() + 6), {0, 1.6, 0})
  end

  test "an offset spline is longer by the angle it turns" do
    body = ok(OCEx.extrude(arch(), {0, 0, 5}))
    turn = 2 * :math.atan(8 / 3)

    for distance <- [0.5, -0.5] do
      moved = ok(OCEx.offset(wall(body), distance))
      assert_close(area(moved), 5 * (arch_length() + distance * turn))
    end
  end

  test "a ruled twist matches its closed form" do
    corners = [{-5, -5, 0}, {5, -5, 0}, {5, 5, 0}, {-5, 5, 0}]
    sides = for {a, b} <- Enum.zip(corners, tl(corners) ++ [hd(corners)]), do: ok(OCEx.edge(a, b))
    square = ok(OCEx.wire(sides))

    for degrees <- [10, 25, 40] do
      top = square |> tilt({0, 0, 1}, degrees) |> move({0, 0, 12})
      twist = ok(OCEx.loft([square, top]))
      # The section at s is the square, scaled by |(1 - s) + s e^(i a)|.
      shrink = (1 - :math.cos(degrees * @pi / 180)) / 3
      assert_close(volume(twist), 1200 * (1 - shrink))
      close_point(center(twist), {0, 0, 6}, 1.0e-9)
    end
  end

  test "a hole through a spline wall is taken off" do
    drill = ok(OCEx.cylinder(1, 10)) |> tilt({1, 0, 0}, -90) |> move({3, -1, 2.5})
    drilled = ok(OCEx.cut(ok(OCEx.extrude(arch(), {0, 0, 5})), drill))
    # The edge of the hole is an approximation.
    assert_close(volume(drilled), 80 - 4 * @pi * 35 / 36, 1.0e-6)
  end

  test "a loft between splines is measured in no time" do
    points = [{8, 0, 0}, {3, 6, 0}, {-5, 5, 0}, {-7, -2, 0}, {1, -7, 0}]
    spline = ok(OCEx.spline(points))
    wire = ok(OCEx.wire([spline, ok(OCEx.edge(List.last(points), hd(points)))]))
    top = wire |> tilt({0, 0, 1}, 30) |> move({0, 0, 10})
    body = ok(OCEx.loft([wire, top]))

    # Each of these took 6 seconds.
    {time, _} = :timer.tc(fn -> {volume(body), center(body), area(body)} end)
    assert time < 1_000_000
  end

  test "each stored face has the area its boundary encloses" do
    faces = ok(OCEx.faces(ok(OCEx.cone(4, 2, 3))))
    side = @pi * 6 * :math.sqrt(4 + 9)

    for {face, expected} <- Enum.zip(Enum.sort_by(faces, &area/1), [4 * @pi, 16 * @pi, side]),
        do: assert_close(area(face), expected)

    for face <- faces, do: assert_close(ok(OCEx.face_info(face)).area, area(face))
  end

  # Imported shapes can have forms that OCEx's own operations don't make.
  defp reimport(shape, edits) do
    text =
      Enum.reduce(edits, ok(OCEx.to_brep(shape)), fn {pattern, replacement}, text ->
        assert text =~ pattern
        String.replace(text, pattern, replacement)
      end)

    ok(OCEx.from_brep(text))
  end

  defp curved_face(solid),
    do: Enum.find(ok(OCEx.faces(solid)), &(ok(OCEx.face_info(&1)).type != :plane))

  test "an edge that stops short of its vertex adds the same gap for any edge order" do
    height = 1.0e-6
    disk = ok(OCEx.cylinder(2, height))
    face = curved_face(ok(OCEx.common(disk, ok(OCEx.box(4, 4, 2)))))
    assert_in_delta area(face), @pi * height, 1.0e-15

    [_, edges] = Regex.run(~r/\nWi\n\n\d+\n([^*]+) \*/, ok(OCEx.to_brep(face)))
    uses = edges |> String.split() |> Enum.chunk_every(2)
    straight = ~r/^(\d  .*) 0 1e-06$/m
    assert length(Regex.scan(straight, ok(OCEx.to_brep(face)))) == 5

    for turn <- 0..3 do
      {first, last} = Enum.split(uses, turn)
      order = Enum.map_join(last ++ first, " ", &Enum.join(&1, " "))
      short = reimport(face, [{edges, order}, {straight, "\\1 0 9e-07"}])
      assert_valid(short)
      assert_in_delta area(short), @pi * height, 1.0e-12 * height
    end
  end

  test "a cone that passes its apex counts both sides" do
    # Radius 4 shrinks along a slant of 25/3 to -1, which is 1 on the other side.
    slant = "8.3333333333333339"

    face =
      reimport(curved_face(ok(OCEx.cone(4, 1, 4))), [
        {"1 0 5 1 0 \n", "1 0 #{slant} 1 0 \n"},
        {~r/^2 0 0 4 0 0 1 1 0 -0 -0 1 0 1$/m, "2 0 0 6.666666666666667 0 0 1 -1 0 0 0 -1 0 1"},
        {~r/^1 -\S+ 4$/m, "-1 0 6.66666666666667"},
        {~r/^(1  2 0|3  3 4CN 1 0) 0 5$/m, "\\1 0 #{slant}"}
      ])

    assert_valid(face)
    assert_close(area(face), 17 * @pi / 0.6, 1.0e-8)
    assert_in_delta elem(ok(OCEx.face_info(face)).center, 2), 104 / 51, 1.0e-8
  end

  test "a scaled location scales measurements" do
    doubled = [
      {"Locations 0\n", "Locations 1\n1\n 2 0 0 0\n 0 2 0 0\n 0 0 2 0\n"},
      {~r/\n\+1 0 \n*$/, "\n+1 1 \n"}
    ]

    line = reimport(ok(OCEx.edge({0, 0, 0}, {1, 0, 0})), doubled)
    assert_close(ok(OCEx.length(line)), 2)
    assert_close(ok(OCEx.edge_info(line)).length, 2)

    disk = ok(OCEx.face(ok(OCEx.wire([ok(OCEx.circle(3))]))))
    big = reimport(disk, doubled)
    assert_close(area(big), 36 * @pi)
    assert_close(ok(OCEx.face_info(big)).area, 36 * @pi)
    assert_close(ok(OCEx.length(big)), 12 * @pi)
  end

  test "geometry outside the solid doesn't cost its center any digits" do
    far = ok(OCEx.edge({1.0e12, 0, 0}, {1.0e12, 1, 0}))
    thin = ok(OCEx.box(0.0001, 2, 3))

    for parts <- [[far, thin], [thin, far]] do
      {x, y, z} = center(ok(OCEx.compound(parts)))
      assert_in_delta x, 0.00005, 1.0e-15
      close_point({0, y, z}, {0, 1, 1.5}, 1.0e-12)
    end
  end

  test "area counts every span of a surface that has kinks" do
    fixture = fn name ->
      ok(OCEx.from_brep(File.read!(Path.join([__DIR__, "fixtures", name <> ".brep"]))))
    end

    # The outline dips over the kink for a moment, and the surface is steep beyond it.
    assert_in_delta area(fixture.("kinked-surface")), 0.954386413, 1.0e-9
    # Half of this 2 x 1 rectangle belongs to a span of a millionth, at a parameter of 524288.
    assert_close(area(fixture.("short-span")), 2)
  end

  test "length follows a curve that folds back for a moment" do
    points = [{0, 0, 0}, {200.9, 0.0001, 0}, {-48.2, 0.0002, 0}, {252.7, 0.0003, 0}]
    # It goes back by 0.256 along X, and Y hardly matters.
    assert_in_delta ok(OCEx.length(ok(OCEx.bezier(points)))), 252.7 + 2 * 0.256, 1.0e-6
  end

  test "a face without area still has info" do
    # The wire of this sphere is internal, so it bounds nothing.
    face = reimport(hd(ok(OCEx.faces(ok(OCEx.sphere(2))))), [{~r/\n\+2 0 \*/, "\ni2 0 *"}])
    assert %{type: :sphere, area: +0.0} = ok(OCEx.face_info(face))
  end

  property "moments follow a drilled block through placement and reflection" do
    check all(
            [w, d, h] <- list_of(integer(8..40), length: 3),
            radius <- integer(1..3),
            degrees <- integer(-180..180),
            axis <- member_of([{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 2, 3}, {-3, 1, 2}]),
            shift <- tuple({integer(-500..500), integer(-500..500), integer(-500..500)}),
            max_runs: @runs
          ) do
      drill = ok(OCEx.cylinder(radius, h + 2)) |> move({w / 4, d / 2, -1})
      body = ok(OCEx.cut(ok(OCEx.box(w, d, h)), drill))
      hole = @pi * radius * radius
      section = w * d - hole

      {volume, area} =
        if w / 4 >= radius + 0.01 and d / 2 > radius,
          do: {section * h, 2 * section + 2 * (w + d) * h + 2 * @pi * radius * h},
          else: {volume(body), area(body)}

      placed = body |> tilt(axis, degrees) |> move(shift)
      mirrored = ok(OCEx.mirror(placed, {1, 2, 3}, {1, -2, 1}))

      for shape <- [body, placed, mirrored] do
        assert_close(volume(shape), volume, 1.0e-9)
        assert_close(area(shape), area, 1.0e-9)
      end

      # Undoing the reflection returns the center to where the placement put it.
      back = ok(OCEx.mirror(mirrored, {1, 2, 3}, {1, -2, 1}))
      close_point(center(back), center(placed), 1.0e-7)

      expected = center(body) |> tilted_point(axis, degrees) |> moved_point(shift)
      close_point(center(placed), expected, 1.0e-7)
    end
  end

  defp moved_point({x, y, z}, {a, b, c}), do: {x + a, y + b, z + c}

  defp tilted_point({x, y, z}, {i, j, k}, degrees) do
    size = :math.sqrt(i * i + j * j + k * k)
    {i, j, k} = {i / size, j / size, k / size}
    {c, s} = {:math.cos(degrees * @pi / 180), :math.sin(degrees * @pi / 180)}
    along = (i * x + j * y + k * z) * (1 - c)

    {x * c + (j * z - k * y) * s + i * along, y * c + (k * x - i * z) * s + j * along,
     z * c + (i * y - j * x) * s + k * along}
  end
end
