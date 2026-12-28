defmodule OCEx.RaytraceTest do
  use ExUnit.Case
  use ExUnitProperties

  alias OCEx.Raytrace
  alias OCEx.Raytrace.{Frame, Worker}

  @camera %{
    width: 96,
    height: 80,
    span: 4.0,
    center: {0, 0, 0},
    right: {1, 0, 0},
    up: {0, 1, 0},
    view: {0, 0, 1}
  }
  @layer %{
    color: {220, 32, 32},
    vertices: [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}],
    triangles: [{0, 1, 2}, {0, 2, 3}]
  }
  @runs String.to_integer(System.get_env("OCEX_PROPERTY_RUNS", "16"))
  if @runs < 1, do: raise("OCEX_PROPERTY_RUNS must be positive")

  test "orthographic square, background and nearest surface survive scheduling and translation" do
    upper = %{
      @layer
      | vertices: Enum.map(@layer.vertices, fn {x, y, _} -> {x / 2, y / 2, 1} end),
        color: {22, 220, 20}
    }

    for quality <- [:draft, :final] do
      assert {:ok, rgb} = Raytrace.render(@camera, [@layer, upper], quality: quality, threads: 1)
      assert byte_size(rgb) == 96 * 80 * 3
      assert {:ok, ^rgb} = Raytrace.render(@camera, [upper, @layer], quality: quality, threads: 4)
      assert pixel(rgb, 0, 0) == {240, 245, 250}
      assert {r, g, _} = pixel(rgb, 48, 40)
      assert g > r + 60
      assert {r, g, _} = pixel(rgb, 29, 40)
      assert r > g + 60
      assert elem(pixel(rgb, 34, 40), 0) < elem(pixel(rgb, 28, 40), 0)
    end
  end

  test "an offset marker projects above and right in a tilted camera" do
    camera = %{@camera | up: {0, 0.8, 0.6}, view: {0, -0.6, 0.8}}

    marker = %{
      @layer
      | vertices: for({x, y, _} <- @layer.vertices, do: {1 + x / 4, 1 + y / 4, 0})
    }

    assert {:ok, rgb} = Raytrace.render(camera, [marker])
    assert {r, g, _} = pixel(rgb, 72, 21)
    assert r > g + 60
    for {x, y} <- [{24, 21}, {72, 59}, {24, 59}], do: assert(pixel(rgb, x, y) == {240, 245, 250})
  end

  test "BVH traversal over a subdivided plane preserves its silhouette and lighting" do
    vertices = for y <- -8..8, x <- -8..8, do: {x / 8, y / 8, 0}

    triangles =
      for y <- 0..15,
          x <- 0..15,
          i = 17 * y + x,
          t <- [{i, i + 1, i + 18}, {i, i + 18, i + 17}],
          do: t

    grid = %{@layer | vertices: vertices, triangles: triangles}
    assert {:ok, flat} = Raytrace.render(@camera, [@layer])
    assert {:ok, subdivided} = Raytrace.render(@camera, [grid])

    for {a, b} <- Enum.zip(:binary.bin_to_list(flat), :binary.bin_to_list(subdivided)),
        do: assert_in_delta(a, b, 1)
  end

  test "draft lighting stays even across a flat, unoccluded patch" do
    layer = %{@layer | color: {128, 128, 128}}
    assert {:ok, rgb} = Raytrace.render(@camera, [layer])
    values = for y <- 24..55, x <- 32..63, do: elem(pixel(rgb, x, y), 0)
    mean = Enum.sum(values) / length(values)
    variance = Enum.sum(for v <- values, do: (v - mean) * (v - mean)) / length(values)
    assert_in_delta mean, 122, 3
    assert :math.sqrt(variance) < 3
  end

  property "scaling and translating a mesh and camera together preserve the entire image" do
    check all(
            shift <- integer(-100_000_000..100_000_000),
            power <- integer(-9..10),
            max_runs: @runs
          ) do
      factor = :math.pow(2, power)

      vertices =
        for {x, y, z} <- @layer.vertices,
            do: {shift + x * factor, shift + y * factor, shift + z * factor}

      camera = %{@camera | center: {shift, shift, shift}, span: @camera.span * factor}
      assert {:ok, rgb} = Raytrace.render(@camera, [@layer], threads: 1)
      assert {:ok, ^rgb} = Raytrace.render(camera, [%{@layer | vertices: vertices}], threads: 2)
    end
  end

  test "bad dimensions, sample budgets, axes, colors and indices fail without allocating images" do
    for camera <- [
          %{@camera | width: 0},
          %{@camera | width: 2_147_483_648},
          %{@camera | span: -1},
          %{@camera | right: @camera.view},
          %{@camera | view: {0, 0, -1}},
          %{@camera | height: 2048, width: 1024}
        ] do
      assert {:error, :invalid_scene} = Raytrace.render(camera, [@layer], quality: :final)
    end

    for layers <- [
          [],
          List.duplicate(@layer, 65),
          [%{@layer | color: {-1, 1, 1}}],
          [%{@layer | triangles: []}],
          [%{@layer | triangles: [{1, 1, 2}]}],
          [%{@layer | triangles: [{0, 1, 4}]}],
          [%{@layer | triangles: [{-1, 1, 2}]}],
          [%{@layer | vertices: [{:bad, 0, 0}]}],
          [%{@layer | vertices: [1 | 2]}],
          [:bad]
        ] do
      assert {:error, :invalid_scene} = Raytrace.render(@camera, layers)
    end

    for opts <- [
          [threads: 0],
          [threads: 9],
          [quality: :unlimited],
          [timeout: 0],
          [timeout: 120_001],
          [foo: 0],
          [threads: 1, threads: 2]
        ] do
      assert {:error, :invalid_options} = Raytrace.render(@camera, [@layer], opts)
    end
  end

  test "untrusted protocol fields are rejected by the executable itself" do
    {:ok, body} = Frame.encode(@camera, [@layer], :draft, 1)
    size = byte_size(body)

    for malformed <- [
          <<>>,
          "bad",
          body <> <<1>>,
          binary_part(body, 0, size - 1),
          replace(body, 3, <<0>>),
          replace(body, 4, <<0xFFFFFFFF::32>>),
          replace(body, 12, <<0::32>>),
          replace(body, 16, <<9::32>>),
          replace(body, 20, <<0x7FF0000000000000::64>>),
          replace(body, 44, <<0x7FF8000000000000::64>>),
          replace(body, 124, <<0xFFFFFFFF::32>>),
          replace(body, 131, <<0xFFFFFFFF::32>>),
          replace(body, 135, <<0xFFFFFFFF::32>>),
          replace(body, 139, <<0x7FF8000000000000::64>>),
          replace(body, size - 4, <<4::32>>)
        ] do
      assert {:error, :invalid_scene} = Worker.run(exe(), malformed, 96 * 80 * 3, 2000)
    end

    assert {:ok, _} = OCEx.box(1, 1, 1)
  end

  test "an oversized length is rejected before the helper waits for the payload" do
    port = Port.open({:spawn_executable, exe()}, [:binary, :exit_status])
    assert Port.command(port, <<20_971_521::32>>)
    assert_receive {^port, {:exit_status, 2}}, 3000
  end

  property "out-of-range native indices cannot read beyond a vertex array" do
    {:ok, frame} = Frame.encode(@camera, [@layer], :draft, 1)

    check all(index <- integer(4..0xFFFFFFFF), slot <- integer(1..6), max_runs: @runs) do
      bad = replace(frame, byte_size(frame) - 4 * slot, <<index::32>>)
      assert {:error, :invalid_scene} = Worker.run(exe(), bad, 96 * 80 * 3, 2000)
    end
  end

  @tag :tmp_dir
  test "missing, crashed and malformed helpers are tagged without leaking a reply", %{
    tmp_dir: tmp
  } do
    assert {:error, :renderer_unavailable} = Worker.run(Path.join(tmp, "missing"), "x", 3, 2000)

    for {script, error} <- [
          {"kill -KILL $$", :renderer_failed},
          {"printf xyz", :invalid_render_response},
          {"printf 'RGB\\001\\377\\377\\377\\377'", :invalid_render_response},
          {"printf 'a%.0s' 12345678; printf '123456789012345678901234567890123456789'",
           :invalid_render_response}
        ] do
      path = Path.join(tmp, "fixture")
      File.write!(path, "#!/bin/sh\n" <> script <> "\n")
      File.chmod!(path, 0o700)
      assert {:error, ^error} = Worker.run(path, "x", 3, 2000)
    end

    refute_receive {_port, {:data, _}}, 20
  end

  test "timeout, task cancellation and a full supervisor bound real OS children" do
    heavy = %{@camera | width: 1024, height: 1024}
    run = fn -> Raytrace.render(heavy, [@layer], threads: 1, quality: :final) end

    timed =
      Task.async(fn ->
        Raytrace.render(heavy, [@layer], threads: 1, quality: :final, timeout: 300)
      end)

    assert eventually(fn -> length(children()) == 1 end)
    [timed_pid] = children()
    assert {:error, :render_timeout} = Task.await(timed)
    assert eventually(fn -> gone?(timed_pid) end)

    tasks = for _ <- 1..2, do: Task.async(run)

    try do
      assert eventually(fn -> length(children()) == 2 end)
      pids = children()
      assert {:error, :renderer_busy} = run.()
      assert {:ok, _} = OCEx.box(2, 3, 4)
      for task <- tasks, do: Task.shutdown(task, :brutal_kill)
      assert eventually(fn -> children() == [] and Enum.all?(pids, &gone?/1) end)
      assert {:ok, _} = Raytrace.render(@camera, [@layer])
    after
      for task <- tasks, do: Task.shutdown(task, :brutal_kill)
    end
  end

  defp children do
    for port <- Port.list(),
        {:name, name} <- [Port.info(port, :name)],
        Path.basename(to_string(name)) == "ocex_raytrace",
        {:os_pid, pid} <- [Port.info(port, :os_pid)],
        do: pid
  end

  defp gone?(pid),
    do: match?({_, 1}, System.cmd("ps", ["-p", Integer.to_string(pid), "-o", "pid="]))

  defp eventually(f),
    do:
      Enum.any?(1..150, fn _ ->
        Process.sleep(10)
        f.()
      end)

  defp replace(data, index, value) do
    size = byte_size(value)
    <<a::binary-size(^index), _::binary-size(^size), b::binary>> = data
    a <> value <> b
  end

  defp exe, do: Application.app_dir(:ocex, "priv/ocex_raytrace")

  defp pixel(data, x, y),
    do: binary_part(data, (y * 96 + x) * 3, 3) |> :binary.bin_to_list() |> List.to_tuple()
end
