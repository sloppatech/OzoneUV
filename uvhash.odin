package ozone

// --uv-hash: SHA-256 fingerprints of an unwrap, to check that two builds or
// machines (Windows / Linux, GPU on / off) give bit-identical results without
// comparing files (tools/determinism.ps1, tools/determinism.sh):
//   uvs      the UV coordinates' raw float bits, in order
//   index    the UV index of every triangle corner
//   charts   the chart of every triangle
//   all      the three together
// Charts equal but UVs not: the same seams, the packing or flattening differs
// in its floats. Values are hashed little endian, the same on every platform.

import "core:crypto/hash"
import "core:fmt"
import "core:strings"

@(private = "file")
hex :: proc(b: []u8) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for x in b do fmt.sbprintf(&sb, "%02x", x)
	return strings.to_string(sb)
}

@(private = "file")
le_bytes_u32 :: proc(out: ^[dynamic]u8, v: u32) { append(out, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)) }

uv_hash_lines :: proc(r: Unwrap_Result) -> string {
	uvs := make([dynamic]u8, 0, 8 * len(r.uvs), context.temp_allocator)
	for uv in r.uvs { le_bytes_u32(&uvs, transmute(u32)uv.x); le_bytes_u32(&uvs, transmute(u32)uv.y) }
	idx := make([dynamic]u8, 0, 4 * len(r.uv_index), context.temp_allocator)
	for i in r.uv_index do le_bytes_u32(&idx, i)
	ch := make([dynamic]u8, 0, 4 * len(r.face_chart), context.temp_allocator)
	for c in r.face_chart do le_bytes_u32(&ch, u32(c))
	all := make([dynamic]u8, 0, len(uvs) + len(idx) + len(ch), context.temp_allocator)
	append(&all, ..uvs[:]); append(&all, ..idx[:]); append(&all, ..ch[:])
	h :: proc(b: []u8) -> string { return hex(hash.hash_bytes(.SHA256, b, context.temp_allocator)) }
	return fmt.tprintf("uv-hash uvs %s\nuv-hash index %s\nuv-hash charts %s\nuv-hash all %s", h(uvs[:]), h(idx[:]), h(ch[:]), h(all[:]))
}
