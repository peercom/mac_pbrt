import bpy
import bmesh
import sys
import os
import argparse
import math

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

def export_mesh(obj, depsgraph, outdir):
    # Evaluated object
    eval_obj = obj.evaluated_get(depsgraph)
    mesh = eval_obj.to_mesh()
    print(f"  [Mesh] Evaluated '{obj.name}' into {len(mesh.vertices)} vertices, {len(mesh.loop_triangles)} triangles")
    
    # Safe filename
    safe_name = "".join([c if c.isalnum() else "_" for c in obj.name])
    filename = f"{safe_name}.ply"
    filepath = os.path.join(outdir, filename)
    
    mesh.calc_loop_triangles()
    vertices = mesh.vertices
    triangles = mesh.loop_triangles
    normals = [v.normal for v in vertices]
    
    has_uv = len(mesh.uv_layers) > 0
    uv_layer = mesh.uv_layers.active.data if has_uv else None

    # For simplicity, using a naive ascii ply export. 
    # Can be optimized using struct/binary writing in the future.
    with open(filepath, 'w') as f:
        f.write("ply\n")
        f.write("format ascii 1.0\n")
        f.write(f"element vertex {len(vertices)}\n")
        f.write("property float x\n")
        f.write("property float y\n")
        f.write("property float z\n")
        f.write("property float nx\n")
        f.write("property float ny\n")
        f.write("property float nz\n")
        if has_uv:
            f.write("property float u\n")
            f.write("property float v\n")
        f.write(f"element face {len(triangles)}\n")
        f.write("property list uchar int vertex_indices\n")
        f.write("end_header\n")
        
        # Prepare UV mapping (loop -> vertex naive)
        vert_uvs = {}
        if has_uv:
            for loop in mesh.loops:
                vert_uvs[loop.vertex_index] = uv_layer[loop.index].uv
                
        for i, v in enumerate(vertices):
            nx, ny, nz = v.normal.x, v.normal.y, v.normal.z
            f.write(f"{v.co.x:.6f} {v.co.y:.6f} {v.co.z:.6f} {nx:.6f} {ny:.6f} {nz:.6f}")
            if has_uv:
                uv = vert_uvs.get(i, (0.0, 0.0))
                f.write(f" {uv[0]:.6f} {uv[1]:.6f}")
            f.write("\n")
            
        for t in triangles:
            f.write(f"3 {t.vertices[0]} {t.vertices[1]} {t.vertices[2]}\n")
            
    eval_obj.to_mesh_clear()
    return filename

def export_scene(outdir):
    os.makedirs(outdir, exist_ok=True)
    pbrt_filepath = os.path.join(outdir, "scene.pbrt")
    
    depsgraph = bpy.context.evaluated_depsgraph_get()
    
    with open(pbrt_filepath, 'w') as out:
        # Global Settings
        out.write('Film "rgb" "integer xresolution" [1280] "integer yresolution" [720]\n')
        out.write('PixelFilter "gaussian" "float xradius" [1.5] "float yradius" [1.5]\n')
        out.write('Sampler "halton" "integer pixelsamples" [128]\n')
        out.write('Integrator "volpath" "integer maxdepth" [5]\n')
        
        # Camera
        cam = bpy.context.scene.camera
        if cam:
            import mathutils
            # Blender Z-up → PBRT Y-up: rotate -90° around X
            coord_fix = mathutils.Matrix.Rotation(math.radians(-90), 4, 'X')
            # PBRT expects world-to-camera (inverse of camera-to-world)
            world_to_camera = (coord_fix @ cam.matrix_world).inverted()
            write_transform(out, world_to_camera)
            fov = math.degrees(cam.data.angle)
            out.write(f'Camera "perspective" "float fov" [{fov:.2f}]\n')
            
        out.write('WorldBegin\n')
        
        # Export Named Materials
        handled_materials = set()
        for obj in depsgraph.objects:
            if obj.type == 'MESH':
                for slot in obj.material_slots:
                    if slot.material and slot.material.name not in handled_materials:
                        mat = slot.material
                        handled_materials.add(mat.name)
                        out.write(f'MakeNamedMaterial "{mat.name}" "string type" [ "diffuse" ] "rgb reflectance" [ ')
                        # Basic diffuse fallback
                        color = mat.diffuse_color
                        out.write(f'{color[0]:.4f} {color[1]:.4f} {color[2]:.4f} ]\n')

        # Blender's default basis is right-handed Z-up. PBRT is right-handed Y-up.
        # We can insert a root transform to map coordinate spaces.
        out.write('TransformBegin\n')
        out.write('Rotate -90 1 0 0\n') # Rotate Z up to Y up
        
        # Geometry and Lights
        print(f"Found {len(depsgraph.objects)} objects in evaluated depsgraph.")
        for obj in depsgraph.objects:
            if obj.hide_render:
                print(f"Skipping hidden object: {obj.name}")
                continue
                
            print(f"Processing object: {obj.name} (Type: {obj.type})")
            if obj.type == 'MESH':
                ply_file = export_mesh(obj, depsgraph, outdir)
                out.write('AttributeBegin\n')
                write_transform(out, obj.matrix_world)
                
                # Material Assignment
                if len(obj.material_slots) > 0 and obj.material_slots[0].material:
                    mat_name = obj.material_slots[0].material.name
                    out.write(f'NamedMaterial "{mat_name}"\n')
                else:
                    out.write('Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]\n')
                
                out.write(f'Shape "plymesh" "string filename" ["{ply_file}"]\n')
                out.write('AttributeEnd\n')
                
            elif obj.type == 'LIGHT':
                out.write('AttributeBegin\n')
                write_transform(out, obj.matrix_world)
                light = obj.data
                color = light.color * light.energy
                # Blender energy is Watt. PBRT expects radiance/power depending on light type.
                if light.type == 'POINT':
                    out.write(f'LightSource "point" "rgb I" [{color.r:.4f} {color.g:.4f} {color.b:.4f}]\n')
                elif light.type == 'SUN':
                    out.write(f'LightSource "distant" "rgb L" [{color.r:.4f} {color.g:.4f} {color.b:.4f}]\n')
                elif light.type == 'AREA':
                    out.write(f'LightSource "diffuse" "rgb L" [{color.r:.4f} {color.g:.4f} {color.b:.4f}]\n')
                    # Need an area shape for area lights
                    out.write('Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-1 -1 0  1 -1 0  1 1 0  -1 1 0]\n')
                
                out.write('AttributeEnd\n')
                
        out.write('TransformEnd\n')
        out.write('WorldEnd\n')

def main():
    args = get_args()
    print(f"Exporting to {args.outdir}...")
    export_scene(args.outdir)
    print("Export Complete.")

if __name__ == "__main__":
    main()
