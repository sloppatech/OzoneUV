package ozone

// Corners of the charts' outlines, for the pattern makers' rule that a piece
// has about 6-8 corners at most (Pietroni et al. 2022). Measurement only
// (OZONE_CORNERS=1 on the command line).
//
// Each outline loop of a chart in UV space is walked by arc length. The turn
// at a point is the angle between the directions to the points a window
// before and after it (3% of the loop's length, so a corner rounded over
// several short edges still counts once, and noise doesn't). A corner is a
// local peak of the turn over 45°; it is near-right if the turn is 60-120°.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"

CORNER_WINDOW :: 0.03 // share of the loop length on each side
CORNER_MIN :: 45.0    // degrees

Chart_Corners :: struct { corners, right: int }

chart_corners :: proc(r: Unwrap_Result, allocator := context.temp_allocator) -> []Chart_Corners {
	out := make([]Chart_Corners, r.chart_count, allocator)
	nc := len(r.uv_index)
	// Outline half-edges in UV: those without a reverse twin.
	twin := make(map[[2]u32]bool, nc, context.temp_allocator)
	for c in 0 ..< nc do twin[{r.uv_index[c], r.uv_index[c - c % 3 + (c + 1) % 3]}] = true
	next := make(map[u32]u32, context.temp_allocator)
	chart_of := make(map[u32]i32, context.temp_allocator)
	for c in 0 ..< nc {
		a, b := r.uv_index[c], r.uv_index[c - c % 3 + (c + 1) % 3]
		if a == b || ({b, a} in twin) do continue
		next[a] = b
		chart_of[a] = r.face_chart[c / 3]
	}
	starts := make([dynamic]u32, context.temp_allocator)
	for v in next do append(&starts, v)
	slice.sort(starts[:])
	seen := make(map[u32]bool, context.temp_allocator)
	for s in starts {
		if s in seen do continue
		loop := make([dynamic][2]f64, context.temp_allocator)
		v := s
		for _ in 0 ..< len(next) + 1 {
			if v in seen do break
			seen[v] = true
			append(&loop, linalg.array_cast(r.uvs[v], f64))
			w, has := next[v]
			if !has do break
			v = w
		}
		n := len(loop)
		if n < 3 do continue
		// Arc length along the loop.
		acc := make([]f64, n + 1, context.temp_allocator)
		for i in 0 ..< n do acc[i + 1] = acc[i] + linalg.length(loop[(i + 1) % n] - loop[i])
		total := acc[n]
		if total <= 0 do continue
		at :: proc(loop: [][2]f64, acc: []f64, total, s_in: f64) -> [2]f64 {
			s := math.mod(s_in, total)
			if s < 0 do s += total
			// binary search for the segment
			lo, hi := 0, len(loop) - 1
			for lo < hi { mid := (lo + hi + 1) / 2; if acc[mid] <= s do lo = mid; else do hi = mid - 1 }
			seg := acc[lo + 1] - acc[lo]
			t := seg > 0 ? (s - acc[lo]) / seg : 0
			return loop[lo] + (loop[(lo + 1) % len(loop)] - loop[lo]) * t
		}
		win := CORNER_WINDOW * total
		turn := make([]f64, n, context.temp_allocator)
		for i in 0 ..< n {
			p := loop[i]
			d0 := linalg.normalize0(p - at(loop[:], acc, total, acc[i] - win))
			d1 := linalg.normalize0(at(loop[:], acc, total, acc[i] + win) - p)
			turn[i] = math.acos(clamp(linalg.dot(d0, d1), -1, 1)) * 180 / math.PI
		}
		ch := chart_of[s]
		// Peaks: the largest turn within the window around them.
		for i in 0 ..< n {
			if turn[i] < CORNER_MIN do continue
			peak := true
			for j in 0 ..< n do if j != i {
				d := abs(acc[j] - acc[i])
				d = min(d, total - d)
				if d <= win && (turn[j] > turn[i] || (turn[j] == turn[i] && j < i)) { peak = false; break }
			}
			if !peak do continue
			out[ch].corners += 1
			if turn[i] >= 60 && turn[i] <= 120 do out[ch].right += 1
		}
	}
	return out
}

debug_corners :: proc(m: Mesh, r: Unwrap_Result) {
	cc := chart_corners(r)
	if len(cc) == 0 do return
	area := make([]f64, len(cc), context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		a, b, c := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		area[r.face_chart[t]] += f64(linalg.length(linalg.cross(b - a, c - a))) / 2
	}
	sum, sum_r, over, over_r, worst: int
	tot, a_over: f64
	for x, i in cc {
		sum += x.corners; sum_r += x.right
		if x.corners > 8 { over += 1; a_over += area[i] }
		if x.right > 8 do over_r += 1
		worst = max(worst, x.corners)
		tot += area[i]
	}
	fmt.printfln("corners: %.1f per chart (%.1f near-right), worst %d; %d of %d charts over 8 corners (%.0f%% of the surface), %d over 8 near-right", f64(sum) / f64(len(cc)), f64(sum_r) / f64(len(cc)), worst, over, len(cc), 100 * a_over / max(tot, 1e-30), over_r)
}
