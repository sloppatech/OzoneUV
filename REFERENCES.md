# OzoneUV: scientific sources

This file lists the papers and books OzoneUV's methods come from. All of
OzoneUV's own algorithms were written in Odin from these publications. No code
was taken from any paper's reference implementation. Third-party code that is
linked into the program (xatlas, ufbx, raylib) is listed in
`THIRD_PARTY_NOTICES.md`.

The file has three sections:
1. **Implemented:** the method runs in OzoneUV.
2. **Ideas adopted:** a paper's idea was taken over, but not its method as
   published.
3. **Studied, not implemented:** papers that were read and compared while
   designing OzoneUV, some of them candidates for later steps.

## 1. Implemented

### Flattening (`lscm.odin`, `slim.odin`)

| Source | Used for |
|---|---|
| B. Lévy, S. Petitjean, N. Ray, J. Maillot. *Least Squares Conformal Maps for Automatic Texture Atlas Generation.* ACM Transactions on Graphics 21(3), SIGGRAPH 2002. | LSCM, the first flattening of every piece |
| J. Hutchinson. *Computing Conformal Maps and Minimal Surfaces.* Proc. Centre for Mathematics and its Applications 26, 1991. P. Mullen, Y. Tong, P. Alliez, M. Desbrun. *Spectral Conformal Parameterization.* Computer Graphics Forum 27(5), SGP 2008. | LSCM written as conformal energy = Dirichlet energy − boundary area |
| M. Rabinovich, R. Poranne, D. Panozzo, O. Sorkine-Hornung. *Scalable Locally Injective Mappings.* ACM Transactions on Graphics 36(2), 2017. | SLIM: symmetric Dirichlet energy, local-global iteration with reweighting, the default flattener |
| J. Smith, S. Schaefer. *Bijective Parameterization with Free Boundaries.* ACM Transactions on Graphics 34(4), SIGGRAPH 2015. | Line search that stops before the first triangle flips |
| W. T. Tutte. *How to Draw a Graph.* Proc. London Mathematical Society 13, 1963. M. S. Floater. *Parametrization and Smooth Approximation of Surface Triangulations.* Computer Aided Geometric Design 14(3), 1997. | Tutte embedding: flip-free starting map for SLIM when LSCM flips triangles |

### Sparse solver (`sparse.odin`, `ordering.odin`, `cholesky.odin`, `cg.odin`)

| Source | Used for |
|---|---|
| A. George. *Nested Dissection of a Regular Finite Element Mesh.* SIAM Journal on Numerical Analysis 10(2), 1973. | Nested dissection ordering |
| A. George, J. W. H. Liu. *Computer Solution of Large Sparse Positive Definite Systems.* Prentice-Hall, 1981. | Level-set separators from a pseudo-peripheral vertex |
| A. George, J. W. H. Liu. *The Evolution of the Minimum Degree Ordering Algorithm.* SIAM Review 31(1), 1989. | Minimum-degree ordering of the dissection leaves |
| J. W. H. Liu. *The Role of Elimination Trees in Sparse Factorization.* SIAM Journal on Matrix Analysis and Applications 11(1), 1990. | Elimination tree and symbolic analysis |
| T. A. Davis. *Direct Methods for Sparse Linear Systems.* SIAM, 2006 (ch. 4). | Up-looking LDLᵀ factorization, separate symbolic and numeric phases |
| M. R. Hestenes, E. Stiefel. *Methods of Conjugate Gradients for Solving Linear Systems.* Journal of Research of the National Bureau of Standards 49(6), 1952. | Jacobi-preconditioned conjugate gradients (large systems, cross-check) |

### Cutting: where the seams go (`cut.odin`)

| Source | Used for |
|---|---|
| D. Eppstein. *Dynamic Generators of Topologically Embedded Graphs.* SODA 2003. J. Erickson, K. Whittlesey. *Greedy Optimal Homotopy and Homology Generators.* SODA 2005. | Tree–cotree cut graph that opens handles so a piece becomes a disk |
| M. Fiedler. *Algebraic Connectivity of Graphs.* Czechoslovak Mathematical Journal 23, 1973. R. Liu, H. Zhang. *Segmentation of 3D Meshes through Spectral Clustering.* Pacific Graphics 2004. | Fiedler vector of a crease-weighted Laplacian as a split field (by inverse iteration) |
| N. Sharp, K. Crane. *Variational Surface Cutting.* ACM Transactions on Graphics 37(4), SIGGRAPH 2018. | Comparison of spectral cuts with other seam layouts, which guided the choice of split fields |
| S. Katz, A. Tal. *Hierarchical Mesh Decomposition Using Fuzzy Clustering and Cuts.* ACM Transactions on Graphics 22(3), SIGGRAPH 2003. | Min-cut refinement of each split inside a band around the seam |
| E. A. Dinic. *Algorithm for Solution of a Problem of Maximum Flow in a Network with Power Estimation.* Soviet Mathematics Doklady 11, 1970. | Max-flow for that min-cut |
| E. W. Dijkstra. *A Note on Two Problems in Connexion with Graphs.* Numerische Mathematik 1, 1959. | Shortest paths: the slit between a closed piece's farthest points, joining boundary loops |
| Y. Eldar, M. Lindenbaum, M. Porat, Y. Y. Zeevi. *The Farthest Point Strategy for Progressive Image Sampling.* IEEE Transactions on Image Processing 6(9), 1997. | Farthest-point sampling of a piece's extremities (distance-field split fields) |
| H. Wadell. *Volume, Shape, and Roundness of Quartz Particles.* Journal of Geology 43(3), 1935. | Sphericity π^(1/3)(6V)^(2/3)/A, which detects round objects for the one-seam rule |

### Hiding seams (`ao.odin`)

| Source | Used for |
|---|---|
| S. Zhukov, A. Iones, G. Kronin. *An Ambient Light Illumination Model.* Rendering Techniques '98 (Eurographics Workshop on Rendering), 1998. | Ambient occlusion as the measure of how visible a seam is |
| T.-T. Wong, W.-S. Luk, P.-A. Heng. *Sampling with Hammersley and Halton Points.* Journal of Graphics Tools 2(2), 1997. | Fixed, cosine-weighted Hammersley ray directions (same result on every run) |
| T. Möller, B. Trumbore. *Fast, Minimum Storage Ray-Triangle Intersection.* Journal of Graphics Tools 2(1), 1997. | Ray–triangle test |
| T. L. Kay, J. T. Kajiya. *Ray Tracing Complex Scenes.* SIGGRAPH 1986. | Bounding volume hierarchy and slab test for ray–box intersection |

### Seam brush (`brush.odin`)

| Source | Used for |
|---|---|
| P. E. Hart, N. J. Nilsson, B. Raphael. *A Formal Basis for the Heuristic Determination of Minimum Cost Paths.* IEEE Transactions on Systems Science and Cybernetics 4(2), 1968. | A* search: brush strokes snap to the cheapest edge path |

### Measuring the result (`unwrap.odin`)

| Source | Used for |
|---|---|
| P. V. Sander, J. Snyder, S. J. Gortler, H. Hoppe. *Texture Mapping Progressive Meshes.* SIGGRAPH 2001. | L2 stretch metric and its normalisation; also the per-triangle stretch behind the "over 10%" and "worst" figures |

## 2. Ideas adopted

| Source | What was taken over |
|---|---|
| Wang et al. *PartUV: Part-Based UV Unwrapping of 3D Meshes.* SIGGRAPH Asia 2025, arXiv 2511.16659. | Split a piece recursively until its distortion is under a bound. OzoneUV uses geometric split fields in place of the learned part tree. |
| *Semantic and visibility-aware UV parameterization*, arXiv 2509.25094 (ICLR 2026). | Pulling seams into occluded areas, which OzoneUV does through an ambient-occlusion factor in the seam cost (no neural network). |
| B. Zarebavani, D. M. Kaufman, D. I. W. Levin, M. Mehri Dehnavi. *Adaptive Algebraic Reuse of Reordering in Cholesky Factorizations with Dynamic Sparsity Patterns* ("Parth"). ACM Transactions on Graphics, 2025, arXiv 2501.04011. | Reuse the dissection tree when a cut changes the matrix pattern only locally. This is noted as the next solver step and not yet implemented. Its code (GPL-3) was not used. |
| Z. Li, D. M. Kaufman, V. G. Kim, J. Solomon, A. Sheffer. *OptCuts: Joint Optimization of Surface Cuts and Parameterization.* ACM Transactions on Graphics 37(6), SIGGRAPH Asia 2018. | One distortion bound drives the cutting. It is the model for the Quality slider (seams against stretch). |

The incremental chart growing in OzoneUV's patch to xatlas
(`third_party/xatlas/OZONE_PATCH.md`) uses standard techniques: running
covariance sums for the plane fit, boundary-only projection, and a
sort-and-sweep overlap test. It is not based on a particular paper.

## 3. Studied, not implemented

These were compared in the research notes (`docs/speed-research.md`,
`docs/solver-research.md`, and the design document). Some are candidates for
later steps.

| Source | Topic |
|---|---|
| Zarebavani et al. *Fast Sparse Matrix Permutation for Mesh-Based Direct Solvers.* arXiv 2602.00898, 2026. | Patch-level dissection for very large meshes |
| M. O. Karsavuran, E. G. Ng, B. W. Peyton. Right-looking supernodal Cholesky variants, 2024. | Dense-block (supernodal) factorization: the next speed step |
| A. Sheffer, B. Lévy, M. Mogilnitsky, A. Bogomyakov. *ABF++: Fast and Robust Angle Based Flattening.* ACM Transactions on Graphics 24(2), 2005. | Angle-based flattening (Blender's default) |
| L. Liu, L. Zhang, Y. Xu, C. Gotsman, S. J. Gortler. *A Local/Global Approach to Mesh Parameterization* (ARAP). Computer Graphics Forum 27(5), SGP 2008. | As-rigid-as-possible flattening |
| R. Sawhney, K. Crane. *Boundary First Flattening.* ACM Transactions on Graphics 37(1), 2017, arXiv 1704.06873. | Planned "Straighten" tool (chart outlines) |
| L. Liu, C. Ye, R. Ni, X.-M. Fu. *Progressive Parameterizations.* ACM Transactions on Graphics 37(4), SIGGRAPH 2018. | Possibly faster alternative to SLIM |
| N. Ray, B. Lévy. *Hierarchical Least Squares Conformal Map.* Pacific Graphics 2003. | Multigrid LSCM for very large charts |
| D. Cohen-Steiner, P. Alliez, M. Desbrun. *Variational Shape Approximation.* SIGGRAPH 2004. D. Julius, V. Kraevoy, A. Sheffer. *D-Charts: Quasi-Developable Mesh Segmentation.* Computer Graphics Forum 24(3), Eurographics 2005. | Cluster-based chart segmentation |
| Gu, Vining, Sheffer. *TABI.* arXiv 2602.07782, 2026. Vining et al. *FastAtlas.* Eurographics 2025. Learning-based irregular packing, arXiv 2309.10329. | Packing: the planned own packer (packing is still xatlas's) |
| FlexPara, arXiv 2504.19210. *Flatten Anything*, arXiv 2405.14633. | Neural parameterization, rejected so the program stays a single executable |
| D. Bommes, H. Zimmer, L. Kobbelt. *Mixed-Integer Quadrangulation.* SIGGRAPH 2009. M. Campen, H. Shen, J. Zhou, D. Zorin. *Seamless Parametrization with Arbitrary Cones for Arbitrary Genus.* ACM Transactions on Graphics 39(1), 2019. | Seamless and quad-aligned maps |

## File formats

These are specifications, not research:
- **glTF 2.0:** the Khronos Group specification.
- **Collada (.dae):** the COLLADA 1.4.1 specification (Khronos Group).
- **Binary FBX 7.4 export:** Autodesk publishes no specification. The writer
  follows publicly documented descriptions of the binary layout and is
  verified by reading its files back through ufbx.
- **FBX import:** handled by ufbx.

## A note on the entries

Titles, authors and venues were checked against the research notes in
`docs/` where those notes give them. Some details (volume and issue numbers,
and the classic papers in sections 1 and 3) were written from memory. They
should be checked before the list is published, for example in a paper or on
the OzoneUV website.
