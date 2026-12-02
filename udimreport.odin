package ozone

// The UDIM report: a JSON file next to the saved model (<model>.udim.json)
// for pipelines that validate publishes and manage textures: which tiles the
// asset uses, whether their numbering has gaps, the texel density, the file
// name patterns with the <UDIM> token, and which tile each chart lies in.
// Written when the result uses UDIM tiles or a fixed density. docs/density.md.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Whether Save writes a report for this result.
udim_report_wanted :: proc(r: Unwrap_Result, params: Unwrap_Params) -> bool {
	return r.tiles > 1 || params.density > 0 || params.material_squares == .Udim
}

// The report's path for a saved model: <model without extension>.udim.json.
udim_report_path :: proc(model_path: string) -> string {
	return strings.concatenate({strings.trim_suffix(model_path, filepath.ext(model_path)), ".udim.json"}, context.temp_allocator)
}

// Tiles missing for gapless numbering: in every row in use, the tiles from
// column 0 up to the row's last one; every row from 0 up to the last one.
udim_gaps :: proc(used: [][2]int, allocator := context.temp_allocator) -> []int {
	have: [10][10]bool
	last_row := 0
	row_end: [10]int
	for &e in row_end do e = -1
	for t in used {
		have[t.y][t.x] = true
		last_row = max(last_row, t.y)
		row_end[t.y] = max(row_end[t.y], t.x)
	}
	out := make([dynamic]int, allocator)
	for row in 0 ..= last_row {
		end := max(row_end[row], 0) // an empty row misses at least its first tile
		for col in 0 ..= end do if !have[row][col] do append(&out, tile_udim({col, row}))
	}
	return out[:]
}

@(private = "file")
json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for c in s {
		switch c {
		case '"': strings.write_string(b, "\\\"")
		case '\\': strings.write_string(b, "\\\\")
		case '\n': strings.write_string(b, "\\n")
		case '\t': strings.write_string(b, "\\t")
		case:
			if c < 0x20 do fmt.sbprintf(b, "\\u%04x", int(c))
			else do strings.write_rune(b, c)
		}
	}
	strings.write_byte(b, '"')
}

// The report's text. layout: the layout PNG's path as saved ("" = none).
udim_report_json :: proc(r: ^Unwrap_Result, params: Unwrap_Params, source, model, layout: string) -> string {
	of_chart, used := chart_tiles(r)
	gaps := udim_gaps(used)
	faces := make([]int, len(of_chart), context.temp_allocator)
	for c in r.face_chart do if c >= 0 && int(c) < len(faces) do faces[c] += 1
	per_tile := make(map[int]int, 16, context.temp_allocator)
	for t, i in of_chart do if faces[i] > 0 do per_tile[tile_udim(t)] += 1
	cols, rows := 1, 1
	for t in used { cols = max(cols, t.x + 1); rows = max(rows, t.y + 1) }

	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{\n  \"generator\": \"OzoneUV\",\n  \"source\": ")
	json_string(&b, filepath.base(source))
	strings.write_string(&b, ",\n  \"asset\": ")
	json_string(&b, filepath.base(model))
	fmt.sbprintf(&b, ",\n  \"resolution\": %d,\n  \"padding_px\": %d", params.resolution, params.padding)
	fmt.sbprintf(&b, ",\n  \"texel_density_px_per_unit\": %.6g", r.texel_density)
	fmt.sbprintf(&b, ",\n  \"texel_density_px_per_cm_if_metres\": %.6g", r.texel_density / 100)
	fmt.sbprintf(&b, ",\n  \"density_fixed\": %v", params.density > 0)
	if r.density_lowered > 0 do fmt.sbprintf(&b, ",\n  \"density_requested_px_per_unit\": %.6g", r.density_lowered)
	fmt.sbprintf(&b, ",\n  \"charts_shrunk\": %d", r.shrunk)
	strings.write_string(&b, ",\n  \"tiles\": [")
	for t, i in used { if i > 0 do strings.write_string(&b, ", "); fmt.sbprintf(&b, "%d", tile_udim(t)) }
	fmt.sbprintf(&b, "],\n  \"tile_count\": %d,\n  \"tile_range\": \"%d-%d\",\n  \"tile_columns\": %d,\n  \"tile_rows\": %d", len(used), tile_udim(used[0]), tile_udim(used[len(used) - 1]), cols, rows)
	fmt.sbprintf(&b, ",\n  \"gapless\": %v,\n  \"missing_tiles\": [", len(gaps) == 0)
	for g, i in gaps { if i > 0 do strings.write_string(&b, ", "); fmt.sbprintf(&b, "%d", g) }
	strings.write_string(&b, "],\n  \"texture_pattern\": ")
	stem := filepath.stem(model)
	json_string(&b, strings.concatenate({stem, ".<UDIM>.<ext>"}, context.temp_allocator))
	if layout != "" {
		strings.write_string(&b, ",\n  \"layout_pattern\": ")
		lstem := filepath.stem(layout)
		json_string(&b, len(used) > 1 ? strings.concatenate({lstem, ".<UDIM>", filepath.ext(layout)}, context.temp_allocator) : filepath.base(layout))
	}
	strings.write_string(&b, ",\n  \"charts_per_tile\": {")
	for t, i in used { if i > 0 do strings.write_string(&b, ", "); fmt.sbprintf(&b, "\"%d\": %d", tile_udim(t), per_tile[tile_udim(t)]) }
	strings.write_string(&b, "},\n  \"charts\": [")
	first := true
	for t, i in of_chart {
		if faces[i] == 0 do continue
		strings.write_string(&b, first ? "\n    " : ",\n    ")
		first = false
		fmt.sbprintf(&b, "{{\"chart\": %d, \"tile\": %d, \"triangles\": %d}}", i, tile_udim(t), faces[i])
	}
	strings.write_string(&b, "\n  ]\n}\n")
	return strings.to_string(b)
}

// Writes the report next to `model`. Returns its path ("" on failure).
write_udim_report :: proc(r: ^Unwrap_Result, params: Unwrap_Params, source, model, layout: string) -> string {
	path := udim_report_path(model)
	text := udim_report_json(r, params, source, model, layout)
	if os.write_entire_file(path, transmute([]u8)text) != nil do return ""
	return path
}

udim_report_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("UDIM report")
	g1 := udim_gaps({{0, 0}, {1, 0}, {2, 0}})
	g2 := udim_gaps({{0, 0}, {2, 0}, {0, 2}})
	check(failures, len(g1) == 0 && len(g2) == 2 && g2[0] == 1002 && g2[1] == 1011, "gaps: 1001-1003 none (%v); 1001, 1003, 1021 miss 1002 and the empty row's 1011 (%v)", g1, g2)
	// Two one-triangle charts in 1001 and 1002.
	r: Unwrap_Result
	r.uvs = {{0.1, 0.1}, {0.5, 0.1}, {0.1, 0.5}, {1.1, 0.1}, {1.5, 0.1}, {1.1, 0.5}}
	r.uv_index = {0, 1, 2, 3, 4, 5}
	r.face_chart = {0, 1}
	r.texel_density = 512
	p := DEFAULT_UNWRAP
	p.density = 512
	j := udim_report_json(&r, p, "a.obj", "a_uv.glb", "a_uv_layout.png")
	ok := strings.contains(j, "\"tiles\": [1001, 1002]") && strings.contains(j, "\"gapless\": true") && strings.contains(j, "\"a_uv.<UDIM>.<ext>\"") &&
		strings.contains(j, "\"a_uv_layout.<UDIM>.png\"") && strings.contains(j, "{\"chart\": 1, \"tile\": 1002, \"triangles\": 1}")
	check(failures, ok, "the report lists tiles, gaps, patterns and each chart's tile")
}
