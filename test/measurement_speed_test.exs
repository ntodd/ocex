defmodule OCEx.MeasurementSpeedTest do
  # OCEx runs one native call at a time. Next to other tests, these would also time
  # the wait for their calls.
  use ExUnit.Case, async: false
  import OCEx.TestHelpers

  defp time(body) do
    {time, _} =
      :timer.tc(fn -> {volume(body), ok(OCEx.center_of_mass(body)), ok(OCEx.area(body))} end)

    time
  end

  test "a tilted L-shaped part is measured in no time" do
    step = ok(OCEx.translate(ok(OCEx.box(1, 2, 3)), {5, 0, 1}))
    part = ok(OCEx.clean(ok(OCEx.fuse(ok(OCEx.box(6, 4, 2)), step))))

    # Adaptive integration took half a minute here and blocked every other call.
    for degrees <- [5, 37] do
      assert time(ok(OCEx.rotate(part, {0, 0, 0}, {1, 2, 3}, degrees))) < 1_000_000
    end
  end

  test "a loft between splines is measured in no time" do
    points = [{8, 0, 0}, {3, 6, 0}, {-5, 5, 0}, {-7, -2, 0}, {1, -7, 0}]
    spline = ok(OCEx.spline(points))
    wire = ok(OCEx.wire([spline, ok(OCEx.edge(List.last(points), hd(points)))]))
    turned = ok(OCEx.rotate(wire, {0, 0, 0}, {0, 0, 1}, 30))
    body = ok(OCEx.loft([wire, ok(OCEx.translate(turned, {0, 0, 10}))]))

    # Each of these took 6 seconds.
    assert time(body) < 1_000_000
  end
end
