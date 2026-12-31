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

When upgrading OCCT, drop any part that no longer applies or no longer helps. Compare
`benchmarks/operations.exs` before and after, and the results of both toolkits on random
models. Timing whole models doesn't show a wrong result.

## License

The modified OCCT dependency retains its LGPL 2.1 license with the OCCT exception;
it is not relicensed as OCEx's MIT code. The Hex archive includes these small patches,
not OCCT sources or binaries.
