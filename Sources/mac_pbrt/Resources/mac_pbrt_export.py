import bpy
import bmesh
import sys
import os
import argparse
import math

# mac_pbrt's spectral pipeline normalizes all light values by dividing by
# InnerProduct(CIE_Y, D65) ≈ 10567.  Blender exports raw radiometric RGB,
# so we pre-multiply by this factor so the values survive the division.
# mac_pbrt's spectral pipeline reconstructs RGB lights as rgb × D65(λ),
# then normalizes by dividing by InnerProduct(CIE_Y, D65) ≈ 10567.
# Blender emission values are raw radiometric RGB.  We scale to match.
# D65 spectral values average ~80-100 over visible range, so the net
# amplification from spectral reconstruction is ~100×.  Dividing the full
# normalization constant by this gives the correct pre-multiplier.
LIGHT_SCALE = 106.0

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


def get_emission(mat):
    """Check if a material is emissive. Returns (r, g, b) radiance or None."""
    if not mat or not mat.use_nodes or not mat.node_tree:
        return None

    for node in mat.node_tree.nodes:
        # Standalone Emission shader node
        if node.type == 'EMISSION':
            color = node.inputs['Color'].default_value
            strength = node.inputs['Strength'].default_value
            if strength > 0:
                return (color[0] * strength, color[1] * strength, color[2] * strength)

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
                    return (c[0] * strength, c[1] * strength, c[2] * strength)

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
    val = inp.default_value
    return (val[0], val[1], val[2])


def get_input_float(node, input_name, default=0.0):
    """Get the default float value of a Principled BSDF input."""
    inp = node.inputs.get(input_name)
    if inp is None:
        return default
    return float(inp.default_value)


def export_material(out, mat):
    """Export a Blender material as a PBRT MakeNamedMaterial directive.

    Reads Principled BSDF node inputs (Base Color, Metallic, Roughness,
    IOR, Transmission) and maps to the closest PBRT material type.
    Falls back to viewport diffuse_color if no Principled BSDF is found.
    """
    bsdf = get_principled_bsdf(mat)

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
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] '
                      f'"rgb reflectance" [ {c[0]:.4f} {c[1]:.4f} {c[2]:.4f} ]\n')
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
        if roughness < 0.3:
            # Somewhat glossy → coateddiffuse
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "coateddiffuse" ] '
                      f'"rgb reflectance" [ {color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ] '
                      f'"float roughness" [ {roughness:.4f} ]\n')
        else:
            # Rough → plain diffuse
            out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] '
                      f'"rgb reflectance" [ {color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ]\n')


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
            fov = compute_pbrt_fov(cam.data, xres, yres)
            out.write(f'Camera "perspective" "float fov" [{fov:.2f}]\n')
            
        out.write('WorldBegin\n')
        
        # Export Named Materials (scan all instance objects for materials)
        handled_materials = set()
        for instance in depsgraph.object_instances:
            obj = instance.object
            if obj.type == 'MESH':
                for slot in obj.material_slots:
                    if slot.material and slot.material.name not in handled_materials:
                        mat = slot.material
                        handled_materials.add(mat.name)
                        export_material(out, mat)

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

            if obj.type == 'MESH':
                # Export the mesh split by material once, reuse for shared meshes.
                # Use the original object name as key (not obj.data.name, which for
                # evaluated depsgraph instances returns a generic name like 'Mesh').
                mesh_key = instance.object.original.data.name if hasattr(instance.object, 'original') else obj.name
                if mesh_key not in exported_meshes:
                    try:
                        exported_meshes[mesh_key] = export_mesh_split_by_material(obj, depsgraph, outdir)
                    except Exception as e:
                        print(f"  [Error] Failed to export mesh '{obj.name}': {e}")
                        continue

                mat_plys = exported_meshes[mesh_key]

                # Emit one shape per material group
                for mat_idx, ply_file in mat_plys.items():
                    out.write('AttributeBegin\n')
                    write_transform(out, coord_fix @ world_matrix)

                    mat = None
                    if mat_idx < len(obj.material_slots) and obj.material_slots[mat_idx].material:
                        mat = obj.material_slots[mat_idx].material
                        mat_name = mat.name
                        out.write(f'NamedMaterial "{mat_name}"\n')
                    else:
                        out.write('Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]\n')

                    # Check for emissive material → area light
                    emission = get_emission(mat)
                    if emission:
                        # Clamp per-channel emission to reduce fireflies from tiny bright emitters
                        max_emit = max(emission)
                        cap = 10.0  # cap raw Blender emission to avoid extreme variance
                        if max_emit > cap:
                            scale_down = cap / max_emit
                            emission = (emission[0] * scale_down, emission[1] * scale_down, emission[2] * scale_down)
                        r, g, b = emission[0] * LIGHT_SCALE, emission[1] * LIGHT_SCALE, emission[2] * LIGHT_SCALE
                        out.write(f'AreaLightSource "diffuse" "rgb L" [{r:.6f} {g:.6f} {b:.6f}]\n')
                        light_count += 1

                    out.write(f'Shape "plymesh" "string filename" ["{ply_file}"]\n')
                    out.write('AttributeEnd\n')
                    mesh_count += 1

            elif obj.type == 'LIGHT':
                out.write('AttributeBegin\n')
                write_transform(out, coord_fix @ world_matrix)
                light = obj.data

                if light.type == 'POINT':
                    # Blender energy = Watts (total power).
                    # PBRT I = W/sr (intensity). Divide by 4π.
                    scale = light.energy / (4.0 * math.pi) * LIGHT_SCALE
                    r = light.color.r * scale
                    g = light.color.g * scale
                    b = light.color.b * scale
                    out.write(f'LightSource "point" "rgb I" [{r:.4f} {g:.4f} {b:.4f}]\n')
                elif light.type == 'SUN':
                    # Blender energy = W/m². PBRT L ≈ W·m⁻²·sr⁻¹.
                    scale = light.energy * LIGHT_SCALE
                    r = light.color.r * scale
                    g = light.color.g * scale
                    b = light.color.b * scale
                    out.write(f'LightSource "distant" "rgb L" [{r:.4f} {g:.4f} {b:.4f}]\n')
                elif light.type == 'SPOT':
                    # Blender energy = Watts. PBRT I = W/sr.
                    scale = light.energy / (4.0 * math.pi) * LIGHT_SCALE
                    r = light.color.r * scale
                    g = light.color.g * scale
                    b = light.color.b * scale
                    cone = math.degrees(light.spot_size / 2.0)
                    blend = light.spot_blend
                    falloff = cone * (1.0 - blend)
                    out.write(f'LightSource "spot" "rgb I" [{r:.4f} {g:.4f} {b:.4f}] '
                              f'"float coneangle" [{cone:.2f}] '
                              f'"float conedeltaangle" [{cone - falloff:.2f}]\n')
                elif light.type == 'AREA':
                    # Blender energy = Watts (total power).
                    # PBRT L = W·m⁻²·sr⁻¹ (radiance). Divide by π × area.
                    hw = light.size / 2.0
                    if light.shape == 'RECTANGLE':
                        hh = light.size_y / 2.0
                    else:
                        hh = hw
                    area = light.size * (light.size_y if light.shape == 'RECTANGLE' else light.size)
                    scale = light.energy / (math.pi * area) * LIGHT_SCALE if area > 0 else light.energy * LIGHT_SCALE
                    r = light.color.r * scale
                    g = light.color.g * scale
                    b = light.color.b * scale
                    out.write(f'AreaLightSource "diffuse" "rgb L" [{r:.4f} {g:.4f} {b:.4f}]\n')
                    out.write(f'Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] '
                              f'"point3 P" [{-hw:.4f} {-hh:.4f} 0  {hw:.4f} {-hh:.4f} 0  '
                              f'{hw:.4f} {hh:.4f} 0  {-hw:.4f} {hh:.4f} 0]\n')

                out.write('AttributeEnd\n')
                light_count += 1

        # Export world background as infinite light (only if it uses an HDRI texture;
        # plain solid-color backgrounds are too bright as omnidirectional lights)
        world = bpy.context.scene.world
        if world and world.use_nodes and world.node_tree:
            for node in world.node_tree.nodes:
                if node.type == 'BACKGROUND':
                    color_input = node.inputs['Color']
                    # Only export as infinite light if driven by an Environment Texture
                    has_envtex = False
                    if color_input.is_linked:
                        from_node = color_input.links[0].from_node
                        if from_node.type == 'TEX_ENVIRONMENT':
                            has_envtex = True
                    if has_envtex:
                        # TODO: extract the actual HDRI filename and pass as mapname
                        c = color_input.default_value
                        s = node.inputs['Strength'].default_value
                        if s > 0:
                            r = c[0] * s * LIGHT_SCALE
                            g = c[1] * s * LIGHT_SCALE
                            b = c[2] * s * LIGHT_SCALE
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
