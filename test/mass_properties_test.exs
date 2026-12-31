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

  test "spline surfaces still use the adaptive integrator" do
    # The region under y = 4 h t (1 - t) has area 2/3 of its bounding box.
    curve = ok(OCEx.bezier([{0, 0, 0}, {3, 8, 0}, {6, 0, 0}]))
    base = ok(OCEx.edge({6, 0, 0}, {0, 0, 0}))
    profile = ok(OCEx.face(ok(OCEx.wire([curve, base]))))
    assert_close(area(profile), 16)

    body = ok(OCEx.extrude(profile, {0, 0, 5}))
    assert_valid(body)
    assert_close(volume(body), 80, 1.0e-7)
    close_point(center(body), {3, 1.6, 2.5})

    # Arc length of y = 4 h t (1 - t) for a 6 by 4 arch.
    s = 4 * 4 / 6
    arc = 6 / 2 * (:math.sqrt(1 + s * s) + :math.asinh(s) / s)
    # OCCT's default quadrature for an extruded spline is good to three digits.
    assert_close(area(body), 32 + 5 * (6 + arc), 1.0e-3)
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
