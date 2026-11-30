package ozone

// Seams that are already in the file, as forced seams for OzoneUV's cutter:
//
//   - UV seams: edges where the file's own UVs differ on the two sides (the
//     artist's or another tool's previous unwrap). The cutter keeps them and
//     only adds seams where a chart would stretch too much.
//   - Hard edges: edges where the file's normals differ on the two sides
//     (split normals, smoothing groups). Game rule (docs/uv-rules.md): a hard
//     edge must be a UV seam, or a baked normal map shows a line along it.
//
// A flat-shaded export makes every edge hard; taken literally, every
// triangle would become a chart. When hard edges on gentle folds (under
// 20°, where a smooth surface was faceted) make up more than HARD_EDGE_MAX of
// all edge length, hard edges are ignored (and reported). Real hard edges,
// such as a cube's, are sharp folds and don't count towards that.

import "core:math/linalg"

HARD_EDGE_MAX :: 0.3 // hard edges on gentle folds over this share of all edge length: flat-shaded
FLAT_FOLD_COS :: 0.9397 // cos 20°: a hard edge on a gentler fold than this is flat shading
UV_SAME :: 1e-5      // UVs closer than this count as the same

File_Seams :: struct {
	uv_edges:    int,  // edges cut because the file's UVs are split there
	hard_edges:  int,  // edges cut because the file's normals are split there
	flat_shaded: bool, // hard edges were asked for but ignored: the file is flat-shaded
}

// Per corner: the file's seams. nil when there are none (or none asked for).
file_seam_borders :: proc(m: Mesh, uv_seams, hard_edges: bool) -> (cut: []bool, info: File_Seams) {
	nc := len(m.indices)
	use_uv := uv_seams && len(m.uvs) == nc
	use_hard := hard_edges && len(m.normals) == nc
	if !use_uv && !use_hard do return

	// The other corner of each edge (the first corner seen for it).
	Edge :: struct { c, o: int } // corner from va (this face) and from the other face
	edges := make([dynamic]Edge, 0, nc / 2, context.temp_allocator)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		append(&edges, Edge{c, o})
	}
	// The corner of face f at mesh vertex v.
	corner_at :: proc(m: Mesh, f: int, v: u32) -> int {
		for k in 0 ..< 3 do if m.indices[3 * f + k] == v do return 3 * f + k
		return -1
	}
	split_at :: proc(m: Mesh, e: Edge, uv: bool) -> bool {
		f, g := e.c / 3, e.o / 3
		for v in ([2]u32{m.indices[e.c], m.indices[e.c - e.c % 3 + (e.c + 1) % 3]}) {
			a, b := corner_at(m, f, v), corner_at(m, g, v)
			if a < 0 || b < 0 do continue
			if uv {
				if linalg.length(m.uvs[a] - m.uvs[b]) > UV_SAME do return true
			} else {
				if linalg.dot(m.normals[a], m.normals[b]) < 0.999 do return true
			}
		}
		return false
	}

	cut = make([]bool, nc)
	any := false
	if use_uv {
		for e in edges do if split_at(m, e, true) {
			cut[e.c] = true; cut[e.o] = true
			info.uv_edges += 1
			any = true
		}
	}
	if use_hard {
		// Flat shading: hard edges where the surface barely bends (a fold under
		// FLAT_FOLD). A cube's hard edges are 90° folds and don't count.
		hard := make([dynamic]Edge, context.temp_allocator)
		flat_len, all_len: f64
		for e in edges {
			l := f64(linalg.length(m.positions[m.indices[e.c]] - m.positions[m.indices[e.c - e.c % 3 + (e.c + 1) % 3]]))
			all_len += l
			if !split_at(m, e, false) do continue
			append(&hard, e)
			if linalg.dot(face_normal(m, e.c / 3), face_normal(m, e.o / 3)) > FLAT_FOLD_COS do flat_len += l
		}
		if flat_len > HARD_EDGE_MAX * all_len {
			info.flat_shaded = true
		} else {
			for e in hard {
				cut[e.c] = true; cut[e.o] = true
				info.hard_edges += 1
				any = true
			}
		}
	}
	if !any { delete(cut); cut = nil }
	return
}
