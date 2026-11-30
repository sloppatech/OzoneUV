# Making the unwrap faster at the same quality

Research notes, 2026-11-28. The question: dense organic meshes (a lion fighting
a serpent) take minutes to unwrap. How can this be sped up **without** losing
quality?

## 1. Where the time goes (measured)

xatlas built with its own profiler (`XA_PROFILE=1`) plus extra timers inside
chart growing. Test mesh: a 30k-triangle sphere at default settings.

| Stage | Time | Share |
|---|---|---|
| **Chart growing (deciding where the seams go)** | **5.89 s** | **94%** |
|   first pass, "place seeds" | 3.21 s | |
|   second pass, "grow" from the moved seeds | 2.67 s | |
| Flattening (LSCM, all charts) | 0.39 s | 6% |
| Packing | 0.28 s | 4% |

Inside chart growing, per triangle added (30,008 additions):

| Work done for each added triangle | Time | Share |
|---|---|---|
| Overlap and flip check of the whole projected chart | 2.47 s | 39% |
| Refit the chart's best plane over all its points | 1.55 s | 25% |
| Recompute every candidate's cost; insertion-sorted list | 1.27 s | 20% |
| Re-project every triangle of the chart | 0.97 s | 15% |

**The root cause:** each time one triangle joins a chart, xatlas redoes work
over the *whole* chart. Growing a chart of n triangles therefore costs about
n² operations. That matches the scaling we saw:

| Triangles | Time (default quality) |
|---|---|
| 7.5k | 0.5 s |
| 30k | 5.4 s |
| 120k | 47 s |

It also runs on a single core: xatlas only parallelises across "chart
groups", and one connected mesh is one group.

The flattening and packing are *not* the problem. That changes the order in
which our own pipeline should be built (section 4).

## 2. Ranked options

### A. Make xatlas's chart growing incremental. Same result, estimated 10–50× faster on organic meshes

Four local changes in `segment::ClusteredCharts` (in our vendored copy,
`third_party/xatlas`, MIT). Each one computes exactly what xatlas computes
today, just without redoing the whole chart:

1. **Plane fit from running sums.** The best-fit plane comes from the covariance
   of the chart's points. Keep Σp and Σppᵀ in double precision and update them
   when a triangle joins, instead of looping over all points. The cost drops
   from O(n) to O(1) plus one 3×3 solve.
2. **Project and check only the boundary.** The overlap test only looks at the
   chart's boundary edges, so only boundary vertices need projecting:
   O(√n) instead of O(n). The flip test is equivalent to "the face normal points
   away from the plane normal". It can be skipped whenever a cone around the
   chart's normals stays inside 90°, with a full check as the fallback, so it
   stays exact.
3. **Keep the frontier as a set.** Today the code walks all faces to find
   unclaimed neighbours. Instead, keep the frontier and update it as faces
   join; only frontier costs are recomputed.
4. **A binary heap instead of the insertion-sorted list.** The order is the
   same, apart from exact ties.

The expected per-addition cost falls from O(n) to roughly O(√n). Estimate:
47 s → about 1–4 s for the 120k sphere. This is to be confirmed by a
prototype.

**Check:** run the old and new versions on test meshes (sphere, cube, gazebo,
the lion) and compare per-face chart assignments, seam length and stretch.
They should match except for floating-point ties. This becomes part of
`--selftest`.

**Effort:** about 1–2 days, plus a small, documented patch on xatlas.
**Risk:** low. The algorithm is unchanged, and the old code path stays for
comparison.

### B. Don't recompute what a setting didn't change. Same result, instant for most sliders

Today every slider change re-runs the whole unwrap. But **Size**, **Padding**
and **Rotate charts** only affect packing (0.3 s). xatlas can re-pack an atlas
it has already charted.
- Keep the xatlas atlas object alive between runs.
- Only **Quality** (and a new mesh) re-runs chart growing.

**Effort:** a few hours. **Risk:** none.

### C. Use all CPU cores for chart growing. Near-equal result

xatlas grows one group per thread, but a lion is one group. One option is to
split the mesh into groups along edges where xatlas would cut anyway: very
sharp creases, the mesh's own disconnected parts, and material boundaries.
Each group then runs on its own core. Seams could in rare cases differ near
the split lines, so this is "near-equal", not "same".

**Effort:** about 1 day. Mainly useful after A, if big meshes are still slow.

### D. Rejected: faster, but lower quality

| Idea | Measured / expected effect | Why not |
|---|---|---|
| Skip the second growing pass (`maxIterations = 0`) | 40% faster (6.3 s → 3.8 s) | The share of the surface more than 10% distorted doubled (13% → 27%) on the sphere; no change on the hard-surface gazebo |
| Grow charts on a decimated copy, then transfer | Large speed-up | Seams snap to the coarse mesh, so boundaries get jagged and are placed less well |
| Limit chart size (`maxChartArea`) | Fast | More, smaller charts: more seams, which is a different trade-off |
| A neural part segmentation (PartUV etc.) | Fast on a GPU | Breaks the single exe (see design doc) |

## 3. What the literature offers for our own pipeline (steps 2–5)

The profile shows chart **segmentation** is the bottleneck, not the solve. So
methods that segment in O(F log F) matter most:

- **Variational / Lloyd clustering** (Cohen-Steiner, Alliez, Desbrun, "Variational
  Shape Approximation", 2004) and its developability-aware version **D-Charts**
  (Julius, Kraevoy, Sheffer, EG 2005).
  - Each iteration is one priority-queue flood fill over all faces, O(F log F),
    and about 10 iterations suffice. That should take well under a second at
    120k faces.
  - D-Charts bounds distortion while segmenting, and reports more isometric
    atlases than greedy growing for the same chart count.
  - This replaces xatlas's growing in build step 4 and fits the planned
    AO/sharpness seam cost directly.
- **Flattening** is already cheap (LSCM took 0.39 s for 30k triangles in xatlas,
  using an iterative solver). With our planned sparse Cholesky + AMD, the
  symbolic factorization is done once per chart and reused.
  - **SLIM** (Rabinovich et al. 2017) re-solves the same sparsity pattern every
    iteration, so it benefits fully from that reuse.
  - **Progressive Parameterizations** (Liu, Ye, Ni, Fu, SIGGRAPH 2018) reports
    much better efficiency than SLIM, AKVF and CM for foldover-free,
    low-distortion maps. These are the authors' own benchmarks, so it's worth
    testing against SLIM before committing.
  - **Hierarchical LSCM** (Ray & Lévy 2003): a cascadic multigrid LSCM for very
    large charts (over 100k faces), where plain solvers converge slowly.
  - **BFF** (Sawhney & Crane 2017) factorizes once and reuses it for every
    boundary change, which keeps the Straighten tool interactive.
- **Per-chart parallelism.** Once charts exist, each one is an independent
  solve, so `parallel_for` across charts (as in tileit) uses every core and
  stays deterministic.
- **Packing** is fine for now (0.3 s). TABI / FastAtlas remain the route if 4K
  packing gets slow.

## 4. Recommendation

1. **Now: B, then A.** Together they should take the lion from minutes to
   seconds, with the same seams and stretch numbers, verified by comparison.
   A is a patch to the vendored xatlas, so the license stays MIT.
2. **Then continue the plan, re-ordered by this profile:** sparse Cholesky
   (step 2) → LSCM/SLIM (step 3) → **our own Lloyd/D-Charts segmentation
   early** (step 4). With A in place, xatlas stays as the reference and the
   fallback.
3. Only if needed after A: C (multi-core growing).

## 5. Our own cutter on big meshes (2026-12-01)

waifu026 (647k triangles, one closed shell) took 132 s on 12 threads, about
120 s of it in cutting and flattening. Profile (OZONE_TRACE plus timers):

- The first split of the whole mesh ran alone for 20 s; 14.7 s of it was the
  sparse factorisation for the Fiedler vector (324k unknowns, 24.5M entries
  in L, scalar up-looking LDLᵀ), 3.8 s the scoring of the level sets.
- The next big splits (460k, 337k, 300k, 291k, 250k, 199k faces) each
  waited for the one before: about 60 s of splits in a row.
- Flattening summed to about 150 s of CPU; SLIM spent most of it in the
  factorisation, every iteration.

What changed, and what it does to the result:

| Change | Result |
|---|---|
| Supernodal multifrontal LDLᵀ (`supernodal.odin`) for systems of 4000 unknowns or more: postordered elimination tree, fundamental supernodes merged while they add few explicit zeros, dense fronts eliminated in panels of 64 pivots, four columns per pass, AVX where the processor has it (no FMA) | Same factorisation in different rounding. Smaller systems keep the up-looking code, bit for bit |
| Threads in the factor and the solve: independent subtrees side by side, columns of big fronts shared out; the cutter's busy workers are counted, so the solver only takes idle cores | Every entry is computed by the same operations in the same order for any thread count: same bits with 1 or 12 threads (selftest) |
| Split scoring: each field swept once with running sums of the seam and the area; thresholds that could be the best (within a bound on the rounding) are scored again exactly, in the old order. Fields scored on threads | Same split as before (checked against the old loop on Lion, Kompass, teapot, dog, ju52: no difference) |
| Fiedler vector on its own thread while the extremity fields are found | Same |
| Nested dissection: its two biggest levels on threads (shared per-vertex arrays, own queue and scratch, atomic region stamps) | Same ordering |
| Min-cut: adjacency in flat arrays, arcs in the same order | Same |
| Merging small pieces: a group refused in one round is not tried again in the next (same pieces, same answer) | Same |
| Box Cutter: four candidate packs at once instead of two, judged in the same order | Same |

`--bench-solver`, one thread, mesh Laplacian (this machine, other jobs
running):

| Vertices | Factor before | Factor after | 12 threads | Solve before | Solve after |
|---|---|---|---|---|---|
| 38.4k | 171 ms | 59 ms | 30 ms | 7.1 ms | 3.7 ms |
| 101k | 724 ms | 227 ms | 82 ms | 21 ms | 13 ms |
| 240k | 3.1 s | 0.77 s | 0.22 s | 53 ms | 35 ms (16 ms on 12) |

The up-looking code reaches about 1 Gflop/s; the dense fronts 4–5 Gflop/s
on one core.

Whole unwraps, default settings, 12 threads, same machine and load, before
→ after:

| Model | Total | Cutting and flattening | Box Cutter | Quality (charts, seams, stretch, over 10%, worst, packed) |
|---|---|---|---|---|
| waifu026 | 130.6 s → 44.1 s | 116.5 s → 29.9 s | 5.2 s → 4.9 s | 76, 24.7, 1.011, 31%, worst 7.61 → 7.57, 70% |
| Lion | 19.4 s → 9.6 s | 15.8 s → 6.2 s | 1.9 s → 1.8 s | 49, 451, 1.014, 36%, worst 6.25 → 6.27, 73% |
| dog | 64.6 s → 15.0 s (loaded runs) | 55.5 s → 9.8 s | 4.5 s → 2.5 s | 276, 46.9, 1.010, 24%, worst 5.13 → 5.12, 76% |
| Kompass, teapot, ju52 | same | same | same | identical output files (no system reaches 4000 unknowns) |

Only "worst" (the single most stretched triangle) moves, by rounding, in
either direction. Outputs are identical across runs and thread counts
(waifu026 with 12 cutter threads vs 4 cutter threads and 1 solver thread:
same file).

Where waifu026's 30 s of cutting now go: the first split about 4 s; the chain
of big splits until about 19 s; then a piece of about 21k faces that loses a
few hundred faces per split, one flattening (about 1 s) after another, until
about 30 s; the merges about 3 s. The Box Cutter on Lion costs 1.8 s
(14 candidate packs); the +26 s noted earlier no longer shows with the shape
cache.

Not done:
- the chain of small shavings off one 21k piece (an effect of the split
  choice, not of speed);
- a better fill-reducing ordering (fewer flops for every factor);
- the cross field's conjugate gradients (2.8 s on waifu026, one thread);
- incremental Box Cutter estimates.

## Sources

- xatlas source: `third_party/xatlas/source/xatlas/xatlas.cpp`, `segment::ClusteredCharts` (lines ≈5330–5900); measurements above were taken with a scratch build of it
- [xatlas on GitHub](https://github.com/jpcy/xatlas)
- [TABI GPU packing paper, noting offline packers like xatlas are orders of magnitude slower than interactive (arXiv 2602.07782)](https://arxiv.org/html/2602.07782v1)
- [Progressive Parameterizations, project page](https://ustc-gcl-f.github.io/projects/ProgressivePara/index.html) and [SIGGRAPH archive entry](https://history.siggraph.org/?p=100700)
- [D-Charts: Quasi-Developable Mesh Segmentation](https://www.cs.ubc.ca/labs/imager/tr/2005/Vlad_DCharts/)
- [Hierarchical Least Squares Conformal Map (Ray & Lévy 2003)](https://hal-univ-tlse3.archives-ouvertes.fr/INRIA/inria-00099626)
- Cohen-Steiner, Alliez, Desbrun, "Variational Shape Approximation", SIGGRAPH 2004 (from memory, not re-checked here)
