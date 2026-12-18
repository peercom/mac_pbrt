import SwiftUI

// MARK: - Help Data Model

struct HelpSection: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let topics: [HelpTopic]
}

struct HelpTopic: Identifiable {
    let id = UUID()
    let title: String
    let body: String
}

// MARK: - Help Content

enum HelpContent {
    static let sections: [HelpSection] = [
        gettingStarted,
        userInterface,
        renderSettings,
        pbrtFileFormat,
        materials,
        lights,
        shapes,
        textures,
        cameras,
        samplersAndFilters,
        integrators,
        media,
        fileFormats,
        cliReference,
        keyboardShortcuts,
        advancedTopics,
    ]

    // MARK: Getting Started

    static let gettingStarted = HelpSection(
        title: "Getting Started",
        icon: "sparkles",
        topics: [
            HelpTopic(
                title: "Welcome to RayLoom",
                body: """
                RayLoom is a GPU-accelerated physically based renderer for macOS, \
                built on Apple Metal. It implements the PBRT v4 rendering system with \
                full spectral rendering (4-wavelength packets), a wavefront path tracer, \
                and stochastic progressive photon mapping (SPPM).

                All rendering runs on the GPU via Metal compute shaders. The app supports \
                PBRT v4 scene files, glTF 2.0 models, and its own binary Loom format.
                """
            ),
            HelpTopic(
                title: "Opening a Scene",
                body: """
                Use **File > Load Scene** (Cmd+O) to open a PBRT v4 scene file (.pbrt), \
                or **File > Import glTF** (Cmd+Shift+O) for glTF/GLB models. You can also \
                drag a scene file onto the app icon.

                Once loaded, the scene appears in the 3D preview. Switch to the **Render** \
                view using the toolbar toggle to see the path-traced result.
                """
            ),
            HelpTopic(
                title: "Rendering",
                body: """
                Click the **Render** button in the toolbar (or press the play icon) to start \
                a GPU render. The progress bar shows completion, and the status bar displays \
                elapsed time, sample count, and memory usage.

                To stop a render in progress, click the red **Stop** button.

                Adjust **SPP** (samples per pixel) and **Depth** (max bounce depth) in the \
                toolbar or the Inspector's Render tab before starting.
                """
            ),
            HelpTopic(
                title: "Saving Output",
                body: """
                Use **File > Save Image** (Cmd+S) to export the rendered image. Supported \
                output formats:

                - **PNG** — 8-bit LDR with tone mapping applied
                - **EXR** — OpenEXR 32-bit HDR (linear, no tone mapping). Values are in the \
                film's colour space; other spaces than sRGB are named in the file's \
                chromaticities, as pbrt-v4 writes them
                - **HDR** — Radiance RGBE format (linear)
                - **TIFF** — Standard TIFF format

                The format is selected from a dropdown in the save dialog.
                """
            ),
        ]
    )

    // MARK: User Interface

    static let userInterface = HelpSection(
        title: "User Interface",
        icon: "macwindow",
        topics: [
            HelpTopic(
                title: "Window Layout",
                body: """
                The main window has a three-column layout:

                **Left Sidebar** — Scene hierarchy and asset browser with four tabs:
                - **Scene**: Tree view of all objects, cameras, lights, and materials
                - **Cameras**: Lists all camera nodes
                - **Lights**: Lists all light sources
                - **Assets**: Summary statistics (mesh count, triangles, lights, media)

                **Center Viewport** — Toggles between:
                - **3D Preview**: Interactive SceneKit preview of the loaded scene
                - **Render View**: The path-traced output image

                **Right Inspector** — Property panels with five tabs:
                - **Object**: Details of the selected scene node
                - **Material**: Editable material properties and color swatches
                - **Render**: Sampling, depth, and denoiser controls
                - **Camera**: Position, FOV, exposure, and ACES settings
                - **Image**: Resolution, tone mapping, and exposure

                **Toolbar** — File operations, render controls, quality settings, view toggle, \
                and exposure.

                **Status Bar** — Render state indicator, integrator name, sample progress, \
                elapsed time, resolution, device, and memory usage.
                """
            ),
            HelpTopic(
                title: "3D Preview",
                body: """
                The interactive 3D preview uses SceneKit to display a real-time visualization \
                of the loaded scene.

                **Controls:**
                - **Left-drag**: Orbit the camera around the scene
                - **Option+Left-drag**: Pan the camera
                - **Right-drag**: Pan the camera
                - **Scroll wheel / Trackpad scroll**: Zoom in and out
                - **Pinch gesture**: Zoom (trackpad)

                Selected objects are highlighted with an orange emission glow. Use the \
                **3D / Render** segmented control in the toolbar to switch views.
                """
            ),
            HelpTopic(
                title: "Scene Inspector",
                body: """
                Click any node in the left sidebar's scene tree to inspect it. The Object tab \
                in the right inspector shows:

                - Node name and type (mesh, camera, light, material)
                - Read-only properties (position, material parameters)
                - Child nodes

                The Material tab shows editable color swatches for materials that support \
                RGB color editing. Changes are applied to the cached scene and take effect \
                on the next render.
                """
            ),
            HelpTopic(
                title: "Scene Statistics",
                body: """
                Open **File > Scene Stats** (Cmd+Shift+S) to view detailed metrics:

                - Object, mesh, and instance counts
                - Triangle and vertex counts
                - Light counts (total, environment, area)
                - Named medium count
                - World bounding box dimensions
                - Estimated geometry and renderer memory
                - Import report (warnings, errors) for glTF files
                """
            ),
        ]
    )

    // MARK: Render Settings

    static let renderSettings = HelpSection(
        title: "Render Settings",
        icon: "slider.horizontal.3",
        topics: [
            HelpTopic(
                title: "Samples Per Pixel (SPP)",
                body: """
                Controls how many ray samples are traced per pixel. Higher values produce \
                cleaner images with less noise, at the cost of longer render times.

                - Set in the toolbar's **SPP** field, the Inspector's Render tab, or \
                Settings > Sampler > Samples Per Pixel.
                - Typical values: 16 (preview), 64-256 (draft), 512-4096 (final).
                - The status bar shows progress as "completed / total" samples.
                """
            ),
            HelpTopic(
                title: "Max Bounce Depth",
                body: """
                The maximum number of light bounces (reflections, refractions, scattering) \
                per ray path. Higher values improve accuracy for complex light transport \
                (glass, mirrors, subsurface scattering) but increase render time.

                - Set in the toolbar's **Depth** field, the Inspector's Render tab, or \
                Settings > Rendering > Max Bounce Depth.
                - PBRT scenes specify their own max depth; use the Settings override to \
                change it without editing the scene file.
                - Typical values: 5 (simple scenes), 10-20 (glass/caustics), up to 100.
                """
            ),
            HelpTopic(
                title: "Denoiser",
                body: """
                The **Denoise** checkbox in the toolbar and Inspector enables GPU-accelerated \
                denoising via Metal Performance Shaders. This reduces noise in renders with \
                low sample counts.

                The denoiser is applied as a post-process after rendering completes.
                """
            ),
            HelpTopic(
                title: "Tone Mapping and Exposure",
                body: """
                RayLoom supports two tone mapping modes, selectable in the toolbar, \
                Inspector Camera/Image tabs, or Settings > Film:

                - **ACES Filmic**: Narkowicz ACES approximation curve. Produces \
                film-like contrast with highlight rolloff. Matches pbrt-v4's \
                `imgtool --acesfilmic`.
                - **Linear Clamp**: Direct clipping to [0,1]. Shows raw linear values.

                **Exposure** is a pre-tonemap multiplier (default 1.0). Increase to \
                brighten dark scenes, decrease for overexposed scenes. Available in the \
                toolbar's EV field and the Inspector.
                """
            ),
            HelpTopic(
                title: "Output Color Spaces",
                body: """
                The output color space is determined by the scene's Film directive:

                - **sRGB** (default) — Standard web/display color space
                - **DCI-P3** — Wide-gamut cinema standard
                - **Rec2020** — Ultra-wide-gamut broadcast standard
                - **ACES 2065-1** — Academy Color Encoding System for film production

                The spectral-to-RGB conversion uses CIE XYZ as an intermediate, then \
                transforms to the target color space.
                """
            ),
        ]
    )

    // MARK: PBRT File Format

    static let pbrtFileFormat = HelpSection(
        title: "PBRT Scene File Format",
        icon: "doc.text",
        topics: [
            HelpTopic(
                title: "Overview",
                body: """
                RayLoom reads PBRT v4 scene files (.pbrt). A scene file is a plain-text \
                description of geometry, materials, lights, camera, and render settings.

                The basic structure:

                ```
                Film "spectral" "integer xresolution" [800] "integer yresolution" [600]
                Sampler "halton" "integer pixelsamples" [64]
                Integrator "path" "integer maxdepth" [10]
                Camera "perspective" "float fov" [45]

                WorldBegin
                    # Materials, shapes, lights...
                WorldEnd
                ```

                Lines starting with `#` are comments. Strings are quoted. Parameters \
                follow the pattern `"type name" [value]`.
                """
            ),
            HelpTopic(
                title: "Parameter Syntax",
                body: """
                PBRT parameters use the format `"type name" value`:

                **Scalar types:**
                - `"float roughness" [0.1]` or `"float roughness" 0.1`
                - `"integer maxdepth" [5]`
                - `"bool remaproughness" "true"`

                **Arrays:**
                - `"point3 P" [0 0 0  1 0 0  1 1 0  0 1 0]`
                - `"integer indices" [0 1 2  0 2 3]`
                - `"rgb Kd" [0.8 0.2 0.1]`

                **Spectra:**
                - `"rgb L" [1 1 1]` — RGB triplet
                - `"spectrum eta" "metal-Cu-eta"` — Named spectrum
                - `"blackbody L" [6500 1]` — Blackbody temperature + scale
                - `"spectrum eta" [400 1.5  500 1.48  600 1.46  700 1.44]` — Sampled

                **Textures:**
                - `"texture Kd" "myTexture"` — Reference a named texture
                """
            ),
            HelpTopic(
                title: "Scene Directives",
                body: """
                **Global options** (before WorldBegin):
                - `Film` — Resolution, output color space, filter
                - `Camera` — Camera type and parameters
                - `Sampler` — Sampling strategy
                - `Integrator` — Rendering algorithm
                - `PixelFilter` — Pixel reconstruction filter
                - `Transform` / `LookAt` — Camera transform

                **World block** (between WorldBegin/WorldEnd):
                - `Shape` — Geometry primitives
                - `Material` / `MakeNamedMaterial` / `NamedMaterial` — Materials
                - `Texture` — Named texture definitions
                - `LightSource` / `AreaLightSource` — Lights
                - `MakeNamedMedium` / `MediumInterface` — Participating media
                - `AttributeBegin` / `AttributeEnd` — Scope transforms and materials
                - `ObjectBegin` / `ObjectEnd` / `ObjectInstance` — Instancing
                - `Include` — Include another .pbrt file
                - `Translate` / `Rotate` / `Scale` / `ConcatTransform` — Transforms
                """
            ),
            HelpTopic(
                title: "Example Scene",
                body: """
                A minimal Cornell Box scene:

                ```
                Film "spectral"
                    "integer xresolution" [512]
                    "integer yresolution" [512]
                Sampler "halton" "integer pixelsamples" [64]
                Integrator "path" "integer maxdepth" [10]

                LookAt 278 273 -800  278 273 0  0 1 0
                Camera "perspective" "float fov" [37.5]

                WorldBegin

                # White diffuse material
                MakeNamedMaterial "white"
                    "string type" "diffuse"
                    "rgb reflectance" [0.73 0.73 0.73]

                # Floor
                AttributeBegin
                    NamedMaterial "white"
                    Shape "trianglemesh"
                        "integer indices" [0 1 2  0 2 3]
                        "point3 P" [
                            552.8 0 0
                            0 0 0
                            0 0 559.2
                            549.6 0 559.2
                        ]
                AttributeEnd

                # Area light on ceiling
                AttributeBegin
                    AreaLightSource "diffuse" "rgb L" [17 12 4]
                    Shape "trianglemesh"
                        "integer indices" [0 1 2  0 2 3]
                        "point3 P" [
                            343 548.7 227
                            213 548.7 227
                            213 548.7 332
                            343 548.7 332
                        ]
                AttributeEnd

                WorldEnd
                ```
                """
            ),
        ]
    )

    // MARK: Materials

    static let materials = HelpSection(
        title: "Materials",
        icon: "paintpalette",
        topics: [
            HelpTopic(
                title: "Diffuse / Matte",
                body: """
                Lambertian diffuse reflection. The most basic material.

                ```
                Material "diffuse"
                    "rgb reflectance" [0.8 0.2 0.1]
                ```

                Parameters:
                - `reflectance` (rgb/spectrum/texture) — Surface color. Default: [0.5 0.5 0.5]
                - `sigma` (float/texture) — Oren-Nayar roughness in degrees. Default: 0
                """
            ),
            HelpTopic(
                title: "Conductor / Metal",
                body: """
                Metallic reflection with complex index of refraction.

                ```
                Material "conductor"
                    "spectrum eta" "metal-Cu-eta"
                    "spectrum k" "metal-Cu-k"
                    "float uroughness" [0.01]
                    "float vroughness" [0.01]
                ```

                Parameters:
                - `eta` (spectrum) — Real part of index of refraction
                - `k` (spectrum) — Imaginary part (extinction coefficient)
                - `reflectance` (rgb) — Alternative to eta/k for simple metals
                - `uroughness`, `vroughness` (float/texture) — Microfacet roughness
                - `remaproughness` (bool) — Remap roughness to alpha. Default: true

                Named spectra for common metals: `metal-Cu-eta`, `metal-Au-eta`, \
                `metal-Ag-eta`, `metal-Al-eta`, etc.
                """
            ),
            HelpTopic(
                title: "Dielectric / Glass",
                body: """
                Transparent material with reflection and refraction.

                ```
                Material "dielectric"
                    "float eta" [1.5]
                    "float uroughness" [0.0]
                ```

                Parameters:
                - `eta` (float/spectrum) — Index of refraction. Default: 1.5
                - `uroughness`, `vroughness` (float/texture) — Microfacet roughness. 0 = perfect glass.
                - `remaproughness` (bool) — Default: true

                `thindielectric` is a variant for thin sheets (windows, bubbles) that \
                does not refract but attenuates transmitted light:

                ```
                Material "thindielectric" "float eta" [1.5]
                ```
                """
            ),
            HelpTopic(
                title: "Coated Conductor",
                body: """
                A conductor base with a dielectric clearcoat layer. Good for lacquered \
                metals, car paint, polished surfaces.

                ```
                Material "coatedconductor"
                    "spectrum conductor.eta" "metal-Cu-eta"
                    "spectrum conductor.k" "metal-Cu-k"
                    "float conductor.uroughness" [0.01]
                    "float interface.eta" [1.5]
                    "float interface.uroughness" [0.02]
                ```

                Parameters:
                - Conductor base: `conductor.eta`, `conductor.k`, \
                `conductor.uroughness`, `conductor.vroughness`
                - Coat interface: `interface.eta`, `interface.uroughness`, \
                `interface.vroughness`
                - `thickness` (float) — Coat layer thickness
                - `albedo` (rgb) — Coat absorption color
                - `g` (float) — Phase function anisotropy
                """
            ),
            HelpTopic(
                title: "Coated Diffuse",
                body: """
                A diffuse base with a dielectric clearcoat. Simulates plastic, varnished \
                wood, wet surfaces.

                ```
                Material "coateddiffuse"
                    "rgb reflectance" [0.8 0.2 0.1]
                    "float interface.eta" [1.5]
                    "float interface.uroughness" [0.05]
                ```

                Parameters:
                - `reflectance` (rgb/spectrum/texture) — Diffuse base color
                - `interface.eta`, `interface.uroughness`, `interface.vroughness` — Coat
                - `thickness`, `albedo`, `g` — Coat absorption
                """
            ),
            HelpTopic(
                title: "Plastic",
                body: """
                A simple glossy plastic model (diffuse + specular).

                ```
                Material "plastic"
                    "rgb Kd" [0.8 0.2 0.1]
                    "rgb Ks" [0.5 0.5 0.5]
                    "float roughness" [0.1]
                ```

                Parameters:
                - `Kd` (rgb/texture) — Diffuse reflectance
                - `Ks` (rgb/texture) — Specular reflectance
                - `roughness` (float/texture) — Microfacet roughness
                - `remaproughness` (bool) — Default: true
                """
            ),
            HelpTopic(
                title: "Mirror",
                body: """
                Perfect specular reflection.

                ```
                Material "mirror" "rgb Kr" [0.95 0.95 0.95]
                ```

                Parameters:
                - `Kr` (rgb/spectrum) — Reflectance. Default: [0.9 0.9 0.9]
                """
            ),
            HelpTopic(
                title: "Subsurface",
                body: """
                Subsurface scattering using the Christensen-Burley diffusion model. \
                Good for skin, wax, marble, milk.

                ```
                Material "subsurface"
                    "rgb reflectance" [0.8 0.6 0.5]
                    "rgb mfp" [1.0 0.5 0.25]
                    "float eta" [1.3]
                    "float scale" [0.01]
                ```

                Parameters:
                - `reflectance` (rgb) — Surface reflectance
                - `mfp` (rgb) — Mean free path (scattering distance per channel)
                - `eta` (float) — Index of refraction
                - `uroughness`, `vroughness` (float) — Surface roughness
                - `scale` (float) — Scales the mean free path
                """
            ),
            HelpTopic(
                title: "Diffuse Transmission",
                body: """
                Lambertian reflection and transmission. Good for thin translucent surfaces \
                like leaves, paper, lampshades.

                ```
                Material "diffusetransmission"
                    "rgb reflectance" [0.3 0.5 0.2]
                    "rgb transmittance" [0.1 0.3 0.05]
                ```

                Parameters:
                - `reflectance` (rgb) — Front-side diffuse color
                - `transmittance` (rgb) — Back-side transmitted color
                - `scale` (float) — Overall scale factor
                """
            ),
            HelpTopic(
                title: "Hair",
                body: """
                Physically based hair/fur fiber scattering model.

                ```
                Material "hair"
                    "float eumelanin" [1.3]
                    "float betam" [0.3]
                    "float betan" [0.3]
                ```

                Parameters:
                - `sigma_a` (rgb) — Absorption coefficient (direct)
                - `color` (rgb) — Hair color (converted to sigma_a internally)
                - `eumelanin`, `pheomelanin` (float) — Melanin pigment amounts
                - `eta` (float) — Index of refraction. Default: 1.55
                - `betam`, `betan` (float) — Longitudinal/azimuthal roughness
                - `alpha` (float) — Scale tilt angle in degrees
                """
            ),
            HelpTopic(
                title: "Mix Material",
                body: """
                Blends between two named materials.

                ```
                MakeNamedMaterial "matA" "string type" "diffuse"
                    "rgb reflectance" [1 0 0]
                MakeNamedMaterial "matB" "string type" "conductor"
                    "spectrum eta" "metal-Au-eta"
                    "spectrum k" "metal-Au-k"

                Material "mix"
                    "string materials" ["matA" "matB"]
                    "float amount" [0.5]
                ```

                Parameters:
                - `materials` (string array) — Two named material references
                - `amount` (float/texture) — Blend factor: 0 = first, 1 = second
                """
            ),
            HelpTopic(
                title: "Bump Mapping",
                body: """
                Any material can have a bump map applied via a displacement texture. \
                The renderer computes perturbed normals using finite differences on a \
                height-map texture.

                ```
                Texture "bumpTex" "float" "imagemap"
                    "string filename" "bump.png"
                Material "diffuse"
                    "rgb reflectance" [0.5 0.5 0.5]
                    "texture displacement" "bumpTex"
                ```

                The `displacement` parameter accepts any float texture.
                """
            ),
        ]
    )

    // MARK: Lights

    static let lights = HelpSection(
        title: "Lights",
        icon: "lightbulb",
        topics: [
            HelpTopic(
                title: "Point Light",
                body: """
                An omnidirectional point light source.

                ```
                LightSource "point"
                    "point3 from" [0 10 0]
                    "rgb I" [100 100 100]
                ```

                Parameters:
                - `from` (point3) — World-space position
                - `I` (rgb/spectrum) — Intensity
                - `power` (rgb/spectrum) — Total emitted power (I = power / 4pi)
                - `scale` (float) — Intensity multiplier
                """
            ),
            HelpTopic(
                title: "Distant Light",
                body: """
                A directional light from infinitely far away (sunlight).

                ```
                LightSource "distant"
                    "point3 from" [0 0 0]
                    "point3 to" [0 -1 0]
                    "rgb L" [1.5 1.5 1.2]
                ```

                Parameters:
                - `from`, `to` (point3) — Define the light direction (from -> to)
                - `L` (rgb/spectrum) — Radiance
                - `illuminance` (float) — Target illuminance in lux
                - `scale` (float) — Multiplier
                """
            ),
            HelpTopic(
                title: "Spot Light",
                body: """
                A cone-shaped spotlight.

                ```
                LightSource "spot"
                    "point3 from" [0 5 0]
                    "point3 to" [0 0 0]
                    "rgb I" [500 500 500]
                    "float coneangle" [30]
                    "float conedeltaangle" [5]
                ```

                Parameters:
                - `from`, `to` (point3) — Position and target
                - `I` (rgb/spectrum) — Intensity
                - `power` (rgb/spectrum) — Total power (I = power / solid angle)
                - `coneangle` or `totalwidth` (float) — Outer cone angle in degrees
                - `conedeltaangle` or `falloffstart` (float) — Inner cone / falloff
                """
            ),
            HelpTopic(
                title: "Environment Light (Infinite)",
                body: """
                An omnidirectional environment light, optionally with an HDR image map.

                ```
                LightSource "infinite"
                    "string filename" "environment.exr"
                    "rgb L" [1 1 1]
                ```

                Without a filename, emits uniform radiance in all directions. With a \
                filename, uses PBRT v4's square equal-area HDR environment map convention \
                (EXR or HDR format).

                Parameters:
                - `filename` (string) — HDR environment map path
                - `L` (rgb/spectrum) — Radiance scale
                - `power` (rgb/spectrum) — Total emitted power
                - `scale` (float) — Multiplier
                """
            ),
            HelpTopic(
                title: "Image Infinite Light",
                body: """
                An environment light that always requires an HDR image. Supports optional \
                portal geometry for importance sampling through windows.

                ```
                LightSource "imageinfinite"
                    "string filename" "sky.exr"
                    "point3 portal" [
                        0 0 0  2 0 0  2 2 0  0 2 0
                    ]
                ```

                Parameters:
                - `filename` (string) — Required HDR environment map
                - `L` (rgb) — Radiance scale
                - `portal` (point3 array) — Four vertices of a portal quad

                Portal sampling uses 50/50 MIS between the portal quad and the \
                environment map's CDF-based sampling.
                """
            ),
            HelpTopic(
                title: "Area Lights",
                body: """
                Any shape can be an area light by attaching an AreaLightSource directive:

                ```
                AttributeBegin
                    AreaLightSource "diffuse" "rgb L" [10 10 10]
                    Shape "sphere" "float radius" [0.5]
                AttributeEnd
                ```

                Parameters:
                - `L` (rgb/spectrum) — Emitted radiance
                - `power` (rgb/spectrum) — Total power (L = power / (area * pi))
                - `twosided` (bool) — Emit from both sides. Default: false
                - `scale` (float) — Multiplier

                Area lights produce soft shadows proportional to their size.
                """
            ),
            HelpTopic(
                title: "Goniometric and Projection Lights",
                body: """
                **Goniometric light** — intensity varies by direction, defined by an image:

                ```
                LightSource "goniometric"
                    "point3 from" [0 5 0]
                    "string filename" "ies_profile.exr"
                    "rgb I" [100 100 100]
                ```

                **Projection light** — projects a texture like a slide projector:

                ```
                LightSource "projection"
                    "point3 from" [0 5 0]
                    "string filename" "slide.exr"
                    "float fov" [45]
                ```
                """
            ),
        ]
    )

    // MARK: Shapes

    static let shapes = HelpSection(
        title: "Shapes",
        icon: "cube",
        topics: [
            HelpTopic(
                title: "Triangle Mesh",
                body: """
                The most common shape: an indexed triangle mesh.

                ```
                Shape "trianglemesh"
                    "integer indices" [0 1 2  0 2 3]
                    "point3 P" [0 0 0  1 0 0  1 1 0  0 1 0]
                    "normal3 N" [0 0 1  0 0 1  0 0 1  0 0 1]
                    "point2 uv" [0 0  1 0  1 1  0 1]
                ```

                Parameters:
                - `indices` (integer array) — Triangle vertex indices (3 per triangle)
                - `P` (point3 array) — Vertex positions
                - `N` (normal3 array) — Per-vertex normals (optional; auto-computed if missing)
                - `uv` (point2/float array) — Texture coordinates (optional)

                If normals are not provided, the renderer computes area-weighted per-vertex \
                normals from face geometry.
                """
            ),
            HelpTopic(
                title: "PLY Mesh",
                body: """
                Load a triangle mesh from a PLY file:

                ```
                Shape "plymesh" "string filename" "model.ply"
                ```

                Supports ASCII and binary PLY formats with vertex positions, normals, \
                texture coordinates, and face indices.
                """
            ),
            HelpTopic(
                title: "Sphere",
                body: """
                An analytic sphere centered at the origin (use transforms to position).

                ```
                Shape "sphere" "float radius" [1.0]
                ```

                Parameters:
                - `radius` (float) — Sphere radius. Default: 1
                - `zmin`, `zmax` (float) — Clip to partial sphere
                - `phimax` (float) — Partial sphere sweep angle in degrees

                Spheres can be tessellated to triangle meshes in Settings > Geometry. \
                This is recommended for large enclosing spheres used as backdrops.
                """
            ),
            HelpTopic(
                title: "Other Analytic Shapes",
                body: """
                **Cylinder:**
                ```
                Shape "cylinder" "float radius" [1] "float zmin" [-1] "float zmax" [1]
                ```

                **Disk:**
                ```
                Shape "disk" "float radius" [1] "float height" [0]
                    "float innerradius" [0]
                ```

                **Cone:**
                ```
                Shape "cone" "float radius" [1] "float height" [1]
                ```

                **Paraboloid:**
                ```
                Shape "paraboloid" "float radius" [1] "float zmin" [0] "float zmax" [1]
                ```

                **Hyperboloid:**
                ```
                Shape "hyperboloid" "point3 p1" [0 0 0] "point3 p2" [1 1 1]
                ```

                All analytic shapes support `phimax` for partial sweeps. Position them \
                using Transform directives (Translate, Rotate, Scale).
                """
            ),
            HelpTopic(
                title: "Curves",
                body: """
                Bezier curves for hair, grass, wires:

                ```
                Shape "curve"
                    "string type" "flat"
                    "point3 P" [0 0 0  0 1 0  0 2 0.5  0 3 0]
                    "float width0" [0.01]
                    "float width1" [0.005]
                ```

                Parameters:
                - `type` — "flat", "ribbon", or "cylinder"
                - `N` (normal array) — For "ribbon": the ribbon's facing at each segment end \
                (one more normal than segments)
                - `P` (point3 array) — Control points (4 per cubic Bezier segment)
                - `width0`, `width1` (float) — Start/end widths
                - `splitdepth` (integer) — Subdivision level
                """
            ),
            HelpTopic(
                title: "Bilinear Mesh and Loop Subdivision",
                body: """
                **Bilinear mesh** — A grid of bilinear patches, tessellated to triangles:

                ```
                Shape "bilinearmesh"
                    "integer nu" [4] "integer nv" [4]
                    "point3 P" [...]
                ```

                **Loop subdivision** — Applies Loop subdivision to a base mesh:

                ```
                Shape "loopsubdiv"
                    "string filename" "base.ply"
                    "integer nlevels" [3]
                ```

                Both are converted to triangle meshes during scene loading.
                """
            ),
        ]
    )

    // MARK: Textures

    static let textures = HelpSection(
        title: "Textures",
        icon: "photo",
        topics: [
            HelpTopic(
                title: "Defining Textures",
                body: """
                Textures are defined with the `Texture` directive and referenced by name \
                in material parameters:

                ```
                Texture "myTex" "spectrum" "imagemap"
                    "string filename" "diffuse.png"

                Material "diffuse"
                    "texture reflectance" "myTex"
                ```

                The second argument is the return type: `"spectrum"` (color) or \
                `"float"` (scalar). The third is the texture type.
                """
            ),
            HelpTopic(
                title: "Image Map",
                body: """
                Loads a texture from an image file (PNG, EXR, HDR, JPG, TIFF).

                ```
                Texture "diffTex" "spectrum" "imagemap"
                    "string filename" "texture.png"
                    "float uscale" [1]
                    "float vscale" [1]
                    "float scale" [1.0]
                ```

                Parameters:
                - `filename` (string) — Image file path (relative to scene file)
                - `uscale`, `vscale` (float) — UV tiling factors
                - `scale` (float) — Value multiplier
                - `udelta`, `vdelta` (float) — UV offset

                The GPU texture cache holds up to 768 MB of decoded textures. Oversized \
                textures can be capped via Settings > Rendering > Max Texture Size.
                """
            ),
            HelpTopic(
                title: "Procedural Textures",
                body: """
                **Constant** — A uniform value:
                ```
                Texture "grey" "spectrum" "constant" "rgb value" [0.5 0.5 0.5]
                Texture "half" "float" "constant" "float value" [0.5]
                ```

                **Checkerboard** — Alternating tiles:
                ```
                Texture "check" "spectrum" "checkerboard"
                    "rgb tex1" [1 1 1]
                    "rgb tex2" [0 0 0]
                    "float uscale" [8]
                    "float vscale" [8]
                ```

                **Scale** — Multiplies a texture by a factor:
                ```
                Texture "scaled" "spectrum" "scale"
                    "texture tex" "baseTex"
                    "float scale" [2.0]
                ```

                **Mix** — Blends two textures:
                ```
                Texture "blended" "spectrum" "mix"
                    "texture tex1" "texA"
                    "texture tex2" "texB"
                    "float amount" [0.5]
                ```
                """
            ),
        ]
    )

    // MARK: Cameras

    static let cameras = HelpSection(
        title: "Cameras",
        icon: "camera",
        topics: [
            HelpTopic(
                title: "Perspective Camera",
                body: """
                Standard perspective projection (most common).

                ```
                LookAt 0 5 -10  0 0 0  0 1 0
                Camera "perspective"
                    "float fov" [45]
                    "float lensradius" [0.05]
                    "float focaldistance" [10]
                ```

                Parameters:
                - `fov` (float) — Vertical field of view in degrees. Default: 90
                - `lensradius` (float) — Lens aperture for depth of field. 0 = pinhole
                - `focaldistance` (float) — Focal plane distance

                Use `LookAt eye_x eye_y eye_z target_x target_y target_z up_x up_y up_z` \
                to position the camera.
                """
            ),
            HelpTopic(
                title: "Orthographic Camera",
                body: """
                Parallel projection (no perspective foreshortening).

                ```
                Camera "orthographic"
                    "float screenwindow" [-1 1 -1 1]
                ```

                Parameters:
                - `screenwindow` (float[4]) — Visible region [left right bottom top]
                - `lensradius`, `focaldistance` (float) — Depth of field
                """
            ),
            HelpTopic(
                title: "Spherical Camera",
                body: """
                360-degree camera for environment maps. PBRT v4's default mapping is \
                equal-area; equirectangular can be requested explicitly.

                ```
                Camera "spherical"
                Camera "spherical" "string mapping" ["equirectangular"]
                ```

                Captures the full sphere of directions. Useful for generating environment \
                maps or VR content.
                """
            ),
            HelpTopic(
                title: "Motion Blur",
                body: """
                All camera types support motion blur via shutter timing:

                ```
                Camera "perspective"
                    "float fov" [45]
                    "float shutteropen" [0.0]
                    "float shutterclose" [1.0]
                ```

                Objects with animated transforms will be blurred across the shutter interval.
                """
            ),
        ]
    )

    // MARK: Samplers & Filters

    static let samplersAndFilters = HelpSection(
        title: "Samplers and Filters",
        icon: "grid.circle",
        topics: [
            HelpTopic(
                title: "Samplers",
                body: """
                Samplers generate the random (or quasi-random) numbers used for ray \
                directions, light sampling, and material scattering.

                Omitted `Sampler` directives use PBRT v4's default z-Sobol sampler \
                with 16 samples per pixel. Scene files can also request `independent`, \
                `halton`, `sobol`, `paddedsobol`, `zsobol`, `pmj02bn`, or `stratified`.

                **z-Sobol** (scene default):
                ```
                Sampler "zsobol" "integer pixelsamples" [64]
                ```
                Low-discrepancy Sobol-style samples with PBRT-shaped pixel sample handling.

                **Halton**:
                ```
                Sampler "halton" "integer pixelsamples" [64]
                ```
                Low-discrepancy quasi-random sequence. Converges faster than pure random.

                **Independent**:
                ```
                Sampler "independent" "integer pixelsamples" [64]
                ```
                Uniform random samples. Simple but slower to converge.

                **Sobol**:
                ```
                Sampler "sobol" "integer pixelsamples" [64]
                ```
                Low-discrepancy Sobol samples with deterministic per-pixel scrambling.

                The sampler can be overridden in Settings > Sampler without editing the \
                scene file. GPU renders currently approximate non-independent sampler \
                families beyond the camera and medium paths, including surface BSDF and \
                direct-light samples, and show a setup warning when that matters.
                """
            ),
            HelpTopic(
                title: "Pixel Filters",
                body: """
                Pixel filters control how sub-pixel samples are weighted when \
                reconstructing the final image.

                ```
                PixelFilter "gaussian" "float xradius" [2] "float yradius" [2]
                ```

                Supported filters:

                - **gaussian** — Smooth Gaussian bell curve. Parameters: `xradius`, \
                `yradius`, `alpha` (falloff).
                - **triangle** — Linear falloff. Parameters: `xradius`, `yradius`.
                - **box** — Uniform weight within radius. Parameters: `xradius`, `yradius`.
                - **mitchell** — Mitchell-Netravali filter. Parameters: `xradius`, \
                `yradius`, `B`, `C`.
                - **sinc** — Lanczos windowed sinc. Parameters: `xradius`, `yradius`, `tau`.
                """
            ),
        ]
    )

    // MARK: Integrators

    static let integrators = HelpSection(
        title: "Integrators",
        icon: "rays",
        topics: [
            HelpTopic(
                title: "Path Tracer",
                body: """
                The default GPU wavefront path tracer. Handles all materials, lights, \
                and participating media.

                ```
                Integrator "path" "integer maxdepth" [10]
                ```

                Parameters:
                - `maxdepth` (integer) — Maximum number of bounces per path. Default: 5

                The wavefront architecture dispatches 15 GPU compute kernels per bounce, \
                sorting rays by material type for optimal GPU occupancy. Uses full spectral \
                rendering with 4-wavelength packets and CIE XYZ sensor response.
                """
            ),
            HelpTopic(
                title: "SimplePath (CPU)",
                body: """
                Pedagogical CPU path tracer matching PBRT v4's simplepath integrator \
                family. Useful for reference/debug comparisons with basic sampling.

                ```
                Integrator "simplepath"
                    "integer maxdepth" [5]
                    "bool samplelights" [true]
                    "bool samplebsdf" [true]
                ```

                Parameters:
                - `samplelights` (bool) — Sample lights directly at each surface
                - `samplebsdf` (bool) — Use BSDF sampling for path continuation; false uses uniform direction sampling
                """
            ),
            HelpTopic(
                title: "Ambient Occlusion (CPU)",
                body: """
                CPU visibility integrator matching PBRT v4's ambientocclusion estimator. \
                Useful for fast geometric contact-shadow checks without material or light evaluation.

                ```
                Integrator "ambientocclusion"
                    "bool cossample" [true]
                    "float maxdistance" [inf]
                ```

                Parameters:
                - `cossample` (bool) — Use cosine-weighted hemisphere sampling; false uses uniform hemisphere sampling
                - `maxdistance` (float) — Maximum distance for occlusion rays
                """
            ),
            HelpTopic(
                title: "SPPM (Stochastic Progressive Photon Mapping)",
                body: """
                Photon-based integrator, effective for caustics and difficult light transport.

                ```
                Integrator "sppm"
                    "integer maxdepth" [5]
                    "integer photonsperiteration" [film pixel count]
                    "float radius" [1.0]
                    "integer seed" [0]
                ```

                Parameters:
                - `maxdepth` (integer) — Bounce limit
                - `photonsperiteration` (integer) — Photons traced per pass; omitted values use one photon per film pixel
                - `radius` (float) — Initial photon search radius
                - `alpha` (float) — Radius reduction factor per iteration
                - `seed` (integer) — Sampling seed

                SPPM runs on the GPU using a 5-phase kernel loop. It is automatically \
                selected when scenes request `mlt`, whose Metropolis mutation machinery \
                is not otherwise supported.
                """
            ),
            HelpTopic(
                title: "Integrator Override",
                body: """
                You can override the scene's integrator choice in Settings > Rendering:

                - **Use Scene Default** — Respect the scene file
                - **Path Tracer (GPU)** — Force wavefront path tracing
                - **BDPT (GPU)** — Force the GPU bidirectional path
                - **SimplePath (CPU)** — Force PBRT simplepath-style CPU tracing
                - **Ambient Occlusion (CPU)** — Force PBRT ambient-occlusion-style CPU visibility
                - **SPPM (GPU)** — Force stochastic progressive photon mapping

                `bdpt` uses the GPU bidirectional path. `ambientocclusion` uses \
                the CPU visibility integrator. `lightpath` maps to the GPU BDPT path \
                because it already traces explicit light subpaths. `mlt` maps to SPPM \
                as the closest available caustic-focused alternative.
                """
            ),
        ]
    )

    // MARK: Media

    static let media = HelpSection(
        title: "Participating Media",
        icon: "cloud",
        topics: [
            HelpTopic(
                title: "Homogeneous Medium",
                body: """
                A volume with uniform density (fog, haze, colored glass interior).

                ```
                MakeNamedMedium "fog" "string type" "homogeneous"
                    "rgb sigma_a" [0.01 0.01 0.01]
                    "rgb sigma_s" [0.1 0.1 0.1]
                    "float g" [0.0]
                ```

                Parameters:
                - `sigma_a` (rgb) — Absorption coefficient
                - `sigma_s` (rgb) — Scattering coefficient
                - `g` (float) — Henyey-Greenstein phase function anisotropy \
                (-1 = back, 0 = isotropic, +1 = forward)
                """
            ),
            HelpTopic(
                title: "Grid Medium (Heterogeneous)",
                body: """
                A voxel grid of varying density (smoke, clouds, fire).

                ```
                MakeNamedMedium "smoke" "string type" "uniformgrid"
                    "rgb sigma_a" [0.1 0.1 0.1]
                    "rgb sigma_s" [1.0 1.0 1.0]
                    "float g" [0.0]
                    "integer nx" [64] "integer ny" [64] "integer nz" [64]
                    "float density" [0.0 0.1 0.5 ...]
                    "point3 p0" [-1 -1 -1]
                    "point3 p1" [1 1 1]
                    "float scale" [1.0]
                ```

                Parameters:
                - `sigma_a`, `sigma_s`, `g` — Same as homogeneous
                - `nx`, `ny`, `nz` (integer) — Grid dimensions
                - `density` (float array) — nx * ny * nz density values
                - `p0`, `p1` (point3) — World-space bounding box corners
                - `scale` (float) — Density multiplier

                Uploaded to the GPU as a 3D texture with null-collision delta tracking.
                """
            ),
            HelpTopic(
                title: "Assigning Media",
                body: """
                Use `MediumInterface` to assign media to shape boundaries:

                ```
                MakeNamedMedium "water" "string type" "homogeneous"
                    "rgb sigma_a" [0.1 0.3 0.5]
                    "rgb sigma_s" [0.01 0.01 0.01]

                AttributeBegin
                    MediumInterface "water" ""
                    Material "dielectric" "float eta" [1.33]
                    Shape "sphere" "float radius" [2]
                AttributeEnd
                ```

                The first argument is the interior medium name, the second is the exterior. \
                Use `""` for vacuum/air. Camera media can be set similarly.
                """
            ),
        ]
    )

    // MARK: File Formats

    static let fileFormats = HelpSection(
        title: "File Formats",
        icon: "doc",
        topics: [
            HelpTopic(
                title: "PBRT Scene Files (.pbrt)",
                body: """
                Standard PBRT v4 text scene files. The primary input format.

                Scene files can `Include` other .pbrt files for modularity:
                ```
                Include "geometry/floor.pbrt"
                Include "materials/metals.pbrt"
                ```

                File paths in the scene (textures, PLY meshes, includes) are resolved \
                relative to the scene file's directory.
                """
            ),
            HelpTopic(
                title: "glTF / GLB (.gltf, .glb)",
                body: """
                glTF 2.0 3D models are imported and converted to the internal PBRT scene \
                representation.

                **Supported features:**
                - Meshes with positions, normals, texture coordinates
                - PBR materials (metallic-roughness workflow)
                - Embedded and external textures/images
                - Node hierarchy and transforms
                - Multiple scenes (selects first by default)

                **Limitations:**
                - Animations and skins are parsed but not rendered
                - Some extensions are partially supported

                Use **File > Import glTF** (Cmd+Shift+O) to import.
                """
            ),
            HelpTopic(
                title: "Loom Format (.loom)",
                body: """
                RayLoom's binary scene format for fast loading. A Loom file packages the \
                complete parsed scene (geometry, materials, textures, lights, camera) into \
                a single binary file.

                **Advantages:**
                - Much faster to load than text PBRT files
                - Self-contained (no external file references)
                - Memory-mapped for files over 10 MB

                **Usage:**
                - **Export:** File > Export as Loom (Cmd+Shift+E)
                - **Import:** File > Load Scene (Cmd+O) and select a .loom file

                Loom files are tied to the current app version. Regenerate them after \
                app updates if loading fails.
                """
            ),
            HelpTopic(
                title: "Output Image Formats",
                body: """
                When saving a rendered image (Cmd+S), choose the format from the \
                dropdown in the save dialog:

                - **PNG** — 8-bit per channel, tone-mapped. Best for web and previews.
                - **OpenEXR** — 32-bit float HDR. Preserves full dynamic range for \
                compositing.
                - **Radiance HDR** — RGBE format. Compact HDR for environment maps.
                - **TIFF** — Standard TIFF. Good for print workflows.

                HDR formats (EXR, HDR) store linear values without tone mapping. PNG and \
                TIFF apply the current tone mapping and exposure settings.
                """
            ),
        ]
    )

    // MARK: CLI Reference

    static let cliReference = HelpSection(
        title: "Command-Line Rendering",
        icon: "terminal",
        topics: [
            HelpTopic(
                title: "Headless Rendering",
                body: """
                RayLoom can render scenes from the command line without opening the GUI:

                ```
                ./mac_pbrt --file scene.pbrt --out output.png
                ./mac_pbrt --file scene.pbrt --out output.exr --samples 256
                ./mac_pbrt scene.loom --out render.png
                ```

                The app auto-detects scene files by extension (.pbrt, .gltf, .glb, .loom) \
                when passed as positional arguments or via `--file` / `--import`.
                """
            ),
            HelpTopic(
                title: "CLI Arguments",
                body: """
                **Scene input:**
                - `--file <path>` — Path to scene file
                - `--import <path>` — Alias for --file
                - Positional: Any argument ending in .pbrt, .gltf, .glb, or .loom

                **Output:**
                - `--out <path>` — Output image path. Defaults to the system temporary directory.
                  Extension determines format (.png, .exr)

                **Quality:**
                - `--samples <N>` — Override samples per pixel

                **Diagnostics:**
                - `--import-only` — Parse and validate without rendering
                - `--import-debug` — Verbose glTF import diagnostics

                **Environment variables:**
                - `PBRT_EXPOSURE` — Exposure multiplier for PNG output (default: 1.0)
                - `PBRT_MAX_TEXTURE_SIZE` — Cap texture resolution (e.g., 2048)
                - `PBRT_GPU_TEXTURE_CACHE_MB` — GPU texture cache budget in MB
                """
            ),
        ]
    )

    // MARK: Keyboard Shortcuts

    static let keyboardShortcuts = HelpSection(
        title: "Keyboard Shortcuts",
        icon: "keyboard",
        topics: [
            HelpTopic(
                title: "File Operations",
                body: """
                | Shortcut | Action |
                |----------|--------|
                | Cmd+O | Load Scene (PBRT, Loom, glTF) |
                | Cmd+Shift+O | Import glTF/GLB |
                | Cmd+Shift+B | Import Blender Scene |
                | Cmd+S | Save Image |
                | Cmd+Shift+E | Export as Loom |
                """
            ),
            HelpTopic(
                title: "View and Inspection",
                body: """
                | Shortcut | Action |
                |----------|--------|
                | Cmd+Option+I | Toggle Inspector |
                | Cmd+Shift+S | Scene Statistics |
                """
            ),
        ]
    )

    // MARK: Advanced Topics

    static let advancedTopics = HelpSection(
        title: "Advanced Topics",
        icon: "gearshape.2",
        topics: [
            HelpTopic(
                title: "Spectral Rendering",
                body: """
                RayLoom uses full spectral rendering with 4-wavelength packets. Each ray \
                carries four sampled wavelengths through the scene. This correctly handles:

                - Dispersion through glass (wavelength-dependent refraction)
                - Fluorescence and wavelength-dependent absorption
                - Physically accurate color mixing

                The D65 standard illuminant is used as the reference white point. Spectral \
                values are converted to CIE XYZ using the standard observer functions, then \
                transformed to the output color space (sRGB by default).
                """
            ),
            HelpTopic(
                title: "Light BVH",
                body: """
                RayLoom builds a light bounding volume hierarchy (BVH) for efficient light \
                sampling in scenes with many lights. The BVH clusters lights by spatial \
                proximity and emission cone, enabling importance-sampled light selection.

                For scenes with fewer than ~100 light groups, a linear sampling strategy \
                is used on the GPU, which is adequate and avoids the overhead of BVH \
                traversal.
                """
            ),
            HelpTopic(
                title: "GPU Memory Management",
                body: """
                **Texture Cache**: The GPU texture cache holds decoded textures up to \
                768 MB (configurable via `PBRT_GPU_TEXTURE_CACHE_MB`).

                **Buffer Pool**: Transient render buffers are pooled across frames to \
                reduce allocation overhead.

                **Texture Size Cap**: Set in Settings > Rendering > Max Texture Size. \
                Oversized textures are downscaled via MPS bilinear filtering before upload.

                **Cache Cleanup**: Memory is released when switching scenes. For manual \
                cleanup, the app provides internal cache-clearing methods.
                """
            ),
            HelpTopic(
                title: "Instancing",
                body: """
                PBRT object instancing reduces memory for repeated geometry:

                ```
                ObjectBegin "tree"
                    Material "diffuse" "rgb reflectance" [0.2 0.5 0.1]
                    Shape "plymesh" "string filename" "tree.ply"
                ObjectEnd

                # Place instances with different transforms
                AttributeBegin
                    Translate 10 0 5
                    ObjectInstance "tree"
                AttributeEnd

                AttributeBegin
                    Translate -5 0 8
                    Rotate 45 0 1 0
                    ObjectInstance "tree"
                AttributeEnd
                ```

                Each instance shares the same geometry data with a different transform.
                """
            ),
            HelpTopic(
                title: "Known Limitations",
                body: """
                The following PBRT v4 features remain missing or approximate:

                - **GPU sampler parity for non-independent samplers**, especially surface \
                BSDF, direct-light, area-light, and Russian-roulette samples
                - **Ptex** and arbitrary **uv** texture support
                - **True displacement mapping** (bump and normal mapping are supported)
                - **GPU realistic-camera lens tracing** (CPU realistic-camera tracing exists)
                - **Source-identical MLT / LightPath / SimpleVolPath** (mapped to SPPM, \
                GPU BDPT, or GPU wavefront)
                - **NURBS** surfaces
                - **Exact PBRT PMJ02BN precomputed sampler table parity**
                - **Sparse NanoVDB traversal parity** (loaded grids are currently densified)

                The app logs warnings for unrecognized or unsupported directives during \
                scene parsing.
                """
            ),
        ]
    )
}

// MARK: - Help Window View

struct HelpView: View {
    @State private var searchText = ""
    @State private var selectedSection: HelpSection?
    @State private var selectedTopic: HelpTopic?

    private var filteredSections: [HelpSection] {
        if searchText.isEmpty {
            return HelpContent.sections
        }
        let query = searchText.lowercased()
        return HelpContent.sections.compactMap { section in
            let matchingTopics = section.topics.filter {
                $0.title.lowercased().contains(query) ||
                $0.body.lowercased().contains(query)
            }
            if matchingTopics.isEmpty && !section.title.lowercased().contains(query) {
                return nil
            }
            return HelpSection(
                title: section.title,
                icon: section.icon,
                topics: matchingTopics.isEmpty ? section.topics : matchingTopics
            )
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTopic) {
                ForEach(filteredSections) { section in
                    Section {
                        ForEach(section.topics) { topic in
                            NavigationLink(value: topic) {
                                Text(topic.title)
                                    .font(.system(size: 12))
                            }
                        }
                    } header: {
                        Label(section.title, systemImage: section.icon)
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar, prompt: "Search Help")
            .frame(minWidth: 220)
        } detail: {
            if let topic = selectedTopic {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(topic.title)
                            .font(.title2)
                            .fontWeight(.semibold)

                        HelpBodyView(text: topic.body)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "book")
                        .font(.system(size: 48))
                        .foregroundStyle(.tertiary)
                    Text("RayLoom Help")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Select a topic from the sidebar to get started.")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 500)
        .onAppear {
            if selectedTopic == nil, let first = HelpContent.sections.first?.topics.first {
                selectedTopic = first
            }
        }
    }
}

// MARK: - Markdown-ish Body Renderer

struct HelpBodyView: View {
    let text: String

    var body: some View {
        let blocks = parseBlocks(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let content):
                    Text(renderInlineMarkdown(content))
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .padding(10)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                case .table(let rows):
                    tableView(rows: rows)
                }
            }
        }
    }

    // MARK: Block Parsing

    enum Block {
        case paragraph(String)
        case code(String)
        case table([[String]])
    }

    func parseBlocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0

        while i < lines.count {
            let line = lines[i]

            // Code blocks
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    let codeLine = lines[i]
                    if codeLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(codeLine)
                    i += 1
                }
                blocks.append(.code(codeLines.joined(separator: "\n")))
                continue
            }

            // Table rows
            if line.contains("|") && line.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                var tableRows: [[String]] = []
                while i < lines.count && lines[i].contains("|") {
                    let row = lines[i]
                    // Skip separator rows
                    if row.contains("---") {
                        i += 1
                        continue
                    }
                    let cells = row
                        .split(separator: "|", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    if !cells.isEmpty {
                        tableRows.append(cells)
                    }
                    i += 1
                }
                if !tableRows.isEmpty {
                    blocks.append(.table(tableRows))
                }
                continue
            }

            // Regular paragraph (collect contiguous non-empty lines)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                var paraLines: [String] = []
                while i < lines.count {
                    let pLine = lines[i]
                    let trimmed = pLine.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty || trimmed.hasPrefix("```") ||
                        (trimmed.hasPrefix("|") && trimmed.contains("|")) {
                        break
                    }
                    paraLines.append(pLine)
                    i += 1
                }
                blocks.append(.paragraph(paraLines.joined(separator: "\n")))
            } else {
                i += 1
            }
        }
        return blocks
    }

    // MARK: Inline Markdown

    func renderInlineMarkdown(_ text: String) -> AttributedString {
        // Use Foundation's Markdown parser for bold, inline code, etc.
        if let attr = try? AttributedString(markdown: text,
                                             options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return attr
        }
        return AttributedString(text)
    }

    // MARK: Table

    func tableView(rows: [[String]]) -> some View {
        let isHeaderRow = rows.count > 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, cells in
                HStack(spacing: 0) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { colIdx, cell in
                        Text(renderInlineMarkdown(cell))
                            .font(.system(size: 11.5, weight: (isHeaderRow && rowIdx == 0) ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                            .padding(.horizontal, 8)
                    }
                }
                .background(rowIdx == 0 ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                if rowIdx == 0 {
                    Divider()
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.3))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Hashable Conformance for Navigation

extension HelpTopic: Hashable {
    static func == (lhs: HelpTopic, rhs: HelpTopic) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension HelpSection: Hashable {
    static func == (lhs: HelpSection, rhs: HelpSection) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
