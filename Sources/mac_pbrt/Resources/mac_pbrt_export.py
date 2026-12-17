import bpy
import bmesh
import sys
import os
import argparse
import math
import mathutils

RENDERABLE_MESH_TYPES = {'MESH', 'CURVE', 'FONT', 'SURFACE', 'META'}

# Material name -> name of the float texture that carries its cutout alpha.
MATERIAL_ALPHA_TEXTURES = {}

def get_args():
    # Blender allows passing args after --
    argv = sys.argv
    if "--" in argv:
        argv = argv[argv.index("--") + 1:]
    else:
        argv = []
    
    parser = argparse.ArgumentParser()
    parser.add_argument("--outdir", required=True, help="Output directory")
    return parser.parse_args(argv)

def write_transform(out, matrix):
    # Blender matrix to PBRT (Column-major string)
    out.write('Transform [ ')
    for col in range(4):
        for row in range(4):
            out.write(f"{matrix[row][col]:.6f} ")
    out.write(']\n')


def pbrt_point(matrix, point):
    p = matrix @ point
    return (p.x, p.y, p.z)


def light_exposure_scale(light):
    return math.pow(2.0, float(getattr(light, "exposure", 0.0)))


def light_rgb(light):
    color = light.color.copy()
    if getattr(light, "use_temperature", False):
        color.r *= light.temperature_color.r
        color.g *= light.temperature_color.g
        color.b *= light.temperature_color.b
    return (color.r, color.g, color.b)

def get_loop_normal(mesh, loop_idx):
    """Get per-loop normal, compatible with Blender 3.x through 5.x."""
    # Blender 4.1+: use corner_normals (auto-computed, replaces calc_normals_split)
    if hasattr(mesh, 'corner_normals') and len(mesh.corner_normals) > 0:
        cn = mesh.corner_normals[loop_idx]
        return (cn.vector[0], cn.vector[1], cn.vector[2])
    # Blender 3.x / 4.0: use loop normals after calc_normals_split()
    if hasattr(mesh.loops[loop_idx], 'normal'):
        n = mesh.loops[loop_idx].normal
        return (n[0], n[1], n[2])
    # Final fallback: vertex normal
    vert_idx = mesh.loops[loop_idx].vertex_index
    n = mesh.vertices[vert_idx].normal
    return (n.x, n.y, n.z)


def export_mesh_split_by_material(obj, depsgraph, outdir):
    """Export an object's mesh split by material index.

    Returns a dict: { material_index: ply_filename }.
    Each material slot's faces are written to a separate PLY file.
    """
    eval_obj = obj.evaluated_get(depsgraph)
    mesh = eval_obj.to_mesh()
    if mesh is None:
        return {}

    safe_name = "".join([c if c.isalnum() else "_" for c in obj.name])

    mesh.calc_loop_triangles()
    triangles = mesh.loop_triangles
    vertices = mesh.vertices

    has_uv = len(mesh.uv_layers) > 0
    uv_layer = mesh.uv_layers.active.data if has_uv else None

    # For Blender < 4.1, call calc_normals_split() to populate per-loop normals.
    if hasattr(mesh, 'calc_normals_split'):
        mesh.calc_normals_split()

    # Group triangles by material_index
    mat_tris = {}  # material_index → [tri, ...]
    for tri in triangles:
        mat_tris.setdefault(tri.material_index, []).append(tri)

    result = {}  # material_index → ply_filename

    for mat_idx, tris in mat_tris.items():
        if len(obj.material_slots) > 1:
            filename = f"{safe_name}_mat{mat_idx}.ply"
        else:
            filename = f"{safe_name}.ply"
        filepath = os.path.join(outdir, filename)

        out_positions = []
        out_normals = []
        out_uvs = []
        out_indices = []
        unique_map = {}

        for tri in tris:
            for i in range(3):
                vert_idx = tri.vertices[i]
                loop_idx = tri.loops[i]
                pos = vertices[vert_idx].co
                n = get_loop_normal(mesh, loop_idx)

                if has_uv:
                    uv = uv_layer[loop_idx].uv
                    uv_key = (round(uv[0], 6), round(uv[1], 6))
                else:
                    uv = (0.0, 0.0)
                    uv_key = (0.0, 0.0)

                n_key = (round(n[0], 5), round(n[1], 5), round(n[2], 5))
                key = (vert_idx, n_key, uv_key)

                if key not in unique_map:
                    unique_map[key] = len(out_positions)
                    out_positions.append(pos)
                    out_normals.append(n)
                    if has_uv:
                        out_uvs.append(uv)

                out_indices.append(unique_map[key])

        num_verts = len(out_positions)
        num_tris = len(out_indices) // 3
        if num_tris == 0:
            continue

        with open(filepath, 'w') as f:
            f.write("ply\n")
            f.write("format ascii 1.0\n")
            f.write(f"element vertex {num_verts}\n")
            f.write("property float x\n")
            f.write("property float y\n")
            f.write("property float z\n")
            f.write("property float nx\n")
            f.write("property float ny\n")
            f.write("property float nz\n")
            if has_uv:
                f.write("property float s\n")
                f.write("property float t\n")
            f.write(f"element face {num_tris}\n")
            f.write("property list uchar int vertex_indices\n")
            f.write("end_header\n")

            for j in range(num_verts):
                p = out_positions[j]
                n = out_normals[j]
                f.write(f"{p.x:.6f} {p.y:.6f} {p.z:.6f} {n[0]:.6f} {n[1]:.6f} {n[2]:.6f}")
                if has_uv:
                    uv = out_uvs[j]
                    f.write(f" {uv[0]:.6f} {uv[1]:.6f}")
                f.write("\n")

            for j in range(num_tris):
                i0 = out_indices[j * 3]
                i1 = out_indices[j * 3 + 1]
                i2 = out_indices[j * 3 + 2]
                f.write(f"3 {i0} {i1} {i2}\n")

        result[mat_idx] = filename
        print(f"  [Mesh] '{obj.name}' mat[{mat_idx}]: {num_verts} verts, {num_tris} tris → {filename}")

    eval_obj.to_mesh_clear()
    return result


def mesh_material_world_area(obj, depsgraph, material_index, world_matrix):
    eval_obj = obj.evaluated_get(depsgraph)
    mesh = eval_obj.to_mesh()
    if mesh is None:
        return 0.0

    try:
        mesh.calc_loop_triangles()
        area = 0.0
        for tri in mesh.loop_triangles:
            if tri.material_index != material_index:
                continue
            verts = [world_matrix @ mesh.vertices[i].co for i in tri.vertices]
            area += 0.5 * (verts[1] - verts[0]).cross(verts[2] - verts[0]).length
        return area
    finally:
        eval_obj.to_mesh_clear()


def mesh_bounds_center(obj, world_matrix):
    center = obj.location.copy() * 0.0
    for corner in obj.bound_box:
        center += world_matrix @ mathutils.Vector(corner)
    return center / 8.0


def emission_power_and_tint(emission, area):
    max_emit = max(emission)
    if max_emit <= 1.0e-8 or area <= 0:
        return None
    return (
        max_emit * area,
        emission[0] / max_emit,
        emission[1] / max_emit,
        emission[2] / max_emit,
    )

def compute_pbrt_fov(cam_data, xres, yres):
    """Compute PBRT fov (along shorter image dimension) from Blender camera."""
    focal = cam_data.lens  # mm

    # Determine sensor-pixels-per-mm based on sensor_fit mode
    if cam_data.sensor_fit == 'VERTICAL':
        sensor_per_px = cam_data.sensor_height / yres
    elif cam_data.sensor_fit == 'HORIZONTAL':
        sensor_per_px = cam_data.sensor_width / xres
    else:  # AUTO — fit the larger sensor dimension to the larger image dimension
        if xres >= yres:
            sensor_per_px = cam_data.sensor_width / xres
        else:
            sensor_per_px = cam_data.sensor_height / yres

    # PBRT fov = along the shorter image dimension
    short_dim = min(xres, yres)
    sensor_short = sensor_per_px * short_dim
    return math.degrees(2 * math.atan(sensor_short / (2 * focal)))


def compute_ortho_screenwindow(cam_data, xres, yres):
    """Compute a PBRT screenwindow matching Blender's orthographic scale."""
    aspect = xres / yres if yres else 1.0
    if aspect >= 1.0:
        half_y = cam_data.ortho_scale * 0.5
        half_x = half_y * aspect
    else:
        half_x = cam_data.ortho_scale * 0.5
        half_y = half_x / aspect
    return (-half_x, half_x, -half_y, half_y)


def absolute_blender_path(path):
    """Resolve Blender // relative paths so exported PBRT can find assets."""
    if not path:
        return None
    return bpy.path.abspath(path)


def pbrt_escape(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"')


def safe_identifier(value):
    return "".join([c if c.isalnum() or c in "_-" else "_" for c in str(value)])


def write_string_param(out, param_type, name, value):
    out.write(f'"{param_type} {name}" ["{pbrt_escape(value)}"]')


def direct_image_base_color(mat):
    """Return a directly linked base-color image from Principled BSDF, if any."""
    bsdf = get_principled_bsdf(mat)
    if bsdf is None:
        return None
    base = bsdf.inputs.get("Base Color")
    if base is None or not base.is_linked:
        return None
    source = base.links[0].from_node
    if source.type == 'TEX_IMAGE' and source.image:
        return source.image
    return None


def image_has_transparency(image):
    """True when an image has an alpha channel that is not opaque everywhere."""
    try:
        if image.channels != 4:
            return False
        width, height = image.size
        if width == 0 or height == 0:
            return False
        import numpy as np
        pixels = np.empty(width * height * 4, dtype=np.float32)
        image.pixels.foreach_get(pixels)
        return bool(pixels[3::4].min() < 1.0 - 0.5 / 255.0)
    except Exception:
        return False


def linked_alpha_image(mat):
    """Return the image whose Alpha output drives the Principled BSDF's Alpha, if any.

    PBRT does not treat the alpha channel of a reflectance image as a cutout, so a
    material that is cut out in Blender needs an explicit alpha texture on its shapes.
    """
    bsdf = get_principled_bsdf(mat)
    if bsdf is None:
        return None
    alpha = bsdf.inputs.get("Alpha")
    if alpha is None or not alpha.is_linked:
        return None
    link = alpha.links[0]
    source = link.from_node
    if source.type != 'TEX_IMAGE' or not source.image:
        return None
    if link.from_socket.name != "Alpha":
        return None
    return source.image if image_has_transparency(source.image) else None


def exported_image_filename(image, outdir, owner_name):
    """Return a PBRT-accessible image path, writing generated/packed images when needed."""
    filepath = absolute_blender_path(image.filepath)
    if filepath and os.path.exists(filepath):
        return filepath

    extension = ".png"
    if image.file_format:
        fmt = image.file_format.lower()
        if fmt in ("jpeg", "jpg"):
            extension = ".jpg"
        elif fmt in ("tiff", "tif"):
            extension = ".tif"
        elif fmt == "open_exr":
            extension = ".exr"

    filename = f"{safe_identifier(owner_name)}_{safe_identifier(image.name)}{extension}"
    out_path = os.path.join(outdir, filename)
    try:
        image.save_render(filepath=out_path)
        print(f"  [Image] '{image.name}' → {filename}")
        return filename
    except Exception as e:
        print(f"  [Image Warning] Failed to export image '{image.name}': {e}")
        return None


def env_texture_background_strength(world, env_node):
    """Find a nearby Background strength for an Environment Texture node."""
    if not world or not world.node_tree:
        return 1.0
    visited = set()
    queue = [env_node]
    while queue:
        node = queue.pop(0)
        if node.name in visited:
            continue
        visited.add(node.name)
        if node.type == 'BACKGROUND':
            strength = node.inputs.get('Strength')
            if strength:
                return float(strength.default_value)
        for output in node.outputs:
            for link in output.links:
                queue.append(link.to_node)
    return 1.0


def get_emission(mat):
    """Check if a material is emissive. Returns (r, g, b) radiance or None."""
    if not mat or not mat.use_nodes or not mat.node_tree:
        return None

    for node in mat.node_tree.nodes:
        # Standalone Emission shader node
        if node.type == 'EMISSION':
            color = node.inputs['Color'].default_value
            strength = node.inputs['Strength'].default_value
            emission = (color[0] * strength, color[1] * strength, color[2] * strength)
            if max(emission) > 1.0e-6:
                return emission

        # Principled BSDF emission inputs
        if node.type == 'BSDF_PRINCIPLED':
            # Blender 4.x: "Emission Color" + "Emission Strength"
            # Blender 3.x: "Emission" + "Emission Strength"
            ec = node.inputs.get("Emission Color") or node.inputs.get("Emission")
            es = node.inputs.get("Emission Strength")
            if ec and es:
                strength = float(es.default_value)
                if strength > 0:
                    c = ec.default_value
                    emission = (c[0] * strength, c[1] * strength, c[2] * strength)
                    if max(emission) > 1.0e-6:
                        return emission

    return None


def get_principled_bsdf(mat):
    """Extract the Principled BSDF node from a material, or None."""
    if not mat.use_nodes or not mat.node_tree:
        return None
    for node in mat.node_tree.nodes:
        if node.type == 'BSDF_PRINCIPLED':
            return node
    return None


def get_input_color(node, input_name, default=(0.8, 0.8, 0.8)):
    """Get the default RGB value of a Principled BSDF input."""
    inp = node.inputs.get(input_name)
    if inp is None:
        return default
    linked = linked_color(inp)
    if linked is not None:
        return linked
    val = inp.default_value
    return clamp_reflectance((val[0], val[1], val[2]))


def socket_color_value(socket, default=(0.8, 0.8, 0.8)):
    if socket is None:
        return default
    val = getattr(socket, "default_value", None)
    if val is None:
        return default
    try:
        return clamp_reflectance((val[0], val[1], val[2]))
    except Exception:
        return default


def socket_float_value(socket, default=0.0):
    if socket is None:
        return default
    try:
        return float(socket.default_value)
    except Exception:
        return default


def clamp_reflectance(color):
    return tuple(max(0.0, min(1.0, float(c))) for c in color[:3])


def linked_color(socket, depth=0):
    """Evaluate simple color node links used by many demo-scene materials."""
    if socket is None or not socket.is_linked or depth > 8:
        return None
    return node_color(socket.links[0].from_node, socket.links[0].from_socket, depth + 1)


def node_color(node, from_socket=None, depth=0):
    if node is None or depth > 8:
        return None
    if node.type == 'RGB':
        return socket_color_value(node.outputs.get("Color"))
    if node.type == 'MIX' and getattr(node, "data_type", None) == 'RGBA':
        factor_socket = node.inputs.get("Factor")
        factor = socket_float_value(factor_socket, 0.5)
        if getattr(node, "clamp_factor", False):
            factor = max(0.0, min(1.0, factor))
        color_inputs = [inp for inp in node.inputs if getattr(inp, "type", None) == 'RGBA']
        if len(color_inputs) >= 2:
            a = linked_color(color_inputs[0], depth + 1) or socket_color_value(color_inputs[0])
            b = linked_color(color_inputs[1], depth + 1) or socket_color_value(color_inputs[1])
            return clamp_reflectance((
                a[0] * (1.0 - factor) + b[0] * factor,
                a[1] * (1.0 - factor) + b[1] * factor,
                a[2] * (1.0 - factor) + b[2] * factor,
            ))
    return None


def get_input_float(node, input_name, default=0.0):
    """Get the default float value of a Principled BSDF input."""
    inp = node.inputs.get(input_name)
    if inp is None:
        return default
    return float(inp.default_value)


def export_material(out, mat, outdir):
    """Export a Blender material as a PBRT MakeNamedMaterial directive.

    Reads Principled BSDF node inputs (Base Color, Metallic, Roughness,
    IOR, Transmission) and maps to the closest PBRT material type.
    Falls back to viewport diffuse_color if no Principled BSDF is found.
    """
    bsdf = get_principled_bsdf(mat)
    base_color_image = direct_image_base_color(mat)
    base_color_texture_name = None
    if base_color_image:
        image_filename = exported_image_filename(base_color_image, outdir, mat.name)
        if image_filename:
            base_color_texture_name = f"{safe_identifier(mat.name)}_base_color"
            out.write(f'Texture "{base_color_texture_name}" "spectrum" "imagemap" ')
            write_string_param(out, "string", "filename", image_filename)
            out.write(' "string encoding" ["sRGB"]\n')

    alpha_image = linked_alpha_image(mat)
    if alpha_image:
        alpha_filename = exported_image_filename(alpha_image, outdir, mat.name)
        if alpha_filename:
            # A float imagemap of an RGBA image yields its alpha channel in PBRT.
            alpha_texture_name = f"{safe_identifier(mat.name)}_alpha"
            out.write(f'Texture "{alpha_texture_name}" "float" "imagemap" ')
            write_string_param(out, "string", "filename", alpha_filename)
            out.write(' "string encoding" ["linear"]\n')
            MATERIAL_ALPHA_TEXTURES[mat.name] = alpha_texture_name

    if bsdf is None:
        # Handle standalone shader nodes (common in older Blender scenes)
        for node in mat.node_tree.nodes:
            if node.type == 'BSDF_GLASS':
                ior = node.inputs['IOR'].default_value
                rough = node.inputs['Roughness'].default_value
                # Use thindielectric for smooth glass (car windows, headlight lenses)
                if rough < 0.01:
                    out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "thindielectric" ] '
                              f'"float eta" [ {ior:.4f} ]\n')
                else:
                    out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "dielectric" ] '
                              f'"float eta" [ {ior:.4f} ] '
                              f'"float roughness" [ {rough:.4f} ]\n')
                return
            if node.type == 'BSDF_TRANSPARENT':
                out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "thindielectric" ] '
                          f'"float eta" [ 1.0000 ]\n')
                return

        # Check for Glossy BSDF (specular/metallic reflection)
        glossy = None
        diffuse = None
        mix = None
        for node in mat.node_tree.nodes:
            if node.type == 'BSDF_GLOSSY' and glossy is None:
                glossy = node
            elif node.type == 'BSDF_DIFFUSE' and diffuse is None:
                diffuse = node
            elif node.type == 'MIX_SHADER' and mix is None:
                mix = node

        if mix and glossy and diffuse:
            # Mix of diffuse + glossy → coateddiffuse
            dc = diffuse.inputs['Color'].default_value
            rough = glossy.inputs['Roughness'].default_value
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "coateddiffuse" ] '
                      f'"rgb reflectance" [ {dc[0]:.4f} {dc[1]:.4f} {dc[2]:.4f} ] '
                      f'"float roughness" [ {rough:.4f} ]\n')
            return

        if mix and glossy:
            # Mix of two glossy BSDFs (e.g. car paint: colored glossy + clear coat)
            # Find both glossy nodes
            glossy_nodes = [n for n in mat.node_tree.nodes if n.type == 'BSDF_GLOSSY']
            if len(glossy_nodes) >= 2:
                # Use the colored one as base, clear one as coat → coateddiffuse
                g1, g2 = glossy_nodes[0], glossy_nodes[1]
                c1 = g1.inputs['Color'].default_value
                c2 = g2.inputs['Color'].default_value
                # The more colorful one is the base paint
                sat1 = max(c1[0], c1[1], c1[2]) - min(c1[0], c1[1], c1[2])
                sat2 = max(c2[0], c2[1], c2[2]) - min(c2[0], c2[1], c2[2])
                if sat1 >= sat2:
                    base, coat = g1, g2
                else:
                    base, coat = g2, g1
                bc = base.inputs['Color'].default_value
                rough = base.inputs['Roughness'].default_value
                out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "coateddiffuse" ] '
                          f'"rgb reflectance" [ {bc[0]:.4f} {bc[1]:.4f} {bc[2]:.4f} ] '
                          f'"float roughness" [ {rough:.4f} ]\n')
                return

        if glossy:
            c = glossy.inputs['Color'].default_value
            rough = glossy.inputs['Roughness'].default_value
            # Map Glossy BSDF → PBRT conductor (metallic reflection)
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "conductor" ] '
                      f'"rgb reflectance" [ {c[0]:.4f} {c[1]:.4f} {c[2]:.4f} ] '
                      f'"float roughness" [ {rough:.4f} ]\n')
            return

        if diffuse:
            c = diffuse.inputs['Color'].default_value
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] ')
            if base_color_texture_name:
                out.write(f'"texture reflectance" ["{base_color_texture_name}"]\n')
            else:
                out.write(f'"rgb reflectance" [ {c[0]:.4f} {c[1]:.4f} {c[2]:.4f} ]\n')
            return

        # Fallback: viewport diffuse color
        c = mat.diffuse_color
        out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] '
                  f'"rgb reflectance" [ {c[0]:.4f} {c[1]:.4f} {c[2]:.4f} ]\n')
        return

    color = get_input_color(bsdf, "Base Color", (0.8, 0.8, 0.8))
    metallic = get_input_float(bsdf, "Metallic", 0.0)
    roughness = get_input_float(bsdf, "Roughness", 0.5)
    ior = get_input_float(bsdf, "IOR", 1.5)
    transmission = get_input_float(bsdf, "Transmission Weight", 0.0)
    # Blender 3.x used "Transmission", 4.x uses "Transmission Weight"
    if transmission == 0.0:
        transmission = get_input_float(bsdf, "Transmission", 0.0)

    if transmission > 0.5:
        # Glass / dielectric — use thindielectric for smooth glass
        if roughness < 0.01:
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "thindielectric" ] '
                      f'"float eta" [ {ior:.4f} ]\n')
        else:
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "dielectric" ] '
                      f'"float eta" [ {ior:.4f} ] '
                      f'"float roughness" [ {roughness:.4f} ]\n')
    elif metallic > 0.5:
        # Conductor — use coateddiffuse with near-zero diffuse as a rough metal
        # approximation, or use conductor type with reflectance
        out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "conductor" ] '
                  f'"rgb reflectance" [ {color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ] '
                  f'"float roughness" [ {roughness:.4f} ]\n')
    elif roughness < 0.01:
        # Near-perfect mirror
        out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "conductor" ] '
                  f'"rgb reflectance" [ {color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ] '
                  f'"float roughness" [ 0.0 ]\n')
    else:
        # Diffuse / coated diffuse
        reflectance_param = (f'"texture reflectance" ["{base_color_texture_name}"]'
                             if base_color_texture_name
                             else f'"rgb reflectance" [ {color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ]')
        if roughness < 0.3:
            # Somewhat glossy → coateddiffuse
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "coateddiffuse" ] '
                      f'{reflectance_param} '
                      f'"float roughness" [ {roughness:.4f} ]\n')
        else:
            # Rough → plain diffuse
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] '
                      f'{reflectance_param}\n')


def export_scene(outdir):
    os.makedirs(outdir, exist_ok=True)
    pbrt_filepath = os.path.join(outdir, "scene.pbrt")

    depsgraph = bpy.context.evaluated_depsgraph_get()

    # Read render resolution from the .blend file
    render = bpy.context.scene.render
    xres = render.resolution_x
    yres = render.resolution_y

    with open(pbrt_filepath, 'w') as out:
        # Global Settings
        out.write(f'Film "rgb" "integer xresolution" [{xres}] "integer yresolution" [{yres}]\n')
        out.write('PixelFilter "gaussian" "float xradius" [1.5] "float yradius" [1.5]\n')
        out.write('Sampler "halton" "integer pixelsamples" [128]\n')
        out.write('Integrator "volpath" "integer maxdepth" [5]\n')

        import mathutils
        # Blender Z-up → PBRT Y-up: rotate -90° around X
        coord_fix = mathutils.Matrix.Rotation(math.radians(-90), 4, 'X')

        # Camera
        cam = bpy.context.scene.camera
        if cam:
            # Blender camera looks down -Z; PBRT camera looks down +Z.
            # Flip 180° around Y in camera-local space to correct look direction.
            camera_flip = mathutils.Matrix.Rotation(math.radians(180), 4, 'Y')
            # PBRT expects world-to-camera (inverse of camera-to-world)
            world_to_camera = camera_flip @ (coord_fix @ cam.matrix_world).inverted()
            write_transform(out, world_to_camera)
            if cam.data.type == 'ORTHO':
                xmin, xmax, ymin, ymax = compute_ortho_screenwindow(cam.data, xres, yres)
                out.write(f'Camera "orthographic" "float screenwindow" '
                          f'[{xmin:.6f} {xmax:.6f} {ymin:.6f} {ymax:.6f}]\n')
            else:
                fov = compute_pbrt_fov(cam.data, xres, yres)
                out.write(f'Camera "perspective" "float fov" [{fov:.2f}]\n')
            
        out.write('WorldBegin\n')
        
        # Export Named Materials (scan all instance objects for materials)
        handled_materials = set()
        for instance in depsgraph.object_instances:
            obj = instance.object
            if obj.type in RENDERABLE_MESH_TYPES:
                for slot in obj.material_slots:
                    if slot.material and slot.material.name not in handled_materials:
                        mat = slot.material
                        handled_materials.add(mat.name)
                        export_material(out, mat, outdir)

        # Blender is right-handed Z-up. PBRT is right-handed Y-up.
        # Pre-multiply coord_fix into each object's transform so that
        # object-local → Blender-world (Z-up) → PBRT-world (Y-up).
        # We cannot use a root Rotate because PBRT's Transform directive
        # replaces (not concatenates) the CTM, which would discard it.

        # Use depsgraph.object_instances to capture all renderable geometry,
        # including collection instances and linked duplicates.
        # depsgraph.objects only gives unique datablocks and misses instances.
        # Meshes with multiple materials are split into per-material PLY files.
        exported_meshes = {}  # obj.data.name → { mat_idx: ply_filename }
        mesh_count = 0
        light_count = 0

        for instance in depsgraph.object_instances:
            obj = instance.object
            # instance.matrix_world is the final world matrix for this instance
            world_matrix = instance.matrix_world

            if obj.type in RENDERABLE_MESH_TYPES:
                # Export the mesh split by material once, reuse for shared meshes.
                # Use the original object name as key (not obj.data.name, which for
                # evaluated depsgraph instances returns a generic name like 'Mesh').
                mesh_key = instance.object.original.data.name if hasattr(instance.object, 'original') and hasattr(instance.object.original, 'data') else obj.name
                if mesh_key not in exported_meshes:
                    try:
                        exported_meshes[mesh_key] = export_mesh_split_by_material(obj, depsgraph, outdir)
                    except Exception as e:
                        print(f"  [Error] Failed to export mesh '{obj.name}': {e}")
                        continue

                mat_plys = exported_meshes[mesh_key]
                camera_visible = getattr(obj, "visible_camera", True)

                # Emit one shape per material group
                for mat_idx, ply_file in mat_plys.items():
                    mat = None
                    if mat_idx < len(obj.material_slots) and obj.material_slots[mat_idx].material:
                        mat = obj.material_slots[mat_idx].material
                        mat_name = mat.name
                    else:
                        mat_name = None

                    # Check for emissive material → area light
                    emission = get_emission(mat)
                    if emission and not camera_visible:
                        # Blender can hide emitter meshes from camera rays while
                        # keeping them available for lighting. PBRT scene syntax in
                        # this app has no invisible area-light primitive yet, so
                        # approximate the mesh emitter with a point light instead
                        # of drawing bright portal/light-card triangles.
                        area = mesh_material_world_area(obj, depsgraph, mat_idx, world_matrix)
                        power_tint = emission_power_and_tint(emission, area)
                        if power_tint:
                            power, r, g, b = power_tint
                            cx, cy, cz = pbrt_point(coord_fix, mesh_bounds_center(obj, world_matrix))
                            # Cycles surface emission is radiant exitance for diffuse
                            # emitters. Preserve its color and approximate total flux
                            # as exitance * area for the point-light surrogate.
                            out.write('AttributeBegin\n')
                            out.write(f'LightSource "point" "point3 from" [{cx:.6f} {cy:.6f} {cz:.6f}] '
                                      f'"rgb I" [{r:.6f} {g:.6f} {b:.6f}] '
                                      f'"float power" [{power:.6f}]\n')
                            out.write('AttributeEnd\n')
                            light_count += 1
                        continue

                    if not camera_visible:
                        continue

                    out.write('AttributeBegin\n')
                    write_transform(out, coord_fix @ world_matrix)

                    if mat_name:
                        out.write(f'NamedMaterial "{mat_name}"\n')
                    else:
                        out.write('Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]\n')

                    if emission:
                        # Clamp per-channel emission to reduce fireflies from tiny bright emitters
                        max_emit = max(emission)
                        cap = 10.0  # cap raw Blender emission to avoid extreme variance
                        if max_emit > cap:
                            scale_down = cap / max_emit
                            emission = (emission[0] * scale_down, emission[1] * scale_down, emission[2] * scale_down)
                        area = mesh_material_world_area(obj, depsgraph, mat_idx, world_matrix)
                        power_tint = emission_power_and_tint(emission, area)
                        if power_tint:
                            power, r, g, b = power_tint
                            out.write(f'AreaLightSource "diffuse" "rgb L" [{r:.6f} {g:.6f} {b:.6f}] '
                                      f'"float power" [{power:.6f}]\n')
                        else:
                            r, g, b = emission[0], emission[1], emission[2]
                            out.write(f'AreaLightSource "diffuse" "rgb L" [{r:.6f} {g:.6f} {b:.6f}]\n')
                        light_count += 1

                    alpha_texture = MATERIAL_ALPHA_TEXTURES.get(mat_name) if mat_name else None
                    alpha_param = f' "texture alpha" ["{alpha_texture}"]' if alpha_texture else ''
                    out.write(f'Shape "plymesh" "string filename" ["{ply_file}"]{alpha_param}\n')
                    out.write('AttributeEnd\n')
                    mesh_count += 1

            elif obj.type == 'LIGHT':
                out.write('AttributeBegin\n')
                write_transform(out, coord_fix @ world_matrix)
                light = obj.data
                lr, lg, lb = light_rgb(light)
                energy = float(light.energy) * light_exposure_scale(light)

                if light.type == 'POINT':
                    # Blender energy is radiant power in Watts.
                    out.write(f'LightSource "point" "rgb I" [{lr:.4f} {lg:.4f} {lb:.4f}] '
                              f'"float power" [{energy:.6f}]\n')
                elif light.type == 'SUN':
                    # Blender sun strength is irradiance in W/m².
                    out.write(f'LightSource "distant" "rgb L" [{lr:.4f} {lg:.4f} {lb:.4f}] '
                              f'"float illuminance" [{energy:.6f}]\n')
                elif light.type == 'SPOT':
                    # Blender energy is radiant power in Watts.
                    cone = math.degrees(light.spot_size / 2.0)
                    blend = light.spot_blend
                    falloff = cone * (1.0 - blend)
                    out.write(f'LightSource "spot" "rgb I" [{lr:.4f} {lg:.4f} {lb:.4f}] '
                              f'"float power" [{energy:.6f}] '
                              f'"float coneangle" [{cone:.2f}] '
                              f'"float conedeltaangle" [{cone - falloff:.2f}]\n')
                elif light.type == 'AREA':
                    hw = light.size / 2.0
                    if light.shape == 'RECTANGLE':
                        hh = light.size_y / 2.0
                    else:
                        hh = hw
                    area = light.size * (light.size_y if light.shape == 'RECTANGLE' else light.size)
                    if getattr(obj, "visible_camera", True):
                        if getattr(light, "normalize", True):
                            out.write(f'AreaLightSource "diffuse" "rgb L" [{lr:.4f} {lg:.4f} {lb:.4f}] '
                                      f'"float power" [{energy:.6f}]\n')
                        else:
                            out.write(f'AreaLightSource "diffuse" "rgb L" '
                                      f'[{lr * energy:.6f} {lg * energy:.6f} {lb * energy:.6f}]\n')
                        out.write(f'Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] '
                                  f'"point3 P" [{-hw:.4f} {-hh:.4f} 0  {hw:.4f} {-hh:.4f} 0  '
                                  f'{hw:.4f} {hh:.4f} 0  {-hw:.4f} {hh:.4f} 0]\n')
                    else:
                        # Blender lights can be hidden from camera rays while still illuminating
                        # the scene. mac_pbrt does not yet have a PBRT syntax for invisible
                        # analytic area lights, so use a non-visible point-light surrogate
                        # rather than exporting a glowing quad into the camera view.
                        out.write(f'LightSource "point" "rgb I" [{lr:.4f} {lg:.4f} {lb:.4f}] '
                                  f'"float power" [{energy:.6f}]\n')

                out.write('AttributeEnd\n')
                light_count += 1

        # Export world background as infinite light (only if it uses an HDRI texture;
        # plain solid-color backgrounds are too bright as omnidirectional lights).
        # Blender world nodes often route Environment Texture through Bright/Contrast,
        # Background, and Mix Shader nodes, so scan for the environment texture rather
        # than requiring a direct Background Color link.
        world = bpy.context.scene.world
        if world and world.use_nodes and world.node_tree:
            for node in world.node_tree.nodes:
                if node.type != 'TEX_ENVIRONMENT' or not node.image:
                    continue
                s = env_texture_background_strength(world, node)
                if s > 0:
                    width, height = node.image.size
                    env_path = None
                    if width == height:
                        env_path = exported_image_filename(node.image, outdir, "world")
                    else:
                        print(f"  [World Warning] Environment image '{node.image.name}' is {width}x{height}; "
                              "mac_pbrt ImageInfiniteLight currently requires square equal-area maps. "
                              "Exporting uniform infinite light fallback.")
                    if env_path:
                        out.write(f'LightSource "infinite" "float scale" [{s:.4f}] ')
                        write_string_param(out, "string", "filename", env_path)
                        out.write('\n')
                    else:
                        r = s
                        g = s
                        b = s
                        out.write(f'LightSource "infinite" "rgb L" [{r:.4f} {g:.4f} {b:.4f}]\n')
                    light_count += 1
                break

        print(f"Exported {mesh_count} mesh instances ({len(exported_meshes)} unique meshes), {light_count} lights.")

        out.write('WorldEnd\n')

def main():
    args = get_args()
    print(f"Exporting to {args.outdir}...")
    export_scene(args.outdir)
    print("Export Complete.")

if __name__ == "__main__":
    main()
