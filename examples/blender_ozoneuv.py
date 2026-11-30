# blender_ozoneuv.py - unwraps the active mesh object with ozoneuv.dll.
# Run it from Blender's Text Editor (Object Mode). Edges marked as seams
# (Mark Seam) are kept as seams; the result goes into the UV layer "OzoneUV".
# Not tested inside Blender by OzoneUV's tests (see docs/dll.md).
import ctypes, os
import bpy
import numpy as np

DLL = os.environ.get("OZONEUV_DLL", r"C:\path\to\ozoneuv.dll")  # change or set OZONEUV_DLL
OPTIONS = b"--up z"  # the command line's options; Blender's up axis is Z

P = ctypes.POINTER
class Mesh(ctypes.Structure):
    _fields_ = [("struct_size", ctypes.c_uint32), ("vertex_count", ctypes.c_int32),
                ("polygon_count", ctypes.c_int32), ("corner_count", ctypes.c_int32),
                ("positions", P(ctypes.c_float)), ("polygon_sizes", P(ctypes.c_int32)),
                ("corner_vertices", P(ctypes.c_int32)), ("corner_uvs", P(ctypes.c_float)),
                ("corner_normals", P(ctypes.c_float)), ("corner_edge_flags", P(ctypes.c_uint8)),
                ("polygon_flags", P(ctypes.c_uint8)), ("polygon_materials", P(ctypes.c_int32)),
                ("polygon_objects", P(ctypes.c_int32))]
class Output(ctypes.Structure):
    _fields_ = [("struct_size", ctypes.c_uint32), ("error_message_capacity", ctypes.c_int32),
                ("corner_uvs", P(ctypes.c_float)), ("polygon_charts", P(ctypes.c_int32)),
                ("corner_seams", P(ctypes.c_uint8)), ("error_message", ctypes.c_char_p),
                ("chart_count", ctypes.c_int32), ("seam_edges", ctypes.c_int32),
                ("seam_length", ctypes.c_float), ("stretch", ctypes.c_float),
                ("stretch_max", ctypes.c_float), ("distorted", ctypes.c_float),
                ("packed", ctypes.c_float), ("milliseconds", ctypes.c_double)]
PROGRESS = ctypes.CFUNCTYPE(ctypes.c_int32, ctypes.c_float, ctypes.c_void_p)

def ptr(a, t): return a.ctypes.data_as(P(t))

lib = ctypes.CDLL(DLL)
lib.ozoneuv_api_version.restype = ctypes.c_uint32
lib.ozoneuv_unwrap.argtypes = [P(Mesh), ctypes.c_char_p, PROGRESS, ctypes.c_void_p, P(Output)]
assert lib.ozoneuv_api_version() >> 16 == 1, "ozoneuv.dll has another major API version"

me = bpy.context.active_object.data
nv, npoly, nc = len(me.vertices), len(me.polygons), len(me.loops)
pos = np.empty(3 * nv, np.float32); me.vertices.foreach_get("co", pos)
sizes = np.empty(npoly, np.int32); me.polygons.foreach_get("loop_total", sizes)
corners = np.empty(nc, np.int32); me.loops.foreach_get("vertex_index", corners)
loop_edge = np.empty(nc, np.int32); me.loops.foreach_get("edge_index", loop_edge)
seam = np.zeros(len(me.edges), bool); me.edges.foreach_get("use_seam", seam)
flags = np.where(seam[loop_edge], 1, 0).astype(np.uint8)  # OZONEUV_EDGE_SEAM
# Blender loops are in polygon order already (loop_start ascending).

uvs = np.empty(2 * nc, np.float32)
err = ctypes.create_string_buffer(512)
m = Mesh(ctypes.sizeof(Mesh), nv, npoly, nc, ptr(pos, ctypes.c_float), ptr(sizes, ctypes.c_int32),
         ptr(corners, ctypes.c_int32), None, None, ptr(flags, ctypes.c_uint8), None, None, None)
out = Output(struct_size=ctypes.sizeof(Output), error_message_capacity=512,
             corner_uvs=ptr(uvs, ctypes.c_float), error_message=ctypes.cast(err, ctypes.c_char_p))
progress = PROGRESS(lambda f, user: (print(f"OzoneUV {f * 100:.0f}%"), 0)[1])
code = lib.ozoneuv_unwrap(ctypes.byref(m), OPTIONS, progress, None, ctypes.byref(out))
if code != 0:
    raise RuntimeError(f"OzoneUV failed ({code}): {err.value.decode()}")
layer = me.uv_layers.get("OzoneUV") or me.uv_layers.new(name="OzoneUV")
layer.data.foreach_set("uv", uvs)
print(f"OzoneUV: {out.chart_count} charts, stretch {out.stretch:.3f}, packed {out.packed * 100:.0f}%")
