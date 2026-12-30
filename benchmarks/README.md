# Benchmarks

`operations.exs` times public operations and is the one to run before and after a
change. `modeling.cpp` is an older standalone experiment on booleans.

## Operations

100 fixed cases call public functions on a box, a drilled plate, an enclosure and a
line of text. Every result is recorded with its volume, area, length, bounds and
topology counts, and the comparison marks a case whose result changed.

```sh
mix run benchmarks/operations.exs --output=/tmp/before
mix run benchmarks/operations.exs --output=/tmp/after      # on the other checkout
mix run benchmarks/operations.exs --compare=/tmp/before,/tmp/after
```

`--only=cut` runs the cases whose name contains `cut`, and `--budget=100` spends
100 ms on each. Run it without competing work, and alternate both versions.

### Results, 2026-12-30

Before is 0.5.0 plus the unreleased fixes, on a toolkit from its installer. After
adds the direct integration, fewer and threaded checks, threaded booleans, and the
toolkit built by the current installer. Both use OCCT 7.9.3. The machine is an 18-core Apple silicon Mac, with
Linux in a container on it (Debian 13, arm64). `results/operations.csv` has the medians
of two alternating runs. The table gives the geometric mean of the time saved for the
main groups, and for all cases including those outside a group.

| Group | Cases | macOS | Linux |
| --- | ---: | ---: | ---: |
| Volume, area, center of mass | 12 | 97% | 95% |
| List faces or edges | 8 | 98% | 98% |
| Clean | 4 | 62% | 61% |
| Import BREP or STEP | 5 | 57% | 61% |
| Fillet, chamfer | 3 | 50% | 53% |
| Translate, rotate, mirror, scale | 10 | 41% | 46% |
| Cut, fuse, common | 9 | 31% | 25% |
| Section | 4 | 24% | 15% |
| Check validity | 4 | 28% | 36% |
| Mesh, STL | 6 | 3% | 1% |
| Write BREP or STEP | 5 | 0% | 2% |
| **All cases** | **100** | **64%** | **61%** |

The mean gives every case the same weight, and measurements improved far more than
modeling did. The median case saves 35% on macOS and 31% on Linux. One case is
extreme: the center of mass of the drilled plate went from 5.5 s to 0.1 ms. Without it
the means are 61% and 57%.

One result is marked as different, on macOS: the enclosure's mesh splits some flat
quadrilaterals along the other diagonal. Its volume, area and topology agree.
`bounds` of the line of text is 8% slower on macOS (66 to 72 us). No other case is more
than 2% slower in both runs.

Whole models are the better guide to what a user sees. These are median times to
evaluate three [Smith](https://github.com/ntodd/smith) models with its incremental cache off, in
milliseconds:

| Model | macOS before | after | saved | Linux before | after | saved |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `models/plant_stand.exs` | 2533 | 1215 | 52% | 2959 | 1467 | 50% |
| `models/deck_clip.exs` | 214 | 118 | 45% | 210 | 133 | 37% |
| Plate, 40 holes, raised text | 131 | 70 | 47% | 139 | 79 | 43% |

On a toolkit from an earlier installer the same models save 10%, 6% and 12% on macOS.
The rest needs `scripts/install-occt.sh` to run again.

## Boolean experiments

The standalone harness compares copying vs OCCT non-destructive input sharing,
sequential vs batched booleans, and serial vs parallel execution on 1, 8, and 32
tools. It also breaks down a box fillet. Every measured result is validated;
boolean cases check analytical volume and byte-identical source BREP after each
sample. Copying, kernel execution, result validation, same-domain cleanup, and
serialization are timed separately. End-to-end timing includes operation setup
and destruction. Correctness checks outside those stages are not timed.

```sh
cmake -S benchmarks -B /tmp/ocex-modeling-bench -DCMAKE_BUILD_TYPE=Release -DOpenCASCADE_DIR="$HOME/.local/occt-7.9.3/lib/cmake/opencascade"
cmake --build /tmp/ocex-modeling-bench --parallel 4
/tmp/ocex-modeling-bench/modeling 9 > benchmarks/results/modeling-1.csv
```

Run without competing builds or benchmarks. There are two warmups per case and
nine measured samples by default. CSVs retain every sample. The standalone
experiment does not establish the concurrency safety of shared input geometry;
production operations retain input copies, non-destructive mode and shape validation.
A parallel flag is not a guarantee of a speedup.

The production additions `OCEx.cut_many/2` and `OCEx.fuse_many/2` submit separate
tools in one Boolean operation. They do not construct an overlapping compound
as a shortcut, nor remove intermediate checks from existing pairwise operations.
Existing two-shape operations retain their behavior.

### Findings, 2026-09-19

OCCT 7.9.3, macOS arm64, two runs of nine measured samples per case after two
warmups. The standalone harness uses CMake Release; the application measurements
in Smith use its normal RelWithDebInfo native build. Use the application results
for end-to-end claims. The following are run-2 stage medians in milliseconds:

| Case | Copy | Kernel | Validate | Cleanup | Serialize | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| cut/32/chain/copy/serial | 3.84 | 62.54 | 38.69 | 49.45 | 0.48 | 156.12 |
| cut/32/batch/copy/serial | 0.26 | 25.16 | 2.39 | 3.02 | 0.48 | 31.47 |
| fuse/32/chain/copy/serial | 12.49 | 130.18 | 97.39 | 150.35 | 1.63 | 395.86 |
| fuse/32/batch/copy/serial | 0.69 | 33.03 | 11.14 | 10.86 | 1.70 | 58.34 |
| fillet/box/all_edges | 0.02 | 1.93 | 0.74 | 1.16 | 0.30 | 4.15 |

Stage medians need not sum exactly to the total median. The total also includes
setup and destruction. Batching reduces kernel work and avoids constructing,
validating, and cleaning pairwise intermediate results. Final validation remains.

Removing copies reduced the 32-cut chain from 156 to 151 ms, but increased the
32-fusion chain from 396 to 455 ms. Parallel batches took 33.2 vs 31.5 ms for cuts
and 56.9 vs 58.3 ms for fusions. Input sharing was not adopted. Production booleans
run in parallel when their inputs have 60 or more faces in total, a threshold chosen
later with `operations.exs` and whole models.
Both raw result files include smaller workloads and every sample.

Actual model profiling in Smith found another bottleneck: repeated precise
volume queries during hole validation. Production Shape resources now memoize
their first successful volume result under the existing State mutex. Integration
precision is unchanged, transformed/new resources start cold, and resource death
discards the cache. No new global cache or retained geometry is introduced.
Smith's modeling report contains cold/warm measurements and full-model rebuilds.

The existing global NIF mutex still serializes calls. Removing it or sharing
native inputs requires a separate native concurrency audit; these changes do
neither. Geometry checks are preserved, and existing pairwise APIs are unchanged.
