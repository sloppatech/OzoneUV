// ozone's FBX reader: a thin shim over ufbx (third_party/ufbx, MIT).
// It flattens a whole FBX scene into world-space triangle corners (position,
// normal, first UV set), Y up, so the Odin side only binds two plain
// functions instead of ufbx's large structs.

#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "../third_party/ufbx/ufbx.h"

typedef struct {
	float *positions;      // 3 floats per corner
	float *normals;        // 3 floats per corner (zero if the file has none)
	float *uvs;            // 2 floats per corner (if has_uvs)
	unsigned int *face_ids; // per triangle: the file's polygon it came from
	int *face_material;    // per triangle: index into the materials below (-1: none)
	unsigned int corners;  // multiple of 3
	unsigned int material_count;
	char **tex_file;       // per material: its base colour texture's file (resolved, as ufbx gives it), or NULL
	char **tex_relative;   // per material: the same as written in the file (relative), or NULL
	unsigned char **tex_data; // per material: the texture's bytes when embedded in the FBX, or NULL
	size_t *tex_size;
	int has_uvs;
	int has_normals;
	char error[512];
} ozone_fbx_mesh;

static int grow(ozone_fbx_mesh *out, size_t *cap, size_t need) {
	if (need <= *cap) return 1;
	size_t c = *cap ? *cap : 4096;
	while (c < need) c *= 2;
	float *p = (float *)realloc(out->positions, c * 3 * sizeof(float));
	if (!p) return 0;
	out->positions = p;
	float *n = (float *)realloc(out->normals, c * 3 * sizeof(float));
	if (!n) return 0;
	out->normals = n;
	float *u = (float *)realloc(out->uvs, c * 2 * sizeof(float));
	if (!u) return 0;
	out->uvs = u;
	unsigned int *fid = (unsigned int *)realloc(out->face_ids, (c / 3 + 1) * sizeof(unsigned int));
	if (!fid) return 0;
	out->face_ids = fid;
	int *fm = (int *)realloc(out->face_material, (c / 3 + 1) * sizeof(int));
	if (!fm) return 0;
	out->face_material = fm;
	*cap = c;
	return 1;
}

void ozone_fbx_free(ozone_fbx_mesh *m) {
	free(m->positions);
	free(m->normals);
	free(m->uvs);
	free(m->face_ids);
	free(m->face_material);
	for (unsigned int i = 0; i < m->material_count; i++) {
		if (m->tex_file) free(m->tex_file[i]);
		if (m->tex_relative) free(m->tex_relative[i]);
		if (m->tex_data) free(m->tex_data[i]);
	}
	free(m->tex_file); free(m->tex_relative); free(m->tex_data); free(m->tex_size);
	m->tex_file = m->tex_relative = NULL;
	m->tex_data = NULL;
	m->tex_size = NULL;
	m->material_count = 0;
	m->positions = m->normals = m->uvs = NULL;
	m->face_ids = NULL;
	m->face_material = NULL;
	m->corners = 0;
}

static char *copy_string(ufbx_string s) {
	if (s.length == 0) return NULL;
	char *c = (char *)malloc(s.length + 1);
	if (!c) return NULL;
	memcpy(c, s.data, s.length);
	c[s.length] = 0;
	return c;
}

// The material's base colour texture: PBR base colour, else the classic
// diffuse colour; a layered texture's first file.
static ufbx_texture *base_texture(ufbx_material *mat) {
	ufbx_texture *t = mat->pbr.base_color.texture;
	if (!t) t = mat->fbx.diffuse_color.texture;
	if (t && t->type != UFBX_TEXTURE_FILE && t->file_textures.count > 0) t = t->file_textures.data[0];
	return t;
}

// Returns 1 on success; on failure 0 with a message in out->error.
int ozone_fbx_load(const char *path, ozone_fbx_mesh *out) {
	memset(out, 0, sizeof(*out));
	ufbx_load_opts opts = { 0 };
	opts.target_axes = ufbx_axes_right_handed_y_up;
	opts.generate_missing_normals = true;
	ufbx_error error;
	ufbx_scene *scene = ufbx_load_file(path, &opts, &error);
	if (!scene) {
		ufbx_format_error(out->error, sizeof(out->error), &error);
		return 0;
	}
	// Materials: their base colour textures (file names, or embedded bytes).
	out->material_count = (unsigned int)scene->materials.count;
	if (out->material_count > 0) {
		out->tex_file = (char **)calloc(out->material_count, sizeof(char *));
		out->tex_relative = (char **)calloc(out->material_count, sizeof(char *));
		out->tex_data = (unsigned char **)calloc(out->material_count, sizeof(unsigned char *));
		out->tex_size = (size_t *)calloc(out->material_count, sizeof(size_t));
		if (!out->tex_file || !out->tex_relative || !out->tex_data || !out->tex_size) { strcpy(out->error, "out of memory"); ufbx_free_scene(scene); ozone_fbx_free(out); return 0; }
		// A scene with exactly one texture file that no material's colour uses
		// (exporters sometimes leave it unconnected): it is the colour texture.
		ufbx_texture *only = NULL;
		size_t files = 0;
		for (size_t i = 0; i < scene->textures.count; i++) {
			ufbx_texture *t = scene->textures.data[i];
			if (t->type == UFBX_TEXTURE_FILE && (t->filename.length > 0 || t->content.size > 0)) { only = t; files++; }
		}
		if (files != 1) only = NULL;
		for (size_t i = 0; i < scene->materials.count; i++) {
			ufbx_texture *t = base_texture(scene->materials.data[i]);
			if (!t) t = only;
			if (!t) continue;
			out->tex_file[i] = copy_string(t->filename);
			out->tex_relative[i] = copy_string(t->relative_filename);
			if (t->content.size > 0) {
				out->tex_data[i] = (unsigned char *)malloc(t->content.size);
				if (out->tex_data[i]) { memcpy(out->tex_data[i], t->content.data, t->content.size); out->tex_size[i] = t->content.size; }
			}
		}
	}
	size_t cap = 0, count = 0;
	unsigned int polygon = 0; // across all meshes
	int any_uv = 0, all_uv = 1;
	uint32_t *tri = NULL;
	size_t tri_cap = 0;
	for (size_t ni = 0; ni < scene->nodes.count; ni++) {
		ufbx_node *node = scene->nodes.data[ni];
		ufbx_mesh *mesh = node->mesh;
		if (!mesh || mesh->num_faces == 0) continue;
		ufbx_matrix world = node->geometry_to_world;
		ufbx_matrix normal_m = ufbx_matrix_for_normals(&world);
		int flip = ufbx_matrix_determinant(&world) < 0; // mirrored: winding reverses
		int has_uv = mesh->vertex_uv.exists;
		if (has_uv) any_uv = 1; else all_uv = 0;
		size_t need_tri = mesh->max_face_triangles * 3;
		if (need_tri > tri_cap) {
			uint32_t *t = (uint32_t *)realloc(tri, need_tri * sizeof(uint32_t));
			if (!t) { strcpy(out->error, "out of memory"); goto fail; }
			tri = t;
			tri_cap = need_tri;
		}
		for (size_t fi = 0; fi < mesh->num_faces; fi++) {
			uint32_t n_tri = ufbx_triangulate_face(tri, tri_cap, mesh, mesh->faces.data[fi]);
			if (!grow(out, &cap, count + n_tri * 3)) { strcpy(out->error, "out of memory"); goto fail; }
			int mat = -1;
			if (mesh->face_material.count > fi) {
				uint32_t mi = mesh->face_material.data[fi];
				// The node's own materials when it has them (instances may differ), else the mesh's.
				ufbx_material *mm = mi < node->materials.count ? node->materials.data[mi] : mi < mesh->materials.count ? mesh->materials.data[mi] : NULL;
				if (mm) mat = (int)mm->typed_id;
			} else if (mesh->materials.count > 0 && mesh->materials.data[0]) mat = (int)mesh->materials.data[0]->typed_id;
			for (uint32_t t = 0; t < n_tri; t++) {
				out->face_ids[count / 3] = polygon;
				out->face_material[count / 3] = mat;
				for (int k = 0; k < 3; k++) {
					uint32_t ix = tri[3 * t + (flip ? (3 - k) % 3 : k)];
					ufbx_vec3 p = ufbx_transform_position(&world, ufbx_get_vertex_vec3(&mesh->vertex_position, ix));
					ufbx_vec3 n = { 0, 0, 0 };
					if (mesh->vertex_normal.exists) {
						n = ufbx_transform_direction(&normal_m, ufbx_get_vertex_vec3(&mesh->vertex_normal, ix));
						double len = sqrt(n.x * n.x + n.y * n.y + n.z * n.z);
						if (len > 0) { n.x /= len; n.y /= len; n.z /= len; }
					}
					ufbx_vec2 uv = { 0, 0 };
					if (has_uv) uv = ufbx_get_vertex_vec2(&mesh->vertex_uv, ix);
					out->positions[3 * count] = (float)p.x;
					out->positions[3 * count + 1] = (float)p.y;
					out->positions[3 * count + 2] = (float)p.z;
					out->normals[3 * count] = (float)n.x;
					out->normals[3 * count + 1] = (float)n.y;
					out->normals[3 * count + 2] = (float)n.z;
					out->uvs[2 * count] = (float)uv.x;
					out->uvs[2 * count + 1] = (float)uv.y;
					count++;
				}
			}
			polygon++;
		}
	}
	free(tri);
	ufbx_free_scene(scene);
	out->corners = (unsigned int)count;
	out->has_uvs = any_uv && all_uv;
	out->has_normals = 1; // ufbx generates missing ones
	if (count == 0) strcpy(out->error, "no meshes in the file");
	return count > 0;
fail:
	free(tri);
	ufbx_free_scene(scene);
	ozone_fbx_free(out);
	return 0;
}
