/* minimal.c - unwraps a cube with ozoneuv.dll and prints its UVs.
 *
 *   cl /nologo /I include examples\minimal.c out\ozoneuv.lib
 *   minimal.exe            (with ozoneuv.dll next to it or on PATH)
 */
#include <stdio.h>
#include "ozoneuv.h"

static int32_t on_progress(float fraction, void* user) {
    (void)user;
    printf("\r%3.0f%%", fraction * 100);
    return 0; /* nonzero would cancel */
}

int main(void) {
    /* A cube: 8 vertices, 6 quads. */
    const float positions[8 * 3] = {
        0,0,0, 1,0,0, 1,1,0, 0,1,0,  0,0,1, 1,0,1, 1,1,1, 0,1,1,
    };
    const int32_t sizes[6] = {4, 4, 4, 4, 4, 4};
    const int32_t corners[24] = {
        0,3,2,1,  4,5,6,7,  0,1,5,4,  1,2,6,5,  2,3,7,6,  3,0,4,7,
    };
    float uvs[24 * 2];
    int32_t charts[6];
    char error[256] = "";

    if ((ozoneuv_api_version() >> 16) != OZONEUV_API_VERSION_MAJOR ||
        (ozoneuv_api_version() & 0xffff) < OZONEUV_API_VERSION_MINOR) {
        printf("ozoneuv.dll has API %u.%u, this program needs %d.%d\n",
               ozoneuv_api_version() >> 16, ozoneuv_api_version() & 0xffff,
               OZONEUV_API_VERSION_MAJOR, OZONEUV_API_VERSION_MINOR);
        return 1;
    }

    OzoneUV_Mesh mesh = {0};
    mesh.struct_size = sizeof mesh;
    mesh.vertex_count = 8;
    mesh.polygon_count = 6;
    mesh.corner_count = 24;
    mesh.positions = positions;
    mesh.polygon_sizes = sizes;
    mesh.corner_vertices = corners;

    OzoneUV_Output out = {0};
    out.struct_size = sizeof out;
    out.corner_uvs = uvs;
    out.polygon_charts = charts;
    out.error_message = error;
    out.error_message_capacity = sizeof error;

    int32_t code = ozoneuv_unwrap(&mesh, "--res 1024 --padding 8", on_progress, NULL, &out);
    printf("\n");
    if (code != OZONEUV_OK) {
        printf("unwrap failed: %s (%s)\n", ozoneuv_error_string(code), error);
        return 1;
    }
    printf("%d charts, seams %.3g, stretch %.3f, packed %.0f%%, %.0f ms\n",
           out.chart_count, out.seam_length, out.stretch, out.packed * 100, out.milliseconds);
    for (int p = 0, c = 0; p < 6; p++) {
        printf("polygon %d (chart %d):", p, charts[p]);
        for (int k = 0; k < sizes[p]; k++, c++) printf(" (%.3f %.3f)", uvs[2 * c], uvs[2 * c + 1]);
        printf("\n");
    }
    return 0;
}
