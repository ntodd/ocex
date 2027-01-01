# Changelog

## Unreleased

- `swept_volume/2` works on round and conical holes and on round cavities wherever
  their seam is. It returned `:sweep_failed` if the seam was on the swept side (#22).

## 0.6.0

### Upgrading

Run `scripts/install-occt.sh` again, then rebuild OCEx in every project that uses the
toolkit, including those that stay on 0.5. The new patches change the layout of some OCCT
classes. See [Update an existing installation](installation.md#update-an-existing-installation).

`clean/1` returns `:clean_failed` if it can't simplify a body. It was `:invalid_shape`,
which read as if the body was wrong. Change any code that matches on the old error.

### New

- `OCEx.swept_volume/2` constructs the volume occupied by a solid during
  straight translation, including the space between its endpoint poses.

### Performance

Rebuilding whole models takes 52 to 65% less time on macOS and 46 to 62% less on Linux.
Over 100 operations the median saving is 50% and 53%. See the
[benchmark results](https://github.com/ntodd/ocex/blob/main/benchmarks/README.md).

That needs the new toolkit. OCEx still builds with the OCCT 7.9.3 installation you have,
but whole models then save only 6 to 12%.

- `volume/1`, `area/1`, `center_of_mass/1` and `face_info/1` integrate faces directly.
  Measuring a tilted part with L-shaped faces could take 30 seconds (#12), and the volume
  of a loft between two splines almost 20. Both now take less than a millisecond.
- Shapes with 40 or more edges are checked in parallel, and booleans run in parallel
  when their inputs have 60 or more faces in total. The installer patches data races in
  OCCT for this. With an older installation OCEx now uses one thread, also for the
  large batches that used several before.
- Most results that were checked twice are checked once, and faces and edges listed
  from a shape aren't checked again.
- The installer builds OCCT without signal conversion and with a patch that skips
  unused work in shape checks, booleans, point classification and fillets. Creating and
  releasing check results, and the boxes of a boolean's inputs, also use threads.

### Fixes

- Calls that crashed the VM inside OCCT return a tagged error (#15). It happened when
  tapering the side of a pointed cone, in offsets, shells and thickened faces with
  `join: :intersection`, with fillets and chamfers that are large for the body, and when
  reading a solid with several outer shells. The installer patches OCCT for this, so run
  it again.
- `clean/1` merges cones correctly. When two stacked pieces of a cone became one face, an
  edge of it ended up in the wrong place. The call returned `:invalid_shape`, or a body
  whose later cuts could remove nothing or the wrong part. The same happened to some
  cylinders and cones with opposed axes. Run the installer again for this too.
- Cuts through a merged cone whose seams don't line up no longer come back empty.
- `clean/1` works on more parts that a torus, a sphere or a stretched body crosses. It
  returned `:invalid_shape` for a few percent of them, or a wrong volume without an error.
  In Smith that made a cut or fuse fail although the cut itself was right. This also needs
  the installer again. Without it, `clean/1` now tries again and leaves spline edges apart.
- `clean/1` no longer crashes the VM on sectors of a sphere that share a pole, and no longer
  runs until memory is used up when a face has a ring of loose edges inside. This needs the
  installer too.
- `compound/1`, `cut_many/2` and `fuse_many/2` no longer change an empty shape
  passed to them. The shape's `to_brep/1` output used to differ afterward.
- Offsets and shells of bodies with coinciding edges no longer take cubic time.
- Shutting down the VM during a native call no longer crashes it (OTP 26 and later).
- `area/1` and `face_info/1` are accurate for faces on splines, and `length/1` and
  `edge_info/1` for splines. Areas could be off by up to 5%, most of all after
  `offset/3`, and lengths by 0.4%.
- Measurements include the small gap when an edge stops short of its vertex, so they no
  longer depend on where the gap is.

## 0.5.0

### Studio rendering

- Render colored, indexed triangle meshes with `OCEx.Raytrace.render/3`.
  The orthographic camera produces sRGB pixels with soft shadows, ambient
  occlusion and highlights. Choose `:draft` or `:final` for the sampling quality.
- Measure scene packing, native rendering, transfer size and peak helper
  memory with `OCEx.Raytrace.profile/3`.
- Run up to two renders per VM in supervised processes. Timeouts and caller
  exit stop the helper. Invalid scenes, exhausted capacity and worker failures
  return tagged errors.

### Geometry fixes

- Correct the volume centroid of trimmed solids with cancelling signed
  moments. Face order and scale could previously change the reported center
  even when the volume was correct. Missing surfaces and failed integration
  now return `{:error, :operation_failed}`.

### Deployment

CMake builds the CPU renderer alongside the NIF on Linux and macOS.
Keep `priv/ocex_raytrace` executable in deployments that render images.
The geometry toolkit requirement remains OCCT 7.9.3.

## 0.4.0

- Add XY planar filling with nonzero/even-odd rules, including intersecting
  contours, holes and multiple regions while retaining native curves.
- Add stroke expansion with butt/round/square caps and miter/round/bevel joins,
  bounded curve sampling, XY affine transformations and ordered wire sampling.
- Preserve immutable ownership throughout splitting, meshing and conversion.
- Build exact disks for circular strokes that close the inner hole.
- Use adaptive area and Gauss–Kronrod volume integration for reliable
  measurements of curved profiles and their extrusions.

## 0.3.0

- Shape text from explicit TrueType/OpenType font bytes using FreeType and
  HarfBuzz. Kerning, ligatures, accents, counters and disconnected glyph regions
  become native planar faces with exact line and Bézier boundaries.
- Inspect font metadata, shaped glyph clusters/positions, font metrics and
  measured ink bounds. Missing glyphs and invalid/empty outlines fail explicitly;
  no installed-font fallback changes the design.
- Add native FreeType and HarfBuzz build/runtime prerequisites, a licensed
  Graduate sample font, and font geometry, ownership and archive checks.

## 0.2.0

- Add closest-point distance witnesses and circular edge centers/axes for measured inspection.
- Preserve planar support for filled sections at tightly spaced smooth-loft stations.

- Add polynomial Bézier edges with explicit control points, degrees 1–25, and validated native construction.

- Recreate stale CMake caches when the dependency source or consumer build directory moves.

## 0.1.0

- Add immutable parallel and conical projection of boundary curves onto surfaces.

- Add symmetric/tapered planar-face extrusion and straight extrusion up to an infinite plane.

- Add plane splits, filled sections, and extrusion of disconnected planar faces.
- Add draft, face sewing, signed 3D offsets, and open-surface thickening.
- Accept single-solid Boolean wrappers in draft and shell operations.

- Add ring torus construction and planar reflection for shapes.
- Correct planar-face normal metadata after a reflection.
- Add smooth lofts, open-path sweeps, and shelling with signed thickness.
- Validate shell face ownership, sweep profile placement, and inward-shell containment.

Initial release targeting Open CASCADE Technology 7.9.3.

- Direct C++17 NIF with immutable, garbage-collected shape resources.
- Curated primitives, curves, faces, booleans, transforms, finishing, extrusion, revolve, and ruled loft.
- Topology queries, measurements, analytic geometry metadata, and mesh generation.
- BREP, STEP, and binary STL exchange.
- Serialized dirty-scheduler execution and tagged native failures.
- Checksummed OCCT source installer and actionable build diagnostics.
- Keep OCCT range checks enabled and apply a minimal allocator-alignment correction in the pinned source installer. Verify the installed allocator before reporting success.
- Documented native preconditions, query return maps, selection ownership, and exchange behavior; API examples run as doctests.

- Added exact BREP hidden-line drawings with `drawing/5` and curve discretization with `polylines/3`; native builds now link OCCT TKHLR.
