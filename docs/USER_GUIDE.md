# RayLoom User Guide

RayLoom is a native macOS physically-based renderer built on the PBRT v4 specification. It provides GPU-accelerated wavefront path tracing on Apple Silicon, an interactive 3D preview, a scene graph inspector, and a full editing workflow with undo/redo support.

---

## Table of Contents

1. [Getting Started](#getting-started)
2. [Loading Scenes](#loading-scenes)
3. [3D Preview Navigation](#3d-preview-navigation)
4. [Rendering](#rendering)
5. [Scene Graph Explorer](#scene-graph-explorer)
6. [Inspector Panel](#inspector-panel)
7. [Saving and Exporting](#saving-and-exporting)
8. [Settings and Preferences](#settings-and-preferences)
9. [Keyboard Shortcuts](#keyboard-shortcuts)
10. [Supported Formats and Features](#supported-formats-and-features)
11. [Troubleshooting](#troubleshooting)

---

## Getting Started

Launch RayLoom to see the main window divided into three areas:

- **Left sidebar** -- Scene Graph Explorer showing scene hierarchy
- **Center** -- 3D preview and rendered image viewer
- **Right panel** -- Inspector for editing selected node properties

The first step is to load a scene file. Use **File > Load Scene** or press **Cmd+O**.

---

## Loading Scenes

### PBRT Scene Files

RayLoom reads PBRT v4 `.pbrt` scene files. Use **File > Load Scene...** (Cmd+O) to open a file browser. After selecting a file, the parser loads geometry, materials, lights, and camera settings. A progress indicator appears during loading.

If the scene references external assets (textures, PLY meshes), RayLoom may ask for folder access to the scene directory so it can locate those files.

### glTF / GLB Import

Use **File > Import glTF...** (Cmd+Shift+O) to import glTF 2.0 files (`.gltf` or `.glb`). The importer converts glTF geometry, materials, and lights into the internal PBRT representation. After import, a summary of the conversion is available in the Scene Stats dialog.

### Loom Binary Format

RayLoom can also open `.loom` files, a compact binary scene format designed for fast loading. These files are self-contained with all geometry, materials, and embedded textures. See [Saving and Exporting](#saving-and-exporting) for how to create them.

---

## 3D Preview Navigation

After loading a scene, an interactive SceneKit 3D preview appears in the center pane. This preview lets you explore the scene from any angle before committing to a full render.

### Mouse Controls

| Action | Control |
|--------|---------|
| **Orbit** | Left-click and drag |
| **Pan** | Right-click and drag, or Option + left-click and drag |
| **Zoom** | Scroll wheel (mouse) or two-finger scroll (trackpad) |
| **Pinch zoom** | Pinch gesture on trackpad |

### Orbit

Click and drag with the left mouse button to orbit the camera around the current pivot point (the look-at target). Horizontal movement rotates the camera around the vertical axis (azimuth); vertical movement tilts it up and down (elevation). Elevation is clamped to prevent flipping past the poles.

### Pan

Right-drag or Option+left-drag to slide the camera sideways and vertically without changing the viewing direction. Pan speed scales proportionally with distance from the scene so it feels consistent at any zoom level.

### Zoom

Scroll the mouse wheel or use a two-finger trackpad scroll to move closer to or farther from the pivot point. Pinch gestures on the trackpad also zoom. There is a minimum distance to prevent the camera from collapsing into the pivot.

### Frame All

Press **F** on the keyboard or click the frame-all button (the expand arrows icon in the top-right corner of the preview) to automatically reposition the camera so the entire scene fits in view. The camera smoothly animates to the new position over 0.5 seconds.

### Camera Sync

When you move the camera in the 3D preview, the PBRT camera updates to match. This means that when you hit **Render**, the rendered image will show exactly what you see in the preview. The sync is debounced (0.3 seconds) to avoid excessive updates during continuous dragging.

Camera movements in the preview are fully undoable -- use **Cmd+Z** to undo and **Cmd+Shift+Z** to redo.

### Preview / Render Toggle

A segmented control in the top-right corner of the center pane lets you switch between the **Preview** (interactive 3D) and the **Render** (final ray-traced image). After rendering, the toggle switches to the rendered view automatically.

---

## Rendering

### Render Controls

The left sidebar contains the render settings below the scene graph:

- **Resolution** -- Choose a preset (720p, 1080p, 2K, 4K) or enter a custom width and height
- **Samples Per Pixel** -- Higher values produce cleaner images but take longer. Adjustable via text field or stepper (step size: 16)
- **Engine** -- Choose between **GPU** (Metal compute, recommended) or **CPU**
- **Integrator Override** -- Use the scene default, or force Path, SimplePath, Ambient Occlusion, or SPPM where available
- **Max Bounce Depth** -- Maximum number of light bounces per path (default: 5)

### Starting a Render

Click the blue **Render Scene** button (play icon) to begin. During rendering:

- A progress bar shows completion percentage
- The current sample count is displayed (e.g., "128 / 256 spp")
- Elapsed time is shown in HH:MM format
- The render button turns red and becomes a **Stop** button

Click **Stop** to cancel a render in progress. The partial result is kept.

### Render Engine

- **GPU (Metal)** -- Uses the wavefront path tracer with 15 Metal compute kernels. This is significantly faster on Apple Silicon and is the recommended engine.
- **CPU** -- Uses a simpler direct-lighting integrator. Useful as a fallback if the GPU path has issues.

---

## Scene Graph Explorer

The left sidebar shows a hierarchical view of the loaded scene. Nodes are organized by type:

| Icon | Color | Node Type |
|------|-------|-----------|
| Camera | Blue | Camera settings |
| Lightbulb | Yellow | Light sources |
| Cube | -- | Geometry / primitives |
| Palette | Pink | Materials |
| AQI | Purple | Participating media |

Click any node to select it. The right-side inspector panel updates to show the selected node's properties. The scene graph is read-only -- editing is done through the inspector.

---

## Inspector Panel

Toggle the inspector panel with **Cmd+Option+I** or the sidebar button in the toolbar. The inspector shows editable properties for the selected node.

### Camera Editing

When the camera node is selected, the inspector shows:

**Position (Eye)**
- X, Y, Z coordinates of the camera position
- Adjustable with sliders (-1000 to 1000) or text fields

**Look At (Target)**
- X, Y, Z coordinates of the point the camera looks at
- Adjustable with sliders (-1000 to 1000) or text fields

**Projection** (perspective cameras only)
- **Field of View** -- Vertical FOV in degrees (1 to 170)
- **Lens Radius** -- Controls depth of field blur amount (0 = sharp everywhere)
- **Focal Distance** -- Distance at which objects are in perfect focus

Changes update the 3D preview in real time.

### Light Editing

When a light node is selected, the inspector shows properties depending on the light type:

**Position** (point, spot, projection, goniometric lights)
- X, Y, Z coordinates (-1000 to 1000)

**Direction** (distant, spot lights)
- X, Y, Z direction vector (-1 to 1)

**Color / Intensity**
- R, G, B intensity values (0 to 100)

**Spot Light Cone** (spot lights only)
- Total Width -- Full cone angle in degrees (0 to 180)
- Falloff Start -- Inner cone angle where falloff begins (0 to 180)

**Projection Light** (projection lights only)
- FOV in degrees (1 to 170)

### Material Editing

When a material node is selected, the inspector shows all material properties as key-value pairs. Color properties (like reflectance or albedo) display a color swatch and can be edited with a color picker. Non-color properties are displayed read-only.

### Undo / Redo

All inspector edits support full undo and redo:
- **Cmd+Z** -- Undo the last change
- **Cmd+Shift+Z** -- Redo

Continuous changes (like dragging a slider) are grouped into a single undo step after a short debounce period.

---

## Saving and Exporting

### Save Rendered Image

After rendering, use **File > Save Image...** (Cmd+S) to export the result. A format selector in the save dialog offers:

| Format | Extension | Description |
|--------|-----------|-------------|
| PNG | `.png` | Standard lossless image, 8-bit per channel |
| OpenEXR | `.exr` | HDR format preserving full dynamic range |
| TIFF | `.tiff` | Lossless format with wide compatibility |

### Export as Loom

Use **File > Export as Loom...** (Cmd+Shift+E) to save the current scene in the Loom binary format. This is a self-contained file that includes all geometry, materials, and embedded texture data. Loom files load significantly faster than parsing PBRT text files, making them useful for caching frequently used scenes.

This option is only available when a PBRT scene (not a glTF import) is loaded.

---

## Settings and Preferences

Open **Settings** (Cmd+,) to configure defaults across five tabs:

### System

- **Render Engine** -- Default engine for new renders (CPU or GPU)
- **Accelerator** -- Acceleration structure type (BVH recommended; KD-Tree is not supported)

### Film

- **Film Type** -- RGB (supported), GBuffer, or Spectral (latter two not yet supported)
- **Resolution** -- Default render width and height
- **Exposure** -- Tone mapping exposure slider (0.1 to 5.0)

### Camera

- **Camera Type** -- Default camera type (Perspective recommended)
- **Field of View** -- Default vertical FOV (10 to 150 degrees)
- **Lens Radius** -- Default depth of field
- **Focal Distance** -- Default focus distance

### Sampler

- **Sampler Type** -- Scene default, Independent, Halton, Sobol, Padded Sobol, z-Sobol, PMJ02BN, Stratified
- **Samples Per Pixel** -- Default sample count (1 to 4096)

### Integrator

- **Integrator Type** -- Path, SimplePath, SPPM, BDPT; LightPath maps to GPU BDPT, MLT maps to SPPM
- **Max Bounce Depth** -- Default maximum bounces (1 to 100)

Settings marked as "not supported" are parsed but fall back to supported alternatives.

---

## Keyboard Shortcuts

### Global

| Shortcut | Action |
|----------|--------|
| Cmd+O | Load PBRT scene file |
| Cmd+Shift+O | Import glTF / GLB file |
| Cmd+S | Save rendered image |
| Cmd+Shift+E | Export scene as Loom binary |
| Cmd+Option+I | Toggle inspector panel |
| Cmd+Shift+S | Open scene statistics dialog |
| Cmd+Z | Undo |
| Cmd+Shift+Z | Redo |
| Cmd+, | Open Settings |

### 3D Preview

| Shortcut | Action |
|----------|--------|
| F | Frame all -- fit entire scene in view |
| Left-drag | Orbit camera |
| Right-drag | Pan camera |
| Option+left-drag | Pan camera (alternative) |
| Scroll wheel | Zoom in/out |
| Trackpad pinch | Zoom in/out |

---

## Supported Formats and Features

### Geometry

Sphere, cylinder, disk, triangle mesh, PLY mesh, bilinear mesh, cone, paraboloid, hyperboloid, curve/bezier.

### Materials

Diffuse/matte, mirror, glass/dielectric, thin dielectric, metal/conductor, coated diffuse, coated conductor, hair, mix.

### Lights

Point, distant, spot, goniometric, projection, infinite (constant), image-based infinite (HDR environment maps).

### Textures

Constant, image map (with MIP mapping), scale, checkerboard, bilerp. GPU texture cache up to 768 MB.

### Cameras

Perspective (with depth of field and motion blur), orthographic, spherical equal-area/equirectangular.

### Samplers

Independent, Halton, Sobol, padded Sobol, z-Sobol, PMJ02BN, and Stratified are parsed. Advanced sampler variants are CPU samplers; GPU rendering keeps its native sampler path and approximates non-independent sampler families, including surface BSDF/direct-light sampling. RayLoom shows a render warning for this on GPU paths; use Independent when exact GPU sampler selection matters.

### Media

Homogeneous participating media with delta tracking. Uniform grid, RGB grid, cloud-derived dense grids, and densified NanoVDB-style volumes are supported with remaining PBRT parity caveats.

### Known Limitations

- Full PBRT BSSRDF subsurface scattering; current subsurface is a spectral layered approximation
- True geometric displacement; bump and normal mapping are supported
- Ptex and arbitrary uv texture support
- GPU realistic-camera lens tracing; CPU realistic-camera tracing exists
- Source-identical MLT, LightPath, SimpleVolPath, and BDPT endpoint/media parity
- Exact PBRT PMJ02BN table, Owen scrambling, and GPU sampler-packet parity
- Sparse NanoVDB traversal parity; loaded grids are currently densified
- NURBS parity refinement; current support is a compatibility tessellation path

---

## Troubleshooting

### Black or missing render

- Ensure the GPU engine is selected (CPU has limited light transport)
- Check that the scene has lights -- scenes without lights will render black
- Increase max bounce depth for scenes with glass or mirrors

### Scene won't load

- Verify the `.pbrt` file is PBRT v4 format
- If the scene references external files (textures, PLY), grant folder access when prompted
- Check the console for parser warnings

### Preview doesn't match render

- The 3D preview uses SceneKit approximations -- reflections, caustics, and volumetric effects only appear in the final render
- Camera position is synchronized, so viewing angles will match

### Slow rendering

- Reduce resolution or samples per pixel for faster iteration
- Use the GPU engine for significantly better performance on Apple Silicon
- Lower max bounce depth if the scene doesn't need deep light transport

### GPU not available

- RayLoom requires a Metal-compatible GPU. If your system doesn't have one, use the CPU engine as a fallback.

### Scene Stats dialog

Use **Cmd+Shift+S** to open the Scene Stats dialog for detailed information about the loaded scene including triangle counts, memory usage, and any import warnings from glTF conversion.
