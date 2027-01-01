# Patches for OCCT 7.9.3

The source installer applies these patches after verifying the upstream tarball.
They are local corrections, not upstream releases.

## Allocator alignment

`occt-7.9.3-alignment.patch` is required. The original incremental allocator advances its cursor by
the requested byte count, so a small allocation can leave the next pointer
misaligned for a pointer-bearing C++ object. GCC's undefined-behavior sanitizer
reports this during meshing (`NCollection_TListNode<int>::delNode`).

The patch rounds allocations up to `alignof(std::max_align_t)` and checks for size
overflow. It changes neither the public API nor geometry algorithms. The installer
runs `check-allocator.cpp` against the installed library. Native sanitizer, model, and
file-export tests provide additional verification.

Original source and license:
https://github.com/Open-Cascade-SAS/OCCT/blob/V7_9_3/src/NCollection/NCollection_IncAllocator.cxx

When upgrading OCCT, remove this patch only after the allocator regression check
and native tests pass against the new version.

## Threads

`occt-7.9.3-threads.patch` corrects data races in OCCT's parallel booleans and shape
checks. It defines `OCEX_OCCT_PARALLEL` in `TopoDS_TShape.hxx`, and OCEx uses threads
only when it finds that definition.

- `BRepCheck_Edge`, `BRepCheck_Wire` and `BRepCheck_Shell`: hold the lock of a result
  for the whole check. Faces that share a wire read the result of `Closed()` while
  another thread was still computing it, so a valid shape could fail at random. Faces
  that share a spline edge evaluated it through one adaptor, which caches a span.
- `TopoDS_TShape.hxx`: change flags atomically, and only when they differ. Reading the
  range of an edge sets its modified flag, so two threads could lose each other's change.
- `Resolution` of the B-spline and Bezier classes: fill the cache under a lock and
  publish it with an atomic flag. Another thread could see the flag before the value.

ThreadSanitizer reported these on an instrumented OCCT build. It reports none for the
same booleans and checks with this patch and the performance patch.

## Performance

`occt-7.9.3-performance.patch` skips work whose result isn't used, and shares more of
the rest between threads. It applies after the threads patch and builds on it. OCEx also
builds against a toolkit without it, but runs slower.

Everywhere:

- `occt_defs_flags.cmake`: don't define `OCC_CONVERT_SIGNALS`. It makes every
  `OCC_CATCH_SIGNALS` call `setjmp`, which saves the signal mask with system calls on
  macOS. It only matters to a program that installs OCCT's signal handlers with
  `OSD::SetSignal`. OCEx doesn't, because signals belong to the Erlang VM.
- `Standard_Transient.hxx`, `NCollection_BaseAllocator.cxx`: stop counting references to
  the common allocator, which is never freed. Every collection holds a handle of it, so
  threads kept waiting for each other to update one counter. Other counters use the
  weaker memory order that `std::shared_ptr` uses.
- `TopExp_Explorer`: keep the first six levels inside the object instead of allocating
  a stack of 20 for every exploration.
- `TopLoc_Location`, `TopLoc_SListOfItemLocation`: create and assign an identity
  location inline.
- `TopTools_ShapeSet.cxx`: write numbers in BREP text with `std::to_chars`, which gives
  the same characters as `printf` in the C locale. Only for 15 to 17 digits, the range
  that was compared. macOS has it from version 13.3. Older targets keep the stream.

Shape checks:

- `BRepCheck_Analyzer`: with threads, also create, evaluate and free the results in
  parallel, and start with the longest checks. Without threads the order is unchanged.
- `BRepCheck_Edge`, `BRepCheck_Vertex`: the analyzer finds edges and vertices by
  exploring a face, so they no longer explore the same face again to confirm that they
  belong to it. Shapes without errors share one status list. An exception in a check
  still leaves the statuses found before it, and is reported by the same type.

Booleans:

- `BOPDS_DS`, `BOPAlgo_Builder_3.cxx`: compute the boxes of edges, faces and solids in
  parallel when the boolean uses threads.
- `IntTools_FClass2d`, `BRepClass_FaceExplorer`: keep the surface adaptor, and the edges
  at each vertex, from one classified point to the next.
- `BRep_Tool.cxx`: `CurveOnPlane` projects lines and circles that lie in the plane
  directly. It repeats the arithmetic of `GeomProjLib::ProjectOnPlane` and
  `ProjLib_ProjectedCurve`, so the curve is the same to the last bit. GCC on arm64 is the
  exception: it fuses multiply-adds, and one circle in 20 differs by 2e-16. Every other
  curve still takes the general path. `IsPlane` compares the common surface types before
  it tries casts.

Point classification:

- `BRepClass3d_SolidExplorer`: create the intersection tool of a face when it is first
  needed, from the face as the solid holds it. Callers ask for it with either
  orientation, and the orientation decides which side is inside. The box of the solid is
  also computed on first use.
- `IntCurvesFace_Intersector`, `BRepClass3d_SClassifier.cxx`: choose the samples and
  build the polyhedron of a surface when a line is first intersected with it. Point
  classification passes over a spline face if the line misses the box around its control
  points, with a margin above both tolerances. It doesn't if the face runs past the
  knots of its spline, because the control points don't enclose that part.
- `BRepTopAdaptor_TopolTool.cxx`: build the boundary curves of a face on first use.

Because these are built later, a face with an unusable boundary raises when a point is
classified, not when the solid is loaded into the classifier. Only invalid shapes have one.

Fillets and approximation:

- `ChFi3d.cxx`: `IsTangentFaces` counted samples on both faces before it looked at the
  first one. The first sample is always the start of the edge, and it already rejects
  a sharp edge, so count only when a second sample is needed.
- `AdvApprox_ApproxAFunction.cxx`: clear the coefficients of the segments in use, not of
  all the segments that could be used.

Offsets:

- `BRepOffset_Inter2d.cxx`, `BRepAlgo_Loop.cxx`: when two edges coincide, OCCT finds
  thousands of intersection points between them. Removing the duplicates started over
  after each one, and a bubble sort put the rest in order. Now the search goes on from
  where it was, and a stable sort gives the same order.

When upgrading OCCT, drop any part that no longer applies or no longer helps. Compare
`benchmarks/operations.exs` before and after, and the results of both toolkits on random
models. Timing whole models doesn't show a wrong result.

## Crashes

`occt-7.9.3-crashes.patch` corrects places where OCCT reads a null pointer or runs past
the end of an array, which ends the VM. Random operations on random models found them.
With the patch the call returns a tagged error, or a shape if OCCT can still build one.

- `BRepCheck_Solid.cxx`: a solid with several outer shells stopped the setup of the shell
  classifiers, and the next step used all of them. Reading such a solid from BREP or STEP
  was enough. OCCT's master branch has the same correction. Also skip an edge without a
  3D curve, which the check of the edge reports.
- `BRepOffset_Inter2d.cxx`: offsets with `join: :intersection` look for the edges where
  two offset faces meet. If none of them lies on the face, report that the edges can't be
  extended.
- `BRepOffset_MakeOffset.cxx`: fail when a side wall can't be built.
- `BRepOffset_Tool.cxx`: skip an intersection of two offset faces that has no edge yet,
  because the intersection stopped early.
- `ChFi3d_Builder_2.cxx`: raise when a fillet surface has no face to continue on, or its
  neighbor has no trace to continue from.
- `ChFi3d_Builder_C1.cxx`: raise when a fillet ends at a corner without an edge, or at an
  edge without a curve on the face next to it.
- `ChFi3d_FilBuilder_C2.cxx`: two fillets can meet at a corner without ending on the same
  edge. Fill that corner with a plate, as OCCT does in similar cases. Also move a check for
  a missing edge out of the loop that looks for it, where it couldn't fail. OCCT's master
  branch has moved the check too.
- `Draft_Modification_1.cxx`: reject a degenerated edge, like the tip of a cone. It has no
  3D curve. Also reject a free straight edge on a surface without an axis.
- `Draft_Modification.cxx`, `Draft_Modification_1.cxx`: raise when an edge has no
  projection on the tapered face or can't be approximated.
- `Extrema_GExtPC.gxx`: when a point is projected on a spline between infinite bounds, use
  the ends of the spline.
- `GeomLib.cxx`: trim an unbounded curve on a surface before evaluating it.
- `GeomPlate_BuildPlateSurface.cxx`: if a curve can't be projected on the initial plane, no
  plate has been built yet, so don't approximate one. `IsDone` is false without a surface.
- `TopOpeBRepBuild_Merge.cxx`: move on to the next edge of a wire before removing the
  current one. OCCT's master branch has the same correction. Also raise when a new edge
  has a vertex that was never made.

`test/crash_test.exs` has a call for each of them.

When upgrading OCCT, drop this patch and run that test. It runs every call in its own VM, so
it shows which corrections are still needed.

## Merged faces

`occt-7.9.3-merging.patch` corrects places that gave wrong or invalid bodies after
`OCEx.clean/1`.

- `ShapeUpgrade_UnifySameDomain.cxx`: to merge two faces on one cone, OCCT shifts the
  curves of one to the parameters of the other. It shifted them by the distance along the
  axis, but the V parameter of a cone runs along its side. The edge was off by the
  difference, and OCCT raised its tolerance to cover that. The shift is now divided by the
  cosine of the cone's half angle. If the axes of the two faces were opposed, the rotation
  between them also lost its sign. OCCT's master branch has corrected the sign only.
- `IntTools_FClass2d.cxx`: a merged face can cover more than one turn, if the seams of its
  pieces don't line up. The classifier that booleans use then missed the part of the face
  below a point's own angle, dropped the intersection there, and returned an empty result.
  Start from the lowest turn, as `BRepTopAdaptor_FClass2d` does.
- `ShapeUpgrade_UnifySameDomain.cxx` also joins edges, and the joined edge needs a curve in
  the parameters of each face. On a closed surface, such as a torus or a stretched sphere,
  that curve can be a whole turn away from the edges it replaces, and the face then covers
  the wrong side. These led to that.
  - Joined splines lost their curves, because the loop over them started at index 0 and
    ended there. Other edges were projected again. Neither knew the side. The projected
    curve is now moved to where the old edges are and compared with the edge along its
    whole length. The edges stay apart if it doesn't fit.
  - An edge on the seam has a curve on both sides. The second one was dropped if another
    face used the edge too.
  - The curves of a closed chain could be joined in the wrong order. They are now compared
    with the edge.
  - Two joined pole edges got their direction from the face and not from the edges they
    replace. The repair that runs afterwards usually hid it. That repair also broke good
    faces, mostly tori, by moving curves by a turn, so it no longer moves curves or makes
    new pole edges.
  - If two faces turn out not to merge after all, OCCT left the two curves of a seam edge
    swapped. The same repair hid that too. They are now put back.
  - Two pieces of a cone on opposite sides of its tip are half a turn apart. The merge
    now adds that.
- `ShapeUpgrade_UnifySameDomain.cxx` crashed or never returned on some faces.
  - It read the curve of a pole edge on a face that has none, which ended the VM. Sectors
    of a sphere that share a pole were enough.
  - If edges inside of a face form a ring, it added the same edges to a wire until memory
    ran out. Each edge is now used once.

When upgrading OCCT, drop this patch and run `test/clean_property_test.exs` with
`OCEX_PROPERTY_RUNS=1500`.

## License

The modified OCCT dependency retains its LGPL 2.1 license with the OCCT exception;
it is not relicensed as OCEx's MIT code. The Hex archive includes these small patches,
not OCCT sources or binaries.
