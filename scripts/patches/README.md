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

ThreadSanitizer reported these on an instrumented OCCT build, and reports none after
the patch for the same booleans and checks.

## Performance

`occt-7.9.3-performance.patch` skips work whose result isn't used. OCEx also builds
against a toolkit without it, but runs slower. Each change stands alone:

- `occt_defs_flags.cmake`: don't define `OCC_CONVERT_SIGNALS`. It makes every
  `OCC_CATCH_SIGNALS` call `setjmp`, which saves the signal mask with system calls on
  macOS. It only matters to a program that installs OCCT's signal handlers with
  `OSD::SetSignal`. OCEx doesn't, because signals belong to the Erlang VM.
- `ChFi3d.cxx`: `IsTangentFaces` counted samples on both faces before it looked at the
  first one. The first sample is always the start of the edge, and it already rejects
  a sharp edge, so count only when a second sample is needed.
- `IntCurvesFace_Intersector`, `BRepClass3d_SClassifier.cxx`: build the polyhedron of
  a surface when a line is first intersected with it. Point classification passes over
  a spline face if the line misses the box around its control points, with a margin
  above both tolerances.
- `BRep_Tool.cxx`: `CurveOnPlane` projects lines and circles that lie in the plane
  directly. It repeats the arithmetic of `GeomProjLib::ProjectOnPlane` and
  `ProjLib_ProjectedCurve`, so the curve is the same to the last bit. Every other curve
  still takes the general path.
- `BRepTopAdaptor_TopolTool.cxx`, `BRepClass3d_SolidExplorer`: build the boundary
  curves of a face and the box of a solid on first use.

When upgrading OCCT, drop any part that no longer applies or no longer helps, and
compare `benchmarks/operations.exs` before and after.

## License

The modified OCCT dependency retains its LGPL 2.1 license with the OCCT exception;
it is not relicensed as OCEx's MIT code. The Hex archive includes these small patches,
not OCCT sources or binaries.
