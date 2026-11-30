/* ozoneuv.h - the C interface of ozoneuv.dll (OzoneUV's UV unwrapper).
 *
 * The host passes its mesh in its own shape (positions, polygon sizes,
 * corner vertex indices) and gets one UV per corner back, in exactly its
 * corner order. Triangulation and welding happen inside. The caller
 * allocates every buffer; the DLL never allocates anything the caller has
 * to free. Calls are serialised inside the DLL (one unwrap at a time).
 *
 * See docs/dll.md for the details and the compatibility rules.
 */
#ifndef OZONEUV_H
#define OZONEUV_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && !defined(OZONEUV_STATIC)
#  define OZONEUV_API __declspec(dllimport)
#else
#  define OZONEUV_API
#endif

/* Compatible when the DLL's major equals OZONEUV_API_VERSION_MAJOR and its
 * minor is at least OZONEUV_API_VERSION_MINOR (check ozoneuv_api_version()). */
#define OZONEUV_API_VERSION_MAJOR 1
#define OZONEUV_API_VERSION_MINOR 0
#define OZONEUV_API_VERSION ((OZONEUV_API_VERSION_MAJOR << 16) | OZONEUV_API_VERSION_MINOR)

/* Return codes of ozoneuv_unwrap. */
#define OZONEUV_OK           0
#define OZONEUV_BAD_ARGUMENT 1 /* invalid mesh or output description */
#define OZONEUV_BAD_OPTIONS  2 /* unknown option or bad value in the option string */
#define OZONEUV_CANCELLED    3 /* the progress callback returned nonzero */
#define OZONEUV_FAILED       4 /* the unwrap itself failed */

/* corner_edge_flags: for the edge from a corner to the next corner of its polygon. */
#define OZONEUV_EDGE_SEAM 1 /* the host's seam (e.g. Blender "Mark Seam"): always cut */
#define OZONEUV_EDGE_HARD 2 /* hard / sharp edge: cut when the options include --hard-edges */

/* polygon_flags */
#define OZONEUV_POLY_KEEP 1 /* no seam through or around this polygon */

typedef struct OzoneUV_Mesh {
    uint32_t struct_size;            /* sizeof(OzoneUV_Mesh) */
    int32_t  vertex_count;
    int32_t  polygon_count;
    int32_t  corner_count;           /* sum of polygon_sizes */
    const float*   positions;        /* 3 * vertex_count */
    const int32_t* polygon_sizes;    /* polygon_count, each >= 3; a polygon's corners are consecutive */
    const int32_t* corner_vertices;  /* corner_count, each in 0 .. vertex_count-1 */
    /* Optional: NULL when absent. */
    const float*   corner_uvs;        /* 2 * corner_count: existing UVs (used by --file-seams, --parts) */
    const float*   corner_normals;    /* 3 * corner_count: split normals (used by --hard-edges) */
    const uint8_t* corner_edge_flags; /* corner_count: OZONEUV_EDGE_* */
    const uint8_t* polygon_flags;     /* polygon_count: OZONEUV_POLY_* */
    const int32_t* polygon_materials; /* polygon_count: material id (part borders with --parts) */
    const int32_t* polygon_objects;   /* polygon_count: object id; vertices of different objects never weld */
} OzoneUV_Mesh;

typedef struct OzoneUV_Output {
    uint32_t struct_size;            /* sizeof(OzoneUV_Output) */
    int32_t  error_message_capacity; /* bytes at error_message */
    float*   corner_uvs;             /* required: 2 * corner_count, u v per corner, v up */
    int32_t* polygon_charts;         /* optional: polygon_count, chart of each polygon */
    uint8_t* corner_seams;           /* optional: corner_count, 1 if the edge from the corner is a seam */
    char*    error_message;          /* optional: why the call failed, NUL-terminated */
    /* Filled by the call. */
    int32_t  chart_count;
    int32_t  seam_edges;             /* edges cut */
    float    seam_length;            /* in model units */
    float    stretch;                /* area-weighted L2 stretch, 1 = none */
    float    stretch_max;            /* worst triangle */
    float    distorted;              /* share of the surface more than 10% off */
    float    packed;                 /* share of the square covered by charts */
    double   milliseconds;
} OzoneUV_Output;

/* Called on the calling thread about every 20 ms with 0..1. Return nonzero
 * to cancel: the unwrap stops at its next check (coarse) and the call
 * returns OZONEUV_CANCELLED. */
typedef int32_t (*OzoneUV_Progress)(float fraction, void* user);

/* (major << 16) | minor of the DLL. */
OZONEUV_API uint32_t ozoneuv_api_version(void);

/* options: the command line's unwrap options, e.g. "--quality 0.6 --stack"
 * (NULL or "" = defaults; see ozoneuv_options_help). progress may be NULL. */
OZONEUV_API int32_t ozoneuv_unwrap(const OzoneUV_Mesh* mesh, const char* options,
                                   OzoneUV_Progress progress, void* user, OzoneUV_Output* out);

/* Static text; never free it. */
OZONEUV_API const char* ozoneuv_error_string(int32_t code);
OZONEUV_API const char* ozoneuv_options_help(void);

#ifdef __cplusplus
}
#endif

#endif /* OZONEUV_H */
