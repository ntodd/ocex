defmodule OCEx.CrashTest do
  # Each of these calls used to segfault inside OCCT. They run in a VM of their own, so
  # that a toolkit without the patch fails one test and doesn't end the whole run.
  use ExUnit.Case, async: true

  @fixtures Path.expand("fixtures/crashes", __DIR__)

  test "drafting the side of a pointed cone" do
    results =
      quote do
        {:ok, cone} = OCEx.cone(5, 0, 10)
        {:ok, faces} = OCEx.faces(cone)
        for f <- faces, do: OCEx.draft(cone, [f], {0, 0, 1}, 5, {0, 0, 0}, {0, 0, 1})
      end
      |> run()

    assert results == List.duplicate({:error, :draft_failed}, 2)
  end

  test "drafting a face whose new edge has no projection on its neighbor" do
    result =
      quote do
        {:ok, body} = OCEx.from_brep(unquote(brep("missing-projection")))
        {:ok, faces} = OCEx.faces(body)

        OCEx.draft(
          body,
          [Enum.fetch!(faces, 1)],
          {0, 1, 0},
          1.0030014742309419,
          {2, 2, 2},
          {0, 1, 0}
        )
      end
      |> run()

    assert result == {:error, :kernel_error}
  end

  test "offsetting a lofted quarter disk by intersection" do
    results =
      quote do
        {:ok, arc} = OCEx.arc({0, 0, 0}, {0, 0, 1}, {1, 0, 0}, 5, 0, 90)
        {:ok, chord} = OCEx.edge({0, 5, 0}, {5, 0, 0})
        {:ok, wire} = OCEx.wire([arc, chord])
        {:ok, top} = OCEx.translate(wire, {0, 0, 10})
        {:ok, body} = OCEx.loft([wire, top])
        for d <- [-3, -1, 2], do: OCEx.offset(body, d, join: :intersection)
      end
      |> run()

    assert results == List.duplicate({:error, :offset_failed}, 3)
  end

  test "loading a solid with several outer shells" do
    call = quote do: OCEx.from_brep(unquote(brep("nested-shells")))
    assert run(call) == {:error, :invalid_shape}
  end

  test "chamfering an edge whose wire comes apart" do
    result = blend(:chamfer, "unclosed-wire", [10], 6.771394941720231)
    assert result == {:error, :invalid_shape}
  end

  test "chamfering along an unbounded guide" do
    result = blend(:chamfer, "unbounded-guide", [8, 7], 3.7465537465718004)
    assert result == {:error, :kernel_error}
  end

  test "chamfering into a corner that no plate can fill" do
    result = blend(:chamfer, "missing-plate", [21], 1.2213450245337052)
    assert result == {:error, :operation_failed}
  end

  test "filleting next to a surface without a 3D trace" do
    result = blend(:fillet, "missing-trace", [2, 27, 28, 8], 7.443442175703145)
    assert result == {:error, :operation_failed}
  end

  test "filleting two edges that end on different edges of a corner" do
    result = blend(:fillet, "missing-pivot", [27, 60], 2.2570999365381272)
    assert result == {:error, :operation_failed}
  end

  test "filleting a corner between faces that don't share the edge" do
    result = blend(:fillet, "foreign-arc", [4, 7], 2.2306115826235384)
    assert result == {:error, :operation_failed}
  end

  test "filleting beside a surface without a face to continue on" do
    result = blend(:fillet, "missing-neighbor", [1], 1.5885771922429965)
    assert result == {:error, :operation_failed}
  end

  test "filleting past the last edge at a corner" do
    result = blend(:fillet, "missing-edge", [3], 0.6578266184737638)
    assert result == {:error, :operation_failed}
  end

  test "filleting onto an extended face without a matching curve" do
    result = blend(:fillet, "unmatched-curve", [34], 0.7282089389356251)
    assert result == {:error, :operation_failed}
  end

  test "filleting edges that lose a vertex" do
    result = blend(:fillet, "missing-vertex", [1, 11], 1.1868728105689694)
    # The step at which OCCT gives up differs between platforms.
    assert result in [{:error, :kernel_error}, {:error, :operation_failed}]
  end

  test "filleting up to a closed edge without a curve on its face" do
    result = blend(:fillet, "missing-pcurve", [6], 0.2810967523587982)
    assert result == {:error, :operation_failed}
  end

  test "shelling when two offset faces meet without an edge" do
    result =
      quote do
        {:ok, body} = OCEx.from_brep(unquote(brep("missing-section")))
        {:ok, faces} = OCEx.faces(body)
        open = Enum.map([1, 3], &Enum.fetch!(faces, &1))
        OCEx.shell(body, open, -0.7490132158512566, join: :arc)
      end
      |> run()

    # The step at which OCCT gives up differs between platforms.
    assert result in [{:error, :invalid_solid}, {:error, :operation_failed}]
  end

  test "thickening faces when a side wall can't be built" do
    assert thicken("missing-wall", -0.5963041402151418, :arc) == {:error, :thicken_failed}
  end

  test "thickening faces when an offset edge is unbounded" do
    result = thicken("unbounded-curve", 0.9261057618536006, :intersection)
    assert result == {:error, :invalid_solid}
  end

  defp blend(operation, fixture, edges, size) do
    quote do
      {:ok, body} = OCEx.from_brep(unquote(brep(fixture)))
      {:ok, edges} = OCEx.edges(body)

      OCEx.unquote(operation)(
        body,
        Enum.map(unquote(edges), &Enum.fetch!(edges, &1)),
        unquote(size)
      )
    end
    |> run()
  end

  defp thicken(fixture, thickness, join) do
    quote do
      {:ok, body} = OCEx.from_brep(unquote(brep(fixture)))
      {:ok, faces} = OCEx.faces(body)
      {:ok, sheet} = OCEx.sew(faces)
      OCEx.thicken(sheet, unquote(thickness), join: unquote(join))
    end
    |> run()
  end

  defp brep(name) do
    path = Path.join(@fixtures, name <> ".brep.gz")
    quote do: unquote(path) |> File.read!() |> :zlib.gunzip()
  end

  # The result of the code, with each shape in it replaced by :shape.
  defp run(code) do
    code =
      quote do
        plain = fn
          {:ok, _} -> {:ok, :shape}
          other -> other
        end

        result = unquote(code)
        result = if is_list(result), do: Enum.map(result, plain), else: plain.(result)
        IO.puts("result: " <> inspect(result))
      end

    ebin = Path.join(:code.lib_dir(:ocex), "ebin")
    args = ["--erl", "+S 2:2", "-pa", ebin, "-e", Macro.to_string(code)]

    {output, status} =
      System.cmd(System.find_executable("elixir"), args,
        env: [{"ERL_CRASH_DUMP", "/dev/null"}],
        stderr_to_stdout: true
      )

    assert status == 0, "the VM exited with status #{status}\n#{output}"
    [_, result] = String.split(output, "result: ")
    {result, _} = Code.eval_string(result)
    result
  end
end
