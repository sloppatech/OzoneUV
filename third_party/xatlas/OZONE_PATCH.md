# ozone's changes to xatlas

This copy of xatlas (commit f700c77, MIT) has one opt-in change. Every edit
is marked `ozone patch` in the source.

## `ChartOptions::incrementalGrowing` (default off)

When on, chart growing (`segment::ClusteredCharts::addFaceToChart`) keeps
per-chart state instead of redoing the whole chart each time a face joins.
- **Best-fit plane:** computed from running sums of corner positions and their
  outer products, in double precision.
- **Flip test:** uses face normals against `tangent × bitangent`, which is
  equivalent to the sign of each face's projected area.
- **Projection:** only boundary corners are projected. The self-intersection
  test uses a sort-and-sweep over x-extents with the same pair test as
  `UniformGrid2::intersect`. The grid it replaces is cleared at up to
  512×512 cells per call.
- **Candidates:** come from a kept frontier, sorted with `std::stable_sort`
  (`CostQueue::assign`).

Measured, with flattening and packing included:

| Mesh | Before | After |
|---|---|---|
| 30k-triangle sphere | 5.5 s | 1.2 s |
| 120k-triangle sphere | 47 s | 10.5 s |
| Gazebo | unchanged | unchanged |

The charts are not always identical. Exact cost ties are broken in a
different order, and the plane sums are in double precision. The 30k sphere
gave 8 charts instead of 6, with similar stretch. The original code path is
untouched and is used when the option is off.

Header changes: `xatlas.h` (`ChartOptions`) and `xatlas_c.h`
(`xatlasChartOptions`) both gained `incrementalGrowing` at the end.
