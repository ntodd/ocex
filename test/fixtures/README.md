# Shape fixtures

## Rolled edge section

`rolled-edge.brep` is a 10 × 10 mm crop of the procedurally modeled edge roll
from Smith's public iPhone fit-dummy example. It contains a smooth multi-section
loft clipped to its nominal envelope; it is not imported Apple CAD geometry.

The crop spans X=30..40, Y=0..10, Z=0..8.75. At Z=0.085 the measured side
station is Y=1.20. The unconstrained smooth loft has a main region and a thin
extra strip at this plane; it is deliberately not simplified to a rectangle.
The test preserves both section faces and verifies material/empty-space probes.
The old solid-first common operation returned a B-spline-supported face and
`:non_planar_profile` at this station. Plane-first intersection retains planar
support. Keep the fixture to test that case without rebuilding the full phone.

## Extended splines

`extended-splines.brep` is a cube that spans -0.5..1.5 on each axis. Each side is
a bilinear B-spline surface with knots at 0 and 1, and its outline runs to -0.5
and 1.5, past the knots. OCCT extrapolates the spline there, so the solid is
valid, but its poles don't enclose it. The test measures distances from a grid of
points. A classifier that skips faces by their poles has to leave these faces in.

## Kinked surfaces

Both are single B-spline faces of degree one, written by a small OCCT program, to test
areas. `kinked-surface.brep` is flat up to V=1023/1024 and rises by 1 after that. Its upper
outline is the parabola V=1-(U-7/16)^2, which crosses the kink twice close together. The
area was summed over 4 million strips. `short-span.brep` is a 2 x 1 rectangle with U knots
at 524288, 524288+2^-20 and 524289, and the short span covers half of it.
