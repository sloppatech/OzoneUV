package ozone

// Conservative rasterisation of UV triangles into bit rows (packer masks),
// in exact integer arithmetic, so the CPU and the GPU (gpu.odin) produce the
// very same bits.
//
// Corners are in fixed point (RASTER_ONE units per texel). A texel square
// is outside a triangle only if one edge has all four of its corners
// outside: with the edge's inward normal n, the texel centre c and the half
// texel h, n . (c - p) + h (|n.x| + |n.y|) >= 0 for all three edges means
// covered. Touching counts as covered.

RASTER_BITS :: 8
RASTER_ONE :: 1 << RASTER_BITS // fixed-point units per texel
RASTER_GPU_SPAN :: 64          // triangles up to this many texels across can go to the GPU (fits int32 there)

// One triangle into `bits` (w x h texels, `words` u64 per row).
raster_tri :: proc(p: [3][2]i32, w, h: i32, bits: []u64, words: i32) {
	q := [3][2]i64{{i64(p[0].x), i64(p[0].y)}, {i64(p[1].x), i64(p[1].y)}, {i64(p[2].x), i64(p[2].y)}}
	if (q[1].x - q[0].x) * (q[2].y - q[0].y) - (q[1].y - q[0].y) * (q[2].x - q[0].x) < 0 do q[1], q[2] = q[2], q[1]
	bx0 := clamp(i32(min(q[0].x, q[1].x, q[2].x) >> RASTER_BITS), 0, w - 1)
	bx1 := clamp(i32(max(q[0].x, q[1].x, q[2].x) >> RASTER_BITS), 0, w - 1)
	by0 := clamp(i32(min(q[0].y, q[1].y, q[2].y) >> RASTER_BITS), 0, h - 1)
	by1 := clamp(i32(max(q[0].y, q[1].y, q[2].y) >> RASTER_BITS), 0, h - 1)
	n: [3][2]i64
	reach: [3]i64
	for k in 0 ..< 3 {
		e := q[(k + 1) % 3] - q[k]
		n[k] = {-e.y, e.x}
		reach[k] = (RASTER_ONE / 2) * (abs(n[k].x) + abs(n[k].y))
	}
	for j in by0 ..= by1 {
		row := bits[int(j) * int(words):][:words]
		cy := i64(j) * RASTER_ONE + RASTER_ONE / 2
		for i in bx0 ..= bx1 {
			cx := i64(i) * RASTER_ONE + RASTER_ONE / 2
			inside := true
			for k in 0 ..< 3 {
				if n[k].x * (cx - q[k].x) + n[k].y * (cy - q[k].y) + reach[k] < 0 { inside = false; break }
			}
			if inside do row[i >> 6] |= u64(1) << u64(i & 63)
		}
	}
}

// All triangles (corner indices into `verts`, fixed point) into `bits`. Big
// charts go to the GPU when there is one (gpu.odin): the triangles up to
// RASTER_GPU_SPAN texels across there, larger ones here; the bits are the
// same either way.
raster_tris :: proc(verts: [][2]i32, tris: [][3]i32, w, h: i32, bits: []u64, words: i32) {
	if len(tris) >= GPU_RASTER_MIN {
		small := make([dynamic][3]i32, 0, len(tris), context.temp_allocator)
		big := make([dynamic][3]i32, context.temp_allocator)
		for t in tris {
			p0, p1, p2 := verts[t[0]], verts[t[1]], verts[t[2]]
			sx := (max(p0.x, p1.x, p2.x) >> RASTER_BITS) - (min(p0.x, p1.x, p2.x) >> RASTER_BITS)
			sy := (max(p0.y, p1.y, p2.y) >> RASTER_BITS) - (min(p0.y, p1.y, p2.y) >> RASTER_BITS)
			if sx <= RASTER_GPU_SPAN && sy <= RASTER_GPU_SPAN do append(&small, t)
			else do append(&big, t)
		}
		if len(small) >= GPU_RASTER_MIN && gpu_raster(verts, small[:], w, h, bits, words) {
			for t in big do raster_tri({verts[t[0]], verts[t[1]], verts[t[2]]}, w, h, bits, words)
			return
		}
	}
	for t in tris do raster_tri({verts[t[0]], verts[t[1]], verts[t[2]]}, w, h, bits, words)
}
