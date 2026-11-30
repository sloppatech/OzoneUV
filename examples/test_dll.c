/* test_dll.c - checks ozoneuv.dll against the command line.
 *
 * Reads an OBJ the way OzoneUV's own loader does (fan triangles, materials
 * numbered in order of first use, UVs/normals only when every corner has
 * them), unwraps it through the DLL, and compares the UV of every corner
 * with the OBJ the command line wrote for the same file and options:
 *
 *   OzoneUV.exe IN.obj cli.obj [options]
 *   test_dll.exe path\to\ozoneuv.dll IN.obj cli.obj "[options]"
 *
 * A fifth argument N cancels the unwrap N ms after the start.
 *
 * Build (Visual Studio prompt): cl /nologo /O2 /I include examples\test_dll.c
 * The DLL is loaded with LoadLibrary, so no import library is needed.
 */
#define _CRT_SECURE_NO_WARNINGS
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
#define OZONEUV_STATIC /* no dllimport: the procedures are looked up below */
#include "ozoneuv.h"

typedef struct { void* p; size_t n, cap, elem; } Vec;
static void* vpush(Vec* v, const void* x) {
    if (v->n == v->cap) { v->cap = v->cap ? 2 * v->cap : 1024; v->p = realloc(v->p, v->cap * v->elem); }
    memcpy((char*)v->p + v->n * v->elem, x, v->elem);
    return (char*)v->p + v->n++ * v->elem;
}
#define VEC(T) {0, 0, 0, sizeof(T)}
#define AT(v, T, i) (((T*)(v).p)[i])

static char* read_file(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    char* s = malloc(n + 1);
    fread(s, 1, n, f); s[n] = 0; fclose(f);
    return s;
}

/* "v/t/n" -> indices (0-based, -1 = absent). */
static void corner_ids(const char* tok, int nv, int nt, int nn, int* v, int* t, int* n) {
    int ids[3] = {0, 0, 0}, k = 0; const char* s = tok;
    *v = *t = *n = -1;
    while (k < 3) {
        if (*s && *s != '/') ids[k] = atoi(s);
        while (*s && *s != '/') s++;
        k++;
        if (*s != '/') break;
        s++;
    }
    int cnt[3] = {nv, nt, nn}; int* out[3] = {v, t, n};
    for (int i = 0; i < 3; i++) if (ids[i]) *out[i] = ids[i] > 0 ? ids[i] - 1 : cnt[i] + ids[i];
}

typedef struct {
    Vec pos, tex, nrm;            /* float x3, x2, x3 */
    Vec sizes, cv, ct, cn, mat;   /* int */
    Vec mat_names;                /* char* */
} Obj;

static int load_obj(const char* path, Obj* o) {
    char* text = read_file(path);
    if (!text) return 0;
    Obj z = {VEC(float[3]), VEC(float[2]), VEC(float[3]), VEC(int), VEC(int), VEC(int), VEC(int), VEC(int), VEC(char*)};
    *o = z;
    int current = -1;
    for (char* line = strtok(text, "\n"); line; line = strtok(NULL, "\n")) {
        while (*line == ' ' || *line == '\t') line++;
        size_t len = strlen(line);
        while (len && (line[len - 1] == '\r' || line[len - 1] == ' ')) line[--len] = 0;
        if (line[0] == 'v' && line[1] == ' ') { double d[3] = {0}; sscanf(line + 2, "%lf %lf %lf", &d[0], &d[1], &d[2]); float p[3] = {(float)d[0], (float)d[1], (float)d[2]}; vpush(&o->pos, p); }
        else if (line[0] == 'v' && line[1] == 't') { double d[2] = {0}; sscanf(line + 3, "%lf %lf", &d[0], &d[1]); float t[2] = {(float)d[0], (float)d[1]}; vpush(&o->tex, t); }
        else if (line[0] == 'v' && line[1] == 'n') { double d[3] = {0}; sscanf(line + 3, "%lf %lf %lf", &d[0], &d[1], &d[2]); float n[3] = {(float)d[0], (float)d[1], (float)d[2]}; vpush(&o->nrm, n); }
        else if (!strncmp(line, "usemtl", 6)) {
            char* name = line + 6; while (*name == ' ') name++;
            current = -1;
            for (size_t i = 0; i < o->mat_names.n; i++) if (!strcmp(AT(o->mat_names, char*, i), name)) current = (int)i;
            if (current < 0) { char* c = _strdup(name); current = (int)o->mat_names.n; vpush(&o->mat_names, &c); }
        }
        else if (line[0] == 'f' && line[1] == ' ') {
            int n = 0;
            char* save; char buf[4096]; strncpy(buf, line + 2, sizeof buf - 1); buf[sizeof buf - 1] = 0;
            for (char* tok = strtok_s(buf, " \t", &save); tok && n < 63; tok = strtok_s(NULL, " \t", &save), n++) {
                int v, t, nn;
                corner_ids(tok, (int)o->pos.n, (int)o->tex.n, (int)o->nrm.n, &v, &t, &nn);
                vpush(&o->cv, &v); vpush(&o->ct, &t); vpush(&o->cn, &nn);
            }
            vpush(&o->sizes, &n); vpush(&o->mat, &current);
        }
    }
    free(text);
    return 1;
}

typedef uint32_t (*Version_Fn)(void);
typedef int32_t (*Unwrap_Fn)(const OzoneUV_Mesh*, const char*, OzoneUV_Progress, void*, OzoneUV_Output*);

static ULONGLONG cancel_at; /* 0: never */
static int32_t progress(float f, void* user) {
    (void)user;
    fprintf(stderr, "\r%3.0f%%", f * 100);
    return cancel_at && GetTickCount64() >= cancel_at;
}

int main(int argc, char** argv) {
    if (argc < 4) { printf("test_dll DLL IN.obj CLI_OUT.obj [options]\n"); return 2; }
    HMODULE dll = LoadLibraryA(argv[1]);
    if (!dll) { printf("cannot load %s\n", argv[1]); return 1; }
    Version_Fn version = (Version_Fn)GetProcAddress(dll, "ozoneuv_api_version");
    Unwrap_Fn unwrap = (Unwrap_Fn)GetProcAddress(dll, "ozoneuv_unwrap");
    uint32_t ver = version();
    printf("API %u.%u (header %d.%d)\n", ver >> 16, ver & 0xffff, OZONEUV_API_VERSION_MAJOR, OZONEUV_API_VERSION_MINOR);
    if ((ver >> 16) != OZONEUV_API_VERSION_MAJOR) return 1;

    Obj in;
    if (!load_obj(argv[2], &in)) { printf("cannot read %s\n", argv[2]); return 1; }
    int nc = (int)in.cv.n, np = (int)in.sizes.n;
    int all_t = 1, all_n = 1;
    for (int c = 0; c < nc; c++) { if (AT(in.ct, int, c) < 0) all_t = 0; if (AT(in.cn, int, c) < 0) all_n = 0; }
    float* cuv = all_t ? malloc(sizeof(float) * 2 * nc) : NULL;
    float* cnr = all_n ? malloc(sizeof(float) * 3 * nc) : NULL;
    for (int c = 0; c < nc; c++) {
        if (cuv) memcpy(cuv + 2 * c, ((float(*)[2])in.tex.p)[AT(in.ct, int, c)], 8);
        if (cnr) memcpy(cnr + 3 * c, ((float(*)[3])in.nrm.p)[AT(in.cn, int, c)], 12);
    }
    OzoneUV_Mesh mesh = {0};
    mesh.struct_size = sizeof mesh;
    mesh.vertex_count = (int32_t)in.pos.n;
    mesh.polygon_count = np;
    mesh.corner_count = nc;
    mesh.positions = (const float*)in.pos.p;
    mesh.polygon_sizes = (const int32_t*)in.sizes.p;
    mesh.corner_vertices = (const int32_t*)in.cv.p;
    mesh.corner_uvs = cuv;
    mesh.corner_normals = cnr;
    mesh.polygon_materials = in.mat_names.n ? (const int32_t*)in.mat.p : NULL;

    float* uvs = malloc(sizeof(float) * 2 * nc);
    int32_t* charts = malloc(sizeof(int32_t) * np);
    uint8_t* seams = malloc(nc);
    char err[512] = "";
    OzoneUV_Output out = {0};
    out.struct_size = sizeof out;
    out.corner_uvs = uvs; out.polygon_charts = charts; out.corner_seams = seams;
    out.error_message = err; out.error_message_capacity = sizeof err;
    const char* options = argc > 4 ? argv[4] : "";
    ULONGLONG t_start = GetTickCount64();
    if (argc > 5) cancel_at = t_start + atoi(argv[5]); /* test: cancel after this many ms */
    int32_t code = unwrap(&mesh, options, progress, NULL, &out);
    fprintf(stderr, "\n");
    if (code == OZONEUV_CANCELLED) printf("cancelled: returned %llu ms after the start\n", GetTickCount64() - t_start);
    if (code) { printf("unwrap failed: %d %s\n", code, err); return 1; }
    printf("dll: %d polygons, %d corners: %d charts  seams %.3g  stretch %.3f, %.0f%% over 10%%, worst %.2f  packed %.0f%%  %.2fs\n",
           np, nc, out.chart_count, out.seam_length, out.stretch, out.distorted * 100, out.stretch_max, out.packed * 100, out.milliseconds / 1000);
    int flagged = 0;
    for (int c = 0; c < nc; c++) flagged += seams[c];
    printf("dll: %d seam edges, %d corners flagged\n", out.seam_edges, flagged);

    /* The command line's output: same polygons in the same order. */
    Obj cli;
    if (!load_obj(argv[3], &cli)) { printf("cannot read %s\n", argv[3]); return 1; }
    if ((int)cli.sizes.n != np || (int)cli.cv.n != nc) {
        printf("the command line's OBJ has %d polygons / %d corners (a polygon written as triangles?)\n", (int)cli.sizes.n, (int)cli.cv.n);
        return 1;
    }
    int differ = 0; double worst = 0;
    for (int c = 0; c < nc; c++) {
        float* t = ((float(*)[2])cli.tex.p)[AT(cli.ct, int, c)];
        double d = fmax(fabs(t[0] - uvs[2 * c]), fabs(t[1] - uvs[2 * c + 1]));
        if (d > worst) worst = d;
        if (d > 1e-6) differ++; /* the OBJ keeps 6 decimals */
    }
    for (int p = 0; p < np; p++) if (AT(cli.sizes, int, p) != AT(in.sizes, int, p)) differ++;
    printf("compared with the command line: %d of %d corners differ (worst %.2g)\n", differ, nc, worst);
    return differ ? 1 : 0;
}
