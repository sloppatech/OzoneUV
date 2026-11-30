# OzoneUV: scientific sources

This file lists the papers and books OzoneUV's methods come from. All of
OzoneUV's own algorithms were written in Odin from these publications. No code
was taken from any paper's reference implementation. Third-party code that is
linked into the program (xatlas, ufbx, raylib) is listed in
`THIRD_PARTY_NOTICES.md`.

The file has five sections:
1. **Implemented:** the method runs in OzoneUV.
2. **Ideas adopted:** a paper's idea was taken over, but not its method as
   published.
3. **Studied, not implemented:** papers that were read and compared while
   designing OzoneUV, some of them candidates for later steps.
4. **Packing:** a review of the state of the art.
5. **Edge-guided seams:** research for the next step.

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
| N. Pietroni, C. Dumery, R. Falque, M. Liu, T. Vidal-Calleja, O. Sorkine-Hornung. *Computational Pattern Making from 3D Garment Models.* ACM Transactions on Graphics 41(4), SIGGRAPH 2022. | Pattern-making seam layout: curvature-aligned cross field, field-traced seams, insertion and removal against a distortion bound (`crossfield.odin`, in progress) |
| F. Knöppel, K. Crane, U. Pinkall, P. Schröder. *Globally Optimal Direction Fields.* ACM Transactions on Graphics 32(4), SIGGRAPH 2013. | The smoothest cross field with soft alignment, as one sparse linear solve (`crossfield.odin`) |
| D. Bommes, H. Zimmer, L. Kobbelt. *Mixed-Integer Quadrangulation.* ACM Transactions on Graphics 28(3), SIGGRAPH 2009. | Aligning the cross field to principal curvature, weighted by its anisotropy |
| D. Cohen-Steiner, P. Alliez, M. Desbrun. *Variational Shape Approximation.* ACM Transactions on Graphics 23(3), SIGGRAPH 2004. | Grouping faces by facing direction: front, back and edge of thin plates (`plates.odin`) |
| S. Katz, A. Tal. *Hierarchical Mesh Decomposition Using Fuzzy Clustering and Cuts.* ACM Transactions on Graphics 22(3), SIGGRAPH 2003. | Min-cut refinement of each split inside a band around the seam, and of every border between two parts (`parts.odin`) |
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

### Seams on colour edges of the texture (`texedges.odin`)

| Source | Used for |
|---|---|
| J. Canny. *A Computational Approach to Edge Detection.* IEEE Transactions on Pattern Analysis and Machine Intelligence 8(6), 1986. | Colour edges of the model's base colour texture: Gaussian smoothing, non-maximum suppression, hysteresis (high:low 2.5) |
| S. Di Zenzo. *A Note on the Gradient of a Multi-Image.* Computer Vision, Graphics, and Image Processing 33, 1986. | The gradient of a colour image (largest eigenvalue of the summed structure tensor), so edges between equally bright colours are found too |
| stb_image v2.27, S. Barrett (public domain / MIT). | Decoding the textures (our own static copy, `native/ozone_image.c`) |

### Seams on feature lines of the geometry (`featurelines.odin`)

| Source | Used for |
|---|---|
| S. Rusinkiewicz. *Estimating Curvatures and Their Derivatives on Triangle Meshes.* 3DPVT 2004, 486–493. | Curvature tensor per face from the vertex normals along its edges (least squares), averaged at the vertices |
| G. Taubin. *A Signal Processing Approach to Fair Surface Design.* SIGGRAPH 1995. | λ\|μ smoothing of a copy of the surface before measuring curvature: removes noise without shrinking the model |
| K. Hildebrandt, K. Polthier, M. Wardetzky. *Smooth Feature Lines on Surface Meshes.* SGP 2005. | Filtering the curvature (1-ring smoothing of the tensors) so lines come out smooth |
| Y. Ohtake, A. Belyaev, H.-P. Seidel. *Ridge-Valley Lines on Meshes via Implicit Surface Fitting.* ACM TOG 23(3), SIGGRAPH 2004. S. Yoshizawa, A. Belyaev, H.-P. Seidel. *Fast and Robust Detection of Crest Lines on Meshes.* SPM 2005. | The definition of ridges and valleys by the principal curvature largest in absolute value (here as curvature bands, see `docs/decisions.md`) |
| D. D. Hoffman, W. A. Richards. *Parts of Recognition.* Cognition 18, 1984 (the minima rule). Y. Lee, S. Lee, A. Shamir, D. Cohen-Or, H.-P. Seidel. *Intelligent Mesh Scissoring Using 3D Snakes.* Pacific Graphics 2004. | Concave lines are where people see part boundaries; the strongly concave band is made cheap and the cut optimisation finds its middle. Valleys count fully, ridges half |
| J. Canny 1986 (above). | Hysteresis: strong curvature starts a line, weaker connected curvature continues it |

### Parts: what an artist textures on its own (`parts.odin`)

| Source | Used for |
|---|---|
| A. Shamir. *A Survey on Mesh Segmentation Techniques.* Computer Graphics Forum 27(6), 2008. | The face adjacency graph (one node per triangle) as the basis of segmentation |
| P. F. Felzenszwalb, D. P. Huttenlocher. *Efficient Graph-Based Image Segmentation.* International Journal of Computer Vision 59(2), 2004. | The segmentation: edges in increasing weight, merge when no stronger than the regions' internal variation plus k/size; small regions joined afterwards |
| CIE 1976 L\*a\*b\* colour space (ΔE\*ab). | Colour differences between faces as the eye sees them |
| D. D. Hoffman, M. Singh. *Salience of Visual Parts.* Cognition 63, 1997. | What counts as a part: size relative to the whole and a body (a minimum width), not a stroke |

### Stacking identical pieces (`stack.odin`)

| Source | Used for |
|---|---|
| N. J. Mitra, L. Guibas, M. Pauly. *Partial and Approximate Symmetry Detection for 3D Geometry.* ACM Transactions on Graphics 25(3), 560–568, SIGGRAPH 2006. | The scheme: match signatures, align, verify |
| B. K. P. Horn. *Closed-Form Solution of Absolute Orientation Using Unit Quaternions.* Journal of the Optical Society of America A 4(4), 1987. | The best rigid motion between corresponding vertices (and, with the copy reflected first, mirrored copies) |
| C. G. J. Jacobi's eigenvalue method (1846), as in standard numerical texts. | Eigenvectors of the small symmetric matrices (Horn's 4×4, the 3×3 covariance) |

### Seam brush (`brush.odin`)

| Source | Used for |
|---|---|
| P. E. Hart, N. J. Nilsson, B. Raphael. *A Formal Basis for the Heuristic Determination of Minimum Cost Paths.* IEEE Transactions on Systems Science and Cybernetics 4(2), 1968. | A* search: brush strokes snap to the cheapest edge path |

### Measuring the result (`unwrap.odin`)

| Source | Used for |
|---|---|
| P. V. Sander, J. Snyder, S. J. Gortler, H. Hoppe. *Texture Mapping Progressive Meshes.* SIGGRAPH 2001. | L2 stretch metric and its normalisation; also the per-triangle stretch behind the "over 10%" and "worst" figures |

### Packing (`packer.odin`)

| Source | Used for |
|---|---|
| J. A. Bennell, J. F. Oliveira. *The Geometry of Nesting Problems: A Tutorial.* European Journal of Operational Research 184(2), 397–415, 2008. | The raster (pixel) representation of irregular shapes for overlap tests, one of the four geometric methods the tutorial covers. OzoneUV draws each chart into a texel grid, with the padding grown into the mask |
| B. S. Baker, E. G. Coffman Jr., R. L. Rivest. *Orthogonal Packings in Two Dimensions.* SIAM Journal on Computing 9(4), 846–855, 1980. B. Chazelle. *The Bottom-Left Bin-Packing Heuristic: An Efficient Implementation.* IEEE Transactions on Computers C-32(8), 697–707, 1983. | The bottom-left rule: each chart goes to the lowest place it fits, then the leftmost. Baker et al. show that the result depends strongly on the order of the pieces, which is why OzoneUV tries several orders |
| E. K. Burke, R. Hellier, G. Kendall, G. Whitwell. *A New Bottom-Left-Fill Heuristic Algorithm for the Two-Dimensional Irregular Packing Problem.* Operations Research 54(3), 587–601, 2006. | Bottom-left *fill* for irregular shapes: pieces may drop into holes left between earlier ones, not only onto the top of the stack, which OzoneUV's grid search also allows |
| D. S. Johnson. *Near-Optimal Bin Packing Algorithms.* PhD thesis, MIT, 1973. | Largest pieces first (the "decreasing" orders) |
| H. Freeman, R. Shapira. *Determining the Minimum-Area Encasing Rectangle for an Arbitrary Closed Curve.* Communications of the ACM 18(7), 409–413, 1975. A. M. Andrew. *Another Efficient Algorithm for Convex Hulls in Two Dimensions.* Information Processing Letters 9(5), 1979. | Each chart's smallest bounding box, found on its convex hull (monotone chain), gives the four orientations tried |
| T. A. Feo, M. G. C. Resende. *Greedy Randomized Adaptive Search Procedures.* Journal of Global Optimization 6, 109–133, 1995. | Multi-start: several greedy packings with randomised choices; the best is kept. OzoneUV seeds them, so the result is the same on every run |
| M. Limper, N. Vining, A. Sheffer. *Box Cutter: Atlas Refinement for Efficient Packing via Void Elimination.* ACM Transactions on Graphics 37(4), Article 153, SIGGRAPH 2018. | Cuts to pack tighter (`boxcut.odin`). The loop of cutting and repacking, void boxes in the atlas and in each chart's L1-aligned box, cut lines moved within 5% to the shortest cut, cuts along mesh edges, every candidate packed before one is chosen, pieces under 1% not cut off, seam budget +30% or +50%. Distortion is unchanged. Our additions and readings are in `docs/decisions.md` |

OzoneUV's own engineering, not taken from a paper:
- **Run-jumping search:** a mask is stored as runs, and the search jumps between free runs in the grid's bit rows.
- **Search hints:** identical masks start their search where the last one was placed.
- **Scale search:** the largest scale is found by bracketing and bisection on a coarse grid, then confirmed at full size.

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

| Source                                                                                                                                                                                                                                  | Topic                                                                      |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| Zarebavani et al. *Fast Sparse Matrix Permutation for Mesh-Based Direct Solvers.* arXiv 2602.00898, 2026.                                                                                                                               | Patch-level dissection for very large meshes                               |
| M. O. Karsavuran, E. G. Ng, B. W. Peyton. Right-looking supernodal Cholesky variants, 2024.                                                                                                                                             | Dense-block (supernodal) factorization: the next speed step                |
| A. Sheffer, B. Lévy, M. Mogilnitsky, A. Bogomyakov. *ABF++: Fast and Robust Angle Based Flattening.* ACM Transactions on Graphics 24(2), 2005.                                                                                          | Angle-based flattening (Blender's default)                                 |
| L. Liu, L. Zhang, Y. Xu, C. Gotsman, S. J. Gortler. *A Local/Global Approach to Mesh Parameterization* (ARAP). Computer Graphics Forum 27(5), SGP 2008.                                                                                 | As-rigid-as-possible flattening                                            |
| R. Sawhney, K. Crane. *Boundary First Flattening.* ACM Transactions on Graphics 37(1), 2017, arXiv 1704.06873.                                                                                                                          | Planned "Straighten" tool (chart outlines)                                 |
| L. Liu, C. Ye, R. Ni, X.-M. Fu. *Progressive Parameterizations.* ACM Transactions on Graphics 37(4), SIGGRAPH 2018.                                                                                                                     | Possibly faster alternative to SLIM                                        |
| N. Ray, B. Lévy. *Hierarchical Least Squares Conformal Map.* Pacific Graphics 2003.                                                                                                                                                     | Multigrid LSCM for very large charts                                       |
| N. Pietroni, C. Dumery, R. Falque, M. Liu, T. Vidal-Calleja, O. Sorkine-Hornung. *Computational Pattern Making from 3D Garment Models.* ACM Transactions on Graphics 41(4), SIGGRAPH 2022. | Pattern-making seam layout: curvature-aligned cross field, field-traced seams, insertion and removal against a distortion bound (`crossfield.odin`, in progress) |
| F. Knöppel, K. Crane, U. Pinkall, P. Schröder. *Globally Optimal Direction Fields.* ACM Transactions on Graphics 32(4), SIGGRAPH 2013. | The smoothest cross field with soft alignment, as one sparse linear solve (`crossfield.odin`) |
| D. Bommes, H. Zimmer, L. Kobbelt. *Mixed-Integer Quadrangulation.* ACM Transactions on Graphics 28(3), SIGGRAPH 2009. | Aligning the cross field to principal curvature, weighted by its anisotropy |
| D. Cohen-Steiner, P. Alliez, M. Desbrun. *Variational Shape Approximation.* SIGGRAPH 2004. D. Julius, V. Kraevoy, A. Sheffer. *D-Charts: Quasi-Developable Mesh Segmentation.* Computer Graphics Forum 24(3), Eurographics 2005.        | Cluster-based chart segmentation                                           |
| Packing research: see section 4.                                                                                                                                                                                                        |                                                                            |
| FlexPara, arXiv 2504.19210. *Flatten Anything*, arXiv 2405.14633.                                                                                                                                                                       | Neural parameterization, rejected so the program stays a single executable |
| D. Bommes, H. Zimmer, L. Kobbelt. *Mixed-Integer Quadrangulation.* SIGGRAPH 2009. M. Campen, H. Shen, J. Zhou, D. Zorin. *Seamless Parametrization with Arbitrary Cones for Arbitrary Genus.* ACM Transactions on Graphics 39(1), 2019. | Seamless and quad-aligned maps                                             |
|                                                                                                                                                                                                                                         |                                                                            |

## 4. Packing: the state of the art (reviewed 2026-11-28)

OzoneUV's packer is a raster bottom-left-fill packer with multi-start. The
works below are the current research on packing irregular shapes, from texture
atlases and from industrial nesting (cutting cloth, sheet metal and wood).

| Source | Idea | What it offers OzoneUV |
|---|---|---|
| T. Nöll, D. Stricker. *Efficient Packing of Arbitrarily Shaped Charts for Automatic Texture Atlas Generation.* Computer Graphics Forum 30(4), 1309–1317, EGSR 2011. | "Modulo valid packings": charts may wrap around the atlas edges, because texture coordinates repeat | A few percent more fill, but only for textures sampled with wrap-around. An option at most |
| M. Limper, N. Vining, A. Sheffer. *Box Cutter: Atlas Refinement for Efficient Packing via Void Elimination.* ACM Transactions on Graphics 37(4), SIGGRAPH 2018. | Cut charts further in UV space where they leave empty space, without changing distortion. On average 68% better packing efficiency, with seam length allowed to grow by at most 50% | **Implemented** (section 1, `boxcut.odin`) |
| H.-Y. Liu, X.-M. Fu, C. Ye, S. Chai, L. Liu. *Atlas Refinement with Bounded Packing Efficiency.* ACM Transactions on Graphics 38(4), SIGGRAPH 2019. | Make chart boundaries axis-aligned (motorcycle graphs), so packing becomes rectangle packing; a guaranteed efficiency bound (80% in their tests, with about 79% longer seams) | Goes with the planned straightening of hard-surface charts |
| F. Gu, N. Vining, A. Sheffer. *TABI: Tight and Balanced Interactive Atlas Packing.* Computer Graphics Forum, 2026, arXiv 2602.07782. | GPU packing in rows: empty space between irregular charts is compacted horizontally and vertically, and row widths and orientations are balanced for varying chart heights. 464 times faster than the fastest offline packer, with 48% less of the downscaling other real-time packers cause | The compaction step (sliding charts together after the greedy pass) also works on the CPU, as a finishing pass |
| N. Vining et al. *FastAtlas: Real-Time Compact Atlases for Texture Space Shading.* Computer Graphics Forum, Eurographics 2025. | Real-time atlasing on the GPU | Shows that live repacking while editing is feasible |
| J. Gardeyn, T. Wauters. *An open-source heuristic to reboot 2D nesting research* ("sparrow"), arXiv 2509.13329, 2025. J. Gardeyn, T. Wauters. *Decoupling Geometry from Optimization in 2D Irregular Cutting and Packing Problems: an Open-Source Collision Detection Engine* ("jagua-rs"), INFORMS Journal on Computing, arXiv 2508.08341. | The current state of the art in industrial strip nesting. An exploration phase is followed by a compression phase: the strip is shrunk step by step and the resulting overlaps are resolved by local search. A separate collision engine answers all geometry questions | The compression phase is the strongest known way to squeeze out the last percent: shrink the square a little more and push charts apart until nothing overlaps. Interesting for models with few charts, where greedy packing leaves holes. Code is open source; licence to be checked before reading it |
| Learning-based packing: Q. Yang et al. *Learning Based 2D Irregular Shape Packing*, arXiv 2309.10329, 2023. T. Xue et al. *Learning Gradient Fields for Scalable and Generalizable Irregular Packing*, SIGGRAPH Asia 2023, arXiv 2310.19814. | A network learns the order and placement | Not usable in a single executable without a trained model. The takeaway is that the order of the charts matters most, which OzoneUV's multi-start already explores |
| B. Lévy et al. 2002 (section 1). | A "Tetris" packer that drops charts onto a horizon line | The classic texture-atlas packer, superseded by raster bottom-left-fill |

**Conclusion:**
- **Where OzoneUV stands:** its packer belongs to the established family, raster bottom-left-fill with multi-start.
- **Box Cutter:** cutting charts that block the scale fixes OzoneUV's one clear weakness, long thin charts. Now implemented.
- **Compression or compaction pass** (sparrow, TABI): this is the best known way to gain the last few percent of fill.

## 5. Edge-guided seams (reviewed 2026-11-28)

The question: can visible lines on the model guide where the seams go? Such
lines are creases, the edges of clothing and hair, and colour edges in an
existing texture.

| Source | Idea | What it offers OzoneUV |
|---|---|---|
| A. Sheffer, J. C. Hart. *Seamster: Inconspicuous Low-Distortion Texture Seam Layout.* IEEE Visualization 2002. | Seams run through high-curvature regions and places that are hard to see, where they are least conspicuous | The classic paper behind OzoneUV's seam cost (crease weighting plus ambient occlusion). Supports making creases count more |
| Y. Ohtake, A. Belyaev, H.-P. Seidel. *Ridge-Valley Lines on Meshes via Implicit Surface Fitting.* ACM Transactions on Graphics 23(3), 609–612, SIGGRAPH 2004. | Ridges and valleys (extrema of principal curvature along their direction), found with derivatives of a fitted implicit surface; independent of view and scale | **Implemented** (section 1, `featurelines.odin`, setting "Feature lines") |
| K. Hildebrandt, K. Polthier, M. Wardetzky. *Smooth Feature Lines on Surface Meshes.* Symposium on Geometry Processing 2005, 85–90. | The same lines from discrete operators directly on the mesh, with filtering, so they come out smooth instead of squiggly | **Implemented**: its filtering (section 1) |
| A. Hubeli, M. Gross. *Multiresolution Feature Extraction for Unstructured Meshes.* IEEE Visualization 2001 (from memory, not checked). | Features found across scales, then thinned into lines | Sorts the large lines from noise on sculpted models |
| J. Canny. *A Computational Approach to Edge Detection.* IEEE Transactions on Pattern Analysis and Machine Intelligence 8(6), 679–698, 1986. | The standard image edge detector | **Implemented** (section 1, `texedges.odin`, setting "Texture edges") |
| N. Ray, V. Nivoliers, S. Lefebvre, B. Lévy. *Invisible Seams.* Computer Graphics Forum 29(4), 1489–1496, EGSR 2010. | Line texels up across a seam and constrain their colours, so filtering shows no break | The complement: makes the seams that are left invisible after baking |
| A. Maggiordomo, P. Cignoni, M. Tarini. *Texture Defragmentation for Photo-Reconstructed 3D Models.* Computer Graphics Forum 40(2), 65–78, 2021. | Edit an existing textured atlas by merging charts, without resampling the texture from scratch | For models that arrive with a texture (photogrammetry, AI-generated models like waifu026): fewer, larger charts while the texture is kept |
| Wang et al. *PartUV*, 2025 (section 2). | Seams on part boundaries fall where they are hard to see | Same conclusion from the learned side |
| Learned artist seams: *SeamCrafter* (arXiv 2509.20725, 2025). *ArtUV* with SeamGPT (arXiv 2509.20710, 2025). *SeamGen* (arXiv 2607.12379, 2026). *DreamUV* (arXiv 2606.22445, 2026). *MeshQuery* (arXiv 2610.02507, 2026; a vision-language model plans the seams). | Networks trained on seams drawn by artists | Not usable in a single executable. They confirm that artists cut along semantic and feature boundaries. Only listings and abstracts were read |

**Finding:** no paper was found that places seams along colour edges of a
model's existing texture. The searches covered seam placement, texture-aware
seams and re-unwrapping textured meshes. Feature lines (Hildebrandt et al.)
plus texture colour edges (Canny) would both feed OzoneUV's existing seam
cost, as ambient occlusion does today.

## 6. Garment pattern making (reviewed 2026-11-29)

Cutting a 3D garment into flat sewing pieces is nearly UV unwrapping with a
stricter stretch limit (fabric barely stretches). Tailoring adds conventions
UV tools lack: darts, seams where the body hides them, panels per garment
part, grain direction, and mirrored left and right pieces.

| Source | What it offers OzoneUV |
|---|---|
| N. Pietroni, C. Dumery, R. Falque, M. Liu, T. Vidal-Calleja, O. Sorkine-Hornung. *Computational Pattern Making from 3D Garment Models.* ACM Transactions on Graphics 41(4), Article 157, SIGGRAPH 2022. | Closest to our cutter: patches with bounded distortion, plus seam symmetry, darts and fabric grain alignment. The main candidate for **darts** (a short wedge cut that relieves a curved area instead of a full seam) and for **grain**-aligned charts (a stricter Upright) |
| S. Bang, M. Korosteleva, S.-H. Lee. *Estimating Garment Patterns from Static Scan Data.* Computer Graphics Forum 40(6), 273–287, 2021. | Finds the optimal boundary between skin and fabric on a scan. Directly relevant to **part borders** such as waifu026's hotpants hem |
| M. Korosteleva, S.-H. Lee. *NeuralTailor: Reconstructing Sewing Pattern Structures from 3D Point Clouds of Garments.* ACM Transactions on Graphics 41(4), SIGGRAPH 2022. | Learned; not usable directly, but its data shows typical panel layouts (front, back, sleeves, collar) as a reference for Parts |
| Energy-based darted patterns and dart design in pattern-making automation (International Journal of Clothing Science and Technology, 2008 and 2014). | Dart placement by minimising flattening distortion; darts in the right place cut the area error of a flattened patch roughly from 5% to under 3% (from the abstract) |

**Plan:** darts first, as a new cut next to Box Cutter. Where a chart's
stretch is concentrated in a curved area, cut a short dart from the chart's
border towards it instead of splitting the chart. Then grain alignment.
Pietroni et al. and Bang et al. are to be read in full before implementing.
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
`docs/` where those notes give them.

Checked by web search on 2026-11-28 (publisher or library records):
- the packing sources in section 1, except Johnson 1973, Andrew 1979 and Feo &
  Resende 1995;
- all of section 4;
- in section 5: Seamster, Ohtake et al., Hildebrandt et al., Invisible Seams
  and Texture Defrag.

Some details were written from memory: volume and issue numbers, the other
classic papers, Hubeli & Gross, Canny's page numbers, and the authors of
sparrow and jagua-rs. Check them before the list is published, for example in
a paper or on the OzoneUV website.
