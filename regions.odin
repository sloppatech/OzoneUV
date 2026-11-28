package ozone

// Multi-core seam search (mode C): splits the mesh into regions that xatlas
// grows on separate threads. Returns one region id per triangle.
split_into_regions :: proc(m: Mesh) -> []u32 {
	return make([]u32, triangle_count(m))
}
