# OzoneUV's sparse solver: research, licences, status

2026-11-28. Goal: our own sparse solver in Odin, as the base for our own
flattening (LSCM → SLIM → BFF) and our own cutting (OptCuts-style), so xatlas
can eventually go.

## 1. What current research offers

| Work | Idea | Usable for us? |
|---|---|---|
| Nested dissection (George 1973; George & Liu 1981) | Split the graph by small separators and order the separators last. Fill is about n log n on mesh graphs | **Yes**, implemented (`ordering.odin`) |
| Elimination trees (Liu, SIMAX 1990); up-looking LDLᵀ (Davis, *Direct Methods for Sparse Linear Systems*, SIAM 2006) | Symbolic analysis in about nnz(L) time; numeric work proportional to the flops | **Yes**, implemented from the descriptions (`cholesky.odin`) |
| Parth: Zarebavani, Kaufman, Levin, Mehri Dehnavi, "Adaptive Algebraic Reuse of Reordering in Cholesky Factorizations with Dynamic Sparsity Patterns", TOG 2025 ([arXiv 2501.04011](https://arxiv.org/html/2501.04011v2)) | Keep the dissection tree. When the pattern changes locally, only re-order the subtrees that changed. Up to 14× faster re-ordering, up to 2× faster solves | **Idea only**: [code](https://github.com/BehroozZare/Parth) is GPL-3. This is exactly what interactive cutting needs (a cut changes the pattern locally) |
| Zarebavani et al., "Fast Sparse Matrix Permutation for Mesh-Based Direct Solvers", 2026 ([arXiv 2602.00898](https://arxiv.org/html/2602.00898v1)) | Mesh patches (about 256 vertices) form a quotient graph that is dissected once. Ordering is up to 10× faster than METIS, at 6–15% more fill | **Idea only** (no code found). Worth it above about 100k vertices |
| Right-looking supernodal variants (Karsavuran, Ng, Peyton, 2024) | Dense blocks inside the factor, so BLAS-3 kernels can be used | **Later**: our next speed step |
| SuiteSparse | AMD and CAMD are BSD-3. CHOLMOD Cholesky is LGPL and its supernodal module GPL. METIS (Apache-2) is C | Not linked. No C dependencies; written from the papers instead |

## 2. What is implemented

All in Odin, with no third-party code:
- `sparse.odin`: triplet assembly into the upper triangle in CSC, with
  duplicates summed and lower entries folded. The pattern is kept so values
  can be refilled (`sparse_refill`).
- `ordering.odin`: nested dissection.
  - Separators are breadth-first level sets from a pseudo-peripheral vertex,
    using the smallest level that leaves at least a fifth on each side. The
    separator is then thinned.
  - Disconnected parts are handled separately.
  - Leaves of up to 128 vertices get an exact minimum-degree ordering, with
    `u128` bitsets as adjacency.
- `cholesky.odin`: LDLᵀ in three phases.
  - **analyze:** ordering, elimination tree and column counts.
  - **factor:** up-looking, rerun on new values with the same pattern.
  - **solve.**
  - Zero or non-finite pivots are reported.
- `cg.odin`: Jacobi-preconditioned conjugate gradients, for very large
  systems and as a cross-check.
- `lscm.odin`: LSCM (Lévy et al. 2002), written as conformal energy minus
  boundary area, with two pins. `--flatten lscm` (and "Flatten: LSCM" in the
  GUI) re-flattens xatlas's charts with it. Packing is still xatlas's.

**Tests** (`--selftest`):
- Matches dense elimination to 2.8e-16.
- 120×120 grid: residual 2.7e-16. The ordering cuts the factor from 1.71M to
  278k entries.
- Refactoring with new values; conjugate gradients agree to 3e-11.
- Disconnected matrices; zero pivots are reported.
- LSCM is exact (stretch 1.00000) on a flat patch and an open half-cylinder.

## 3. Numbers

`OzoneUV --bench-solver`: mesh graph Laplacian + 1e-3·I, one Windows desktop
core.

| Vertices | Ordering | Symbolic | Factor | Solve | nnz(L)/nnz(A) | Without ordering |
|---|---|---|---|---|---|---|
| 9.7k | 6 ms | 2 ms | 22 ms | 1 ms | 9.3 | 566 ms |
| 38.6k | 28 ms | 7 ms | 175 ms | 6 ms | 11.4 | 9.2 s (53× slower) |
| 102k | 87 ms | 18 ms | 667 ms | 18 ms | 12.5 | — |
| 240k | 224 ms | 45 ms | 2.6 s | 47 ms | 13.8 | — |

LSCM on xatlas's charts, flattened by xatlas vs by us. The cut is identical,
so only the flattening differs:

| Mesh | xatlas: over 10% / worst | OzoneUV LSCM: over 10% / worst |
|---|---|---|
| 30k sphere, 8 charts | 98% / 1.23 | **3% / 1.11** |
| 30k sphere, other cut | 1% / 1.10 | 12% / 1.13 |
| 120k sphere, 9 charts | 100% / 1.18 | **71% / 1.16** |
| Gazebo, 304 charts | 1% / 1.40 | 4% / 1.78 |

LSCM keeps angles, not areas. Where xatlas used a planar projection
(hard-surface parts), that can be better. SLIM, which balances both, is the
next step.

## 4. Next steps, in order

1. **SLIM** (Rabinovich et al. 2017) on this solver. It refactors the same
   pattern every iteration, which `cholesky_factor` already supports. Compare
   with Progressive Parameterizations (Liu et al. 2018).
2. **Speed:**
   - Supernodal blocks (dense kernels): an estimated 3–8× on factor.
   - Factor the two halves of every dissection in parallel (they are
     independent): another 2–4× on desktop CPUs.
   - Better separators: boundary refinement (Fiduccia–Mattheyses style)
     should bring fill closer to METIS's. Ours is about 12–14× nnz(A); METIS
     is typically lower on meshes (not measured here).
3. **Cutting.** Keep the dissection tree and re-order only what a cut changed
   (Parth's idea, written from the paper). Then OptCuts-style cut search and
   Variational Surface Cutting, which give your artist's "one cut" or
   "two mirrored cuts" on a sphere.
4. **Packing** of our own (skyline + TABI-style compaction), then xatlas can
   go.

## 5. SLIM (added the same day)

`slim.odin`: SLIM (Rabinovich et al. 2017) on the solver. It works as
follows:
- **Start:** LSCM when that has no flipped triangles, otherwise Tutte
  (Floater 1997).
- **Each step:** a reweighted as-rigid-as-possible step towards the symmetric
  Dirichlet energy. The pattern is analysed once and only refactored after
  that.
- **Line search:** stops short of the first triangle flip (Smith & Schaefer
  2015), then halves until the energy drops.
- **Results are reproducible:** boundaries and pins follow the face order,
  not hash-map order.

**Tests:**
- A flat patch started from a circle reaches energy 1.0000 (isometric) in 17
  iterations.
- A hemisphere's worst stretch goes from 1.37 (LSCM) to 1.15, with no flips.

**Same seams (Fast seam search), three flatteners.** "Over 10%" is the share
of surface stretched or squashed by more than 10%; "worst" is the most
distorted triangle.

| Mesh | xatlas: over 10% / worst | LSCM: over 10% / worst | SLIM: over 10% / worst | SLIM time (total) |
|---|---|---|---|---|
| Gazebo, 304 charts | 1% / 1.40 | 4% / 1.77 | **0% / 1.51** | 0.55 s |
| 30k sphere | 98% / 1.23 | 7% / 1.13 | **4% / 1.08** | 1.05 s |
| 30k sphere, other cut | 1% / 1.10 | 26% / 1.14 | **1% / 1.07** | 2.2 s |
| 120k sphere | 100% / 1.18 | 35% / 1.14 | **0% / 1.04** | 13.8 s |
| Lion, 160k triangles, 1314 charts | 16% / **846** | 16% / 3.29 | **1% / 1.49** | 27 s (xatlas 21 s) |

On the lion, xatlas's own flattening collapses some triangles (worst 846×).
SLIM never does. The seams are still xatlas's (1314 jagged charts), so our
own cutting is the next step.
