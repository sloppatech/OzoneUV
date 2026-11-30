#+build !windows
package ozone

// No GPU path outside Windows (gpu.odin uses Direct3D 11): the CPU does it all, with the same result.

GPU_RASTER_MIN :: 2048

gpu_status :: proc() -> (used: bool, what: string) { return false, "only on Windows (Direct3D 11)" }
gpu_raster_calls :: proc() -> int { return 0 }
gpu_raster :: proc(verts: [][2]i32, tris: [][3]i32, w, h: i32, bits: []u64, words: i32) -> bool { return false }
gpu_wait_ns, gpu_work_ns: i64
gpu_off_for_test: bool
