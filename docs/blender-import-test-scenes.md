# Blender Import Test Scenes

Use these small public `.blend` files for importer smoke tests before trying larger Blender Studio scenes.

## Official Blender Demo Files

Source index: <https://download.blender.org/demo/>

| Scene | Size | Coverage | Command |
| --- | ---: | --- | --- |
| `color_vortex.blend` | 95 KB | Orthographic camera, mesh conversion, single diffuse material. | `curl -L -o /tmp/mac_pbrt_color_vortex.blend https://download.blender.org/demo/color_vortex.blend && swift run mac_pbrt /tmp/mac_pbrt_color_vortex.blend --import-only` |
| `curve_bevel_profile.blend` | 188 KB | Perspective camera, curve-evaluated meshes, multiple materials including conductor mapping. | `curl -L -o /tmp/mac_pbrt_curve_bevel_profile.blend https://download.blender.org/demo/curve_bevel_profile.blend && swift run mac_pbrt /tmp/mac_pbrt_curve_bevel_profile.blend --import-only` |
| `compound_collision_chain.blend` | 1.7 MB | Many mesh instances, perspective camera, point lights, diffuse and conductor materials. | `curl -L -o /tmp/mac_pbrt_compound_collision_chain.blend https://download.blender.org/demo/compound_collision_chain.blend && swift run mac_pbrt /tmp/mac_pbrt_compound_collision_chain.blend --import-only` |
| `cloth_brushes_demo.blend` | 2.3 MB | Moderate mesh count and cloth-demo geometry without a huge asset download. | `curl -L -o /tmp/mac_pbrt_cloth_brushes_demo.blend https://download.blender.org/demo/cloth_brushes_demo.blend && swift run mac_pbrt /tmp/mac_pbrt_cloth_brushes_demo.blend --import-only` |

## Lightweight Third-Party Scene

KatsBits publishes a simple packaged backdrop scene: <https://www.katsbits.com/site/backdrop-scene/>

It is useful for testing older `.blend` compatibility and packaged texture assets. Its license is non-commercial, so keep it as a manual smoke-test reference rather than checking it into this repository.

## Current Smoke-Test Status

Verified on Blender 5.0.1:

| Scene | Result |
| --- | --- |
| `color_vortex.blend` | Converted to PBRT and parsed successfully as an orthographic-camera scene. |
| `curve_bevel_profile.blend` | Converted to PBRT and parsed successfully as a perspective-camera scene. |
| `compound_collision_chain.blend` | Converted to PBRT, parsed, and rendered at 1920x1080. The render validates geometry, perspective camera, point lights, conductor/diffuse materials, and direct Image Texture to Principled Base Color import. CLI PNG output still needs tonemapping/exposure calibration against Blender Filmic. |

## Heartbreak Hotel Regression

Local scene: `/Users/holgervonameln/Downloads/Heartbreak Hotel.blend`

Current status:

| Check | Result |
| --- | --- |
| Blender scene contents | Complete packaged scene: active perspective camera, sun/world lighting, packed textures, and renderable meshes/text/curves. |
| Headless export | Passes through `BlenderImporter` and emits `scene.pbrt`. |
| Exported geometry | 138 PBRT `plymesh` shapes, 523,534 PLY faces. |
| CLI import | Passes with material deduplication from 138 materials to 21 unique materials. |
| CLI render | A 1-spp render completes and shows the hotel scene when exposure is lowered. |
| GUI regression | A stale GUI path can still present an empty scene summary and render black quickly if the original binary `.blend` is parsed as PBRT, or if the app bundle carries an older exporter. |

Guardrails added:

- `parseScene` now rejects `.blend` files directly instead of silently feeding them to the PBRT lexer.
- GUI render fallback reconverts a `.blend` if render somehow receives the original Blender URL.
- GUI render aborts with a visible status message when the parsed scene has zero meshes and zero triangles.
- Scene load/render now logs source path, converted PBRT path, mesh count, triangle count, light count, resolution, and sample count.

Build note: `swift build` verifies the source-level path. Rebuilding the Xcode app bundle currently requires the local Metal toolchain component (`xcodebuild -downloadComponent MetalToolchain`); otherwise an older `.app` bundle may still run stale Blender import code/resources.

## Architectural Scene Regressions

### Monster Under The Bed

Local scene: `/Users/holgervonameln/Projects/mac_pbrt/tmp/blender_scenes/monster_under_the_bed.blend`

Reference: <https://blenderartists.org/t/monster-under-the-bed/1289978>

Current status:

| Check | Result |
| --- | --- |
| Scene intent | Stylized bedroom scene with a floating bed, visible monster geometry, emissive/area lighting, and subsurface-style materials. |
| Import | Passes through Blender export and PBRT parse. |
| Geometry | The floating bed is intentional and matches the source composition. |
| Fixed issue | Camera-hidden Blender area lights are exported as non-visible point-light surrogates instead of glowing camera-facing quads. |
| Remaining gap | Subsurface scattering and complex shader node graphs are approximated by base material colors, so skin/monster shading is not yet Blender-equivalent. |

### Blender Classroom

Local scene: `/Users/holgervonameln/Projects/mac_pbrt/tmp/blender_scenes/classroom/classroom/classroom.blend`

Reference: <https://commons.wikimedia.org/wiki/File:Blender_render_(Blender_classroom_demo).jpg>

Current status:

| Check | Result |
| --- | --- |
| Scene contents | Complete Cycles architectural interior with linked asset libraries, active `renderCam`, 1920x1080 resolution, 300 Cycles samples, sun/daylight portals, ceiling lamps, and textured geometry. |
| Import | Passes through Blender export and PBRT parse. |
| Exported geometry | 913 visible PBRT mesh instances after honoring camera-hidden mesh visibility. |
| Lighting | 19 exported lights. Blender analytic lights use PBRT physical `power` / `illuminance` fields. Camera-hidden emissive window/portal meshes are converted to point-light surrogates instead of visible glowing geometry, and visible emissive meshes export PBRT area `power` from emission strength and mesh area. |
| Test render | Half-resolution 960x540, 4 spp render completes. Composition matches the reference camera, with expected bright window/blind bands. Current physical-light baseline: `/Users/holgervonameln/Projects/mac_pbrt/tmp/classroom_half_960x540_4spp_mesh_power.png`. |
| Remaining gap | Low-sample renders are still very noisy and can show fireflies because Cycles portal/direct-light sampling and shader-node emission logic are only approximated. |
