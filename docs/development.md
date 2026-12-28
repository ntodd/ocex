# Developing OCEx

OCEx is an independent repository at [ntodd/ocex](https://github.com/ntodd/ocex).
It has no dependency on Smith or a sibling checkout.

Install the [native toolkit](../guides/installation.md), then run from this repository:

```sh
mix deps.get
make check docs
make package package-smoke
```

`make check` runs formatting, warnings-as-errors compilation, behavioral tests,
and doctests. The API and guide checks run real geometry and file exchange.
The archive check installs OCEx through an isolated signed local Hex registry,
with no Smith dependency or checkout access.

Native ownership or execution changes also require `make sanitize stress`.
The sanitizer instruments the wrapper; the separately built OCCT is uninstrumented.
Tests cover analytic dimensions, topology, stale selections, malformed arguments,
BREP/STEP/STL exchange, native lifetimes, and scheduler behavior.

For a Linux build environment, run `docker build -f scripts/release.Dockerfile -t ocex-build .`.
The CI matrix targets macOS/Linux with Elixir 1.18/OTP 27 and Elixir 1.20/OTP 29.
Hosted CI must pass before release; local checks do not substitute for that matrix.

## Reproducing generated geometry tests

`mix test` includes three StreamData properties with 40 cases each. They
compare translated boxes with analytic intersection volumes, split boxes
through the center and reassemble them, and check a hollow extrusion before
and after a BREP round trip. The generators include touching faces, thin
rings and both extrusion directions. StreamData is a test-only dependency.

Run a larger sample locally with a positive case count per property.

```sh
OCEX_PROPERTY_RUNS=400 mix test test/geometry_property_test.exs --seed 1408 --timeout 180000
```

For a failure, keep the printed ExUnit seed, case count and dependency lock.
Rerun with the same inputs. StreamData shrinks the failing example. Keep
that small example as a regression test alongside the property when fixing
a defect. A process crash can stop shrinking, so record the seed up front
for long runs.

## Binding test references

The original coverage review used [OCP's binding tests](https://github.com/CadQuery/OCP/blob/b0495a71d10168b96cef8043ac39020a3fa45372/tests/test_ocp.py).
OCEx tests use independent analytic measurements and invalid-input checks rather
than copying Python test implementation or depending on a Python runtime.

## Volume centroid properties

`test/centroid_property_test.exs` runs 40 cases per property under
`mix test`. It calculates expected centers from signed box volumes,
rectangular strips and integrals of a cubic profile. A correct volume
alone can hide a lost first moment. The tests vary the dimensions and
placement and include cases where signed contributions cancel.

The **Extended geometry properties** workflow runs nightly on Linux, on
manual dispatch and when a PR changes the workflow itself. Each run uses
three new seeds and 400 cases per property across `test/*_property_test.exs`.
The log prints each command before starting the tests. Replay a failure on
the same commit and runtime with the reported seed, for example

```sh
OCEX_PROPERTY_RUNS=400 mix test test/*_property_test.exs --seed 1408 --timeout 300000
```

Keep the smallest failing example as a regression when fixing a defect.
