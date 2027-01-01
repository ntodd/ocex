# Times public operations on fixed parts, in one process, and records what each one returned.
#
#     mix run benchmarks/operations.exs --output=/tmp/after
#     mix run benchmarks/operations.exs --compare=/tmp/before,/tmp/after
#
# Setup is outside the timer. A case runs until its budget is spent, at least 7 times.
defmodule OCEx.OperationsBenchmark do
  def run(argv) do
    {opts, [], []} =
      OptionParser.parse(argv,
        strict: [output: :string, compare: :string, only: :string, budget: :integer]
      )

    case opts[:compare] do
      nil -> measure(opts)
      paths -> paths |> String.split(",") |> compare()
    end
  end

  defp measure(opts) do
    budget = Keyword.get(opts, :budget, 500) * 1000
    only = opts[:only]

    rows =
      for {name, setup, operation} <- cases(), only == nil or name =~ only do
        # Two warmups, and the first one is the recorded result.
        result = describe(operation.(setup.()))
        operation.(setup.())
        times = sample(setup, operation, budget, [])
        median = Enum.at(Enum.sort(times), div(length(times), 2))

        IO.puts(
          "#{String.pad_trailing(name, 34)} #{Float.round(median, 1)} us  (#{length(times)})"
        )

        {name, median, Enum.min(times), result}
      end

    if path = opts[:output], do: File.write!(path, :erlang.term_to_binary(rows))
  end

  defp sample(_, _, budget, times) when budget <= 0 and length(times) >= 7, do: times
  defp sample(_, _, _, times) when length(times) >= 500, do: times

  defp sample(setup, operation, budget, times) do
    input = setup.()
    started = System.monotonic_time(:nanosecond)
    {:ok, _} = operation.(input)
    elapsed = (System.monotonic_time(:nanosecond) - started) / 1000
    sample(setup, operation, budget - elapsed, [elapsed | times])
  end

  defp compare([before_path, after_path]) do
    [old, new] =
      for path <- [before_path, after_path],
          do: path |> File.read!() |> :erlang.binary_to_term()

    new = Map.new(new, fn {name, median, _, result} -> {name, {median, result}} end)

    ratios =
      for {name, before, _, result} <- old, {now, other} = new[name] do
        same = if same?(result, other), do: "", else: "  DIFFERENT RESULT"
        saved = Float.round(100 * (1 - now / before), 1)

        IO.puts(
          "#{String.pad_trailing(name, 34)} #{pad(before)} -> #{pad(now)} us  #{saved}% less#{same}"
        )

        now / before
      end

    mean = :math.exp(Enum.sum(Enum.map(ratios, &:math.log/1)) / length(ratios))

    IO.puts(
      "geometric mean: #{Float.round(100 * (1 - mean), 1)}% less time, #{length(ratios)} cases"
    )
  end

  defp pad(us), do: us |> Float.round(1) |> to_string() |> String.pad_leading(9)

  # Geometry is compared by its topology counts and measurements.
  defp describe({:ok, %OCEx.Shape{} = shape}) do
    counts =
      for kind <- [:solids, :faces, :edges, :vertices],
          do: length(ok(apply(OCEx, kind, [shape])))

    size = for kind <- [:volume, :area, :length], do: ok(apply(OCEx, kind, [shape]))
    {:shape, counts, size, OCEx.bounds(shape)}
  end

  defp describe({:ok, [%OCEx.Shape{} | _] = shapes}),
    do: {:value, for(shape <- shapes, do: describe({:ok, shape}))}

  defp describe({:ok, %{} = fields}),
    do: {:value, Map.new(fields, fn {key, value} -> {key, describe({:ok, value})} end)}

  defp describe({:ok, value}), do: {:value, value}

  defp same?({:shape, counts, size, bounds}, {:shape, counts, other_size, other_bounds}),
    do: close?(size, other_size) and close?(bounds, other_bounds)

  defp same?({:value, a}, {:value, b}), do: close?(a, b)
  defp same?(a, b), do: a == b

  defp close?(a, b) when is_number(a) and is_number(b),
    do: abs(a - b) <= 1.0e-7 * Enum.max([1, abs(a), abs(b)])

  defp close?(a, b) when is_list(a) and is_list(b),
    do: length(a) == length(b) and Enum.all?(Enum.zip(a, b), fn {x, y} -> close?(x, y) end)

  defp close?({:shape, _, _, _} = a, {:shape, _, _, _} = b), do: same?(a, b)

  defp close?(a, b) when is_tuple(a) and is_tuple(b),
    do: close?(Tuple.to_list(a), Tuple.to_list(b))

  defp close?(a, b) when is_map(a) and is_map(b), do: close?(Enum.sort(a), Enum.sort(b))
  defp close?(a, b), do: a == b

  defp ok({:ok, value}), do: value

  defp at(shape, vector), do: ok(OCEx.translate(shape, vector))

  # A plate with rounded corners and 12 countersunk holes.
  defp plate do
    body = ok(OCEx.box(120, 80, 6))

    corners =
      Enum.filter(ok(OCEx.edges(body)), fn edge ->
        {:ok, %{start: {x, y, _}, end: {u, v, _}}} = OCEx.edge_info(edge)
        x == u and y == v
      end)

    body = ok(OCEx.fillet(body, corners, 8))

    tools =
      for x <- 0..3, y <- 0..2 do
        drill = ok(OCEx.cylinder(2, 8))
        sink = at(ok(OCEx.cone(2, 4, 2)), {0, 0, 5})
        at(ok(OCEx.fuse(drill, sink)), {15 + 30 * x, 15 + 25 * y, -1})
      end

    ok(OCEx.clean(ok(OCEx.cut_many(body, tools))))
  end

  # An open box with bosses, all in one solid.
  defp enclosure do
    block = ok(OCEx.box(90, 60, 25))

    top =
      Enum.filter(ok(OCEx.faces(block)), fn face ->
        match?({:ok, %{normal: {_, _, z}}} when z > 0.9, OCEx.face_info(face))
      end)

    tray = ok(OCEx.shell(block, top, -2))

    bosses =
      for x <- [10, 80], y <- [10, 50] do
        post = ok(OCEx.cylinder(4, 18))
        ok(OCEx.cut(post, at(ok(OCEx.cylinder(1.5, 12)), {0, 0, 8}))) |> at({x, y, 1})
      end

    ok(OCEx.clean(ok(OCEx.fuse_many(tray, bosses))))
  end

  defp square(size, z) do
    points = [{0, 0, z}, {size, 0, z}, {size, size, z}, {0, size, z}]
    pairs = Enum.zip(points, tl(points) ++ [hd(points)])
    ok(OCEx.wire(for {a, b} <- pairs, do: ok(OCEx.edge(a, b))))
  end

  # Two spline outlines, one turned against the other.
  defp loft do
    points = [{8, 0, 0}, {3, 6, 0}, {-5, 5, 0}, {-7, -2, 0}, {1, -7, 0}]
    chord = ok(OCEx.edge(List.last(points), hd(points)))
    outline = ok(OCEx.wire([ok(OCEx.spline(points)), chord]))
    top = ok(OCEx.rotate(outline, {0, 0, 0}, {0, 0, 1}, 30)) |> at({0, 0, 10})
    ok(OCEx.loft([outline, top]))
  end

  defp cases do
    box = ok(OCEx.box(40, 30, 10))
    sphere = ok(OCEx.sphere(20))
    drill = ok(OCEx.cylinder(3, 40)) |> at({20, 15, -5})
    slot = ok(OCEx.box(12, 100, 3)) |> at({52, -10, 4})
    plate = plate()
    enclosure = enclosure()
    grid = for x <- 0..9, y <- 0..9, do: at(ok(OCEx.box(3, 3, 3)), {5 * x, 5 * y, 0})

    holes =
      for x <- 0..7, y <- 0..3, do: at(ok(OCEx.cylinder(2, 12)), {8 + 14 * x, 8 + 20 * y, -2})

    ribs = for x <- 0..11, do: at(ok(OCEx.box(3, 56, 10)), {4 + 7 * x, 2, 1})
    square = square(20, 0)
    face = ok(OCEx.face(square))
    disc = ok(OCEx.wire([ok(OCEx.circle(6))]))
    round_face = ok(OCEx.face(disc))
    font = File.read!(Path.join(:code.priv_dir(:ocex), "fonts/Graduate-Regular.ttf"))
    text = ok(OCEx.text("SMITH", font, 10)).shape
    lettering = ok(OCEx.extrude(text, {0, 0, 2}))
    slab = ok(OCEx.box(120, 80, 5))
    step = Path.join(System.tmp_dir!(), "ocex-operations.step")
    ok(OCEx.write_step(plate, step))

    path =
      ok(
        OCEx.wire([ok(OCEx.spline([{0, 0, 0}, {0, 5, 20}, {0, 0, 40}], {{0, 0, 1}, {0, 0, 1}}))])
      )

    top = {{0, 0, 100}, {0, 0, 1}, {1, 0, 0}}
    parts = [box: box, plate: plate, enclosure: enclosure, lettering: lettering]

    fixed = fn input -> fn -> input end end

    # Measurements are remembered by a shape, so each sample reads a new one.
    fresh = fn shape ->
      brep = ok(OCEx.to_brep(shape))
      fn -> ok(OCEx.from_brep(brep)) end
    end

    vertical = fn shape ->
      Enum.filter(ok(OCEx.edges(shape)), fn edge ->
        case OCEx.edge_info(edge) do
          {:ok, %{start: {x, y, z}, end: {u, v, w}}} ->
            abs(x - u) + abs(y - v) < 1.0e-6 and abs(z - w) > 5

          _ ->
            false
        end
      end)
    end

    first_face = fn shape -> Enum.take(ok(OCEx.faces(shape)), 1) end

    per_part =
      for {name, part} <- parts,
          {label, setup, operation} <- [
            {"translate", fixed.(part), &OCEx.translate(&1, {1, 2, 3})},
            {"rotate", fixed.(part), &OCEx.rotate(&1, {1, 2, 3}, {1, 1, 0}, 33)},
            {"clean", fixed.(part), &OCEx.clean/1},
            {"faces", fixed.(part), &OCEx.faces/1},
            {"edges", fixed.(part), &OCEx.edges/1},
            {"volume", fresh.(part), &OCEx.volume/1},
            {"area", fresh.(part), &OCEx.area/1},
            {"center_of_mass", fresh.(part), &OCEx.center_of_mass/1},
            {"bounds", fresh.(part), &OCEx.bounds/1},
            {"valid", fixed.(part), &OCEx.valid?/1},
            {"mesh", fresh.(part), &OCEx.mesh(&1, 0.05, 0.3)},
            {"to_brep", fixed.(part), &OCEx.to_brep/1},
            {"from_brep", fixed.(ok(OCEx.to_brep(part))), &OCEx.from_brep/1},
            {"section", fixed.(part), &OCEx.section(&1, {0, 0, 2}, {0, 0, 1})},
            {"drawing", fixed.(part),
             fn part -> OCEx.drawing(part, elem(top, 0), elem(top, 1), elem(top, 2)) end}
          ],
          do: {"#{label}/#{name}", setup, operation}

    loft = loft()

    spline_faces =
      for name <- [:volume, :area, :center_of_mass, :length],
          do: {"#{name}/loft", fresh.(loft), &apply(OCEx, name, [&1])}

    per_part ++
      spline_faces ++
      [
        {"box", fixed.(nil), fn _ -> OCEx.box(40, 30, 10) end},
        {"cylinder", fixed.(nil), fn _ -> OCEx.cylinder(5, 10) end},
        {"sphere", fixed.(nil), fn _ -> OCEx.sphere(5) end},
        {"mirror/plate", fixed.(plate), &OCEx.mirror(&1, {0, 0, 0}, {1, 0, 0})},
        {"scale/plate", fixed.(plate), &OCEx.scale(&1, 1.5)},
        {"cut/box", fixed.(box), &OCEx.cut(&1, drill)},
        {"cut/plate", fixed.(plate), &OCEx.cut(&1, slot)},
        {"cut/enclosure", fixed.(enclosure), &OCEx.cut(&1, at(drill, {20, 0, 0}))},
        {"fuse/box", fixed.(box), &OCEx.fuse(&1, drill)},
        {"fuse/plate", fixed.(plate), &OCEx.fuse(&1, slot)},
        {"common/plate", fixed.(plate), &OCEx.common(&1, slot)},
        {"cut_many/32_holes", fixed.(slab), &OCEx.cut_many(&1, holes)},
        {"cut/lettering", fixed.(slab), &OCEx.cut(&1, at(lettering, {10, 10, 4}))},
        {"fuse_many/12_ribs", fixed.(enclosure), &OCEx.fuse_many(&1, ribs)},
        {"compound/100", fixed.(grid), &OCEx.compound/1},
        {"fillet/box", fixed.({box, ok(OCEx.edges(box))}), fn {b, e} -> OCEx.fillet(b, e, 1) end},
        {"fillet/enclosure", fixed.({enclosure, vertical.(enclosure)}),
         fn {b, e} -> OCEx.fillet(b, Enum.take(e, 4), 1) end},
        {"chamfer/box", fixed.({box, ok(OCEx.edges(box))}),
         fn {b, e} -> OCEx.chamfer(b, e, 1) end},
        {"shell/plate", fixed.({box, first_face.(box)}), fn {b, f} -> OCEx.shell(b, f, -1) end},
        {"wire",
         fixed.(
           for(
             {a, b} <- [{{0, 0, 0}, {1, 0, 0}}, {{1, 0, 0}, {1, 1, 0}}],
             do: ok(OCEx.edge(a, b))
           )
         ), &OCEx.wire/1},
        {"face", fixed.(square), &OCEx.face/1},
        {"extrude/square", fixed.(face), &OCEx.extrude(&1, {0, 0, 5})},
        {"extrude/text", fixed.(text), &OCEx.extrude(&1, {0, 0, 2})},
        {"extrude/taper", fixed.(face), &OCEx.extrude(&1, {0, 0, 5}, taper: 3)},
        {"revolve", fixed.(face), &OCEx.revolve(&1, {-5, 0, 0}, {0, 1, 0}, 270)},
        {"loft", fixed.([square, square(12, 15)]), &OCEx.loft/1},
        {"sweep", fixed.({round_face, path}), fn {_, path} -> OCEx.sweep(disc, path) end},
        {"offset/face", fixed.(face), &OCEx.offset(&1, 1)},
        {"sew", fixed.(ok(OCEx.faces(box))), &OCEx.sew/1},
        {"text", fixed.(font), &OCEx.text("SMITH", &1, 10)},
        {"swept_volume/box", fixed.(box), &OCEx.swept_volume(&1, {5, 3, 20})},
        {"closest_points/near", fixed.({plate, at(sphere, {60, 40, 40})}),
         fn {a, b} -> OCEx.closest_points(a, b) end},
        {"closest_points/parts", fixed.({plate, at(enclosure, {5, 5, 9})}),
         fn {a, b} -> OCEx.closest_points(a, b) end},
        {"distance_to_point", fixed.(plate), &OCEx.distance_to_point(&1, {50, 30, 20})},
        {"edge_info", fixed.(hd(ok(OCEx.edges(plate)))), &OCEx.edge_info/1},
        {"face_info", fixed.(hd(ok(OCEx.faces(plate)))), &OCEx.face_info/1},
        {"write_step/plate", fixed.(plate), &OCEx.write_step(&1, step <> ".out")},
        {"read_step/plate", fixed.(step), &OCEx.read_step/1},
        {"write_stl/plate", fresh.(plate), &OCEx.write_stl(&1, step <> ".stl", 0.05, 0.3)},
        {"mesh/sphere", fresh.(sphere), &OCEx.mesh(&1, 0.03, 0.25)}
      ]
  end
end

OCEx.OperationsBenchmark.run(System.argv())
