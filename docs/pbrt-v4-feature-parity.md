# PBRT v4 Feature Parity Status & Roadmap

> **Last updated:** 2026-05-22
>
> Comprehensive catalog of which PBRT v4 features mac\_pbrt implements, which are
> stubbed or missing, and a prioritized roadmap toward full feature parity.

---

## Table of Contents

1. [Materials](#1-materials)
2. [Lights](#2-lights)
3. [Shapes](#3-shapes)
4. [Cameras](#4-cameras)
5. [Samplers](#5-samplers)
6. [Integrators](#6-integrators)
7. [Textures](#7-textures)
8. [Media](#8-media)
9. [Film & Filters](#9-film--filters)
10. [Other Features](#10-other-features)
11. [Source-Level Audit Snapshot](#11-source-level-audit-snapshot)
12. [Implementation Roadmap](#12-implementation-roadmap)

---

## Visual-Impact Summary

For source-grounded image debugging, see `docs/PBRT_GPU_PARITY_FIRST_PRINCIPLES.md`. The current highest-impact PBRT-v4 parity differences, ranked by likely pixel impact, are:

1. Remaining source-identical light-sampler backend work: `uniform`/`power` scene requests are honored in wavefront now, while `bvh`/`exhaustive` still share the native contextual evaluator.
2. Integrator substitutions and native estimator differences: `lightpath` maps to GPU BDPT now, `mlt` maps to SPPM, and GPU BDPT is not PBRT-exact.
3. Medium and subsurface queue parity.
4. Bump/displacement and missing true geometric displacement.
5. Ray differentials and texture-filtering footprint.
6. Tessellated approximations for intrinsically represented PBRT shapes.
7. Sampler table/scrambling and GPU sample-generation parity, especially the remaining surface BSDF/direct-light gap versus PBRT's `RaySamples` contract.
8. GPU data-layout/queue architecture differences.

Recently improved high-impact items:

1. Image infinite light domain/orientation/sampling: GPU texture upload and CDF upload now share PBRT's unflipped equal-area image domain.
2. LDR preview versus radiometric HDR output semantics: unstored app preferences now default the LDR preview to ACES while HDR export stays linear/metric.
3. Blender import light-unit mapping: analytic Blender lights export PBRT `power` / `illuminance`, and mesh emitters export PBRT diffuse area `power` from emission strength and mesh area where possible, so imported lights exercise the same SceneBuilder normalization paths as native PBRT lights.

Full source-factory comparison update, May 12, 2026:

1. PBRT-v4 integrator factory names include `function`, `simplevolpath`, and `randomwalk`; these were under-counted in the previous feature table.
2. `cloud` media is implemented in `SceneBuilder` as a dense procedural grid approximation and should no longer be listed as missing.
3. The local PBRT-v4 `Shape::Create()` factory does not register `nurbs`; mac_pbrt's NURBS tessellation path is a compatibility extension, not a PBRT-v4 core-shape parity item.
4. This document now distinguishes **accepted**, **compatible**, and **source-equivalent**. Name acceptance is high; estimator/model parity is where the remaining work lives.

---

## 1. Materials

| PBRT v4 Material | Status | GPU Type | Notes |
|---|---|---|---|
| `diffuse` / `matte` | Implemented | 0 | Lambertian BRDF |
| `mirror` | Implemented | 1 | Perfect specular reflection |
| `glass` / `dielectric` | Implemented | 2 | Smooth + rough variants |
| `metal` / `conductor` | Implemented | 3 | Artist + measured eta/k spectra |
| `plastic` | Implemented | 4 | Diffuse + specular coat (CoatedDiffuse-style). Supports `Kd`/`reflectance`, `Ks`, `roughness`, and `remaproughness` params |
| `coateddiffuse` | Implemented | 7 | LayeredBxDF with diffuse bottom |
| `coatedconductor` | Implemented | 8 | LayeredBxDF with conductor bottom |
| `thindielectric` | Implemented | 5 | Thin-film approximation |
| `hair` | Implemented | 6 | Marschner hair BCSDF |
| `mix` | Implemented with caveat | 9 | GPU encodes both sub-materials and now samples the mix amount texture per hit. Remaining caveat: the GPU resolves one sub-material stochastically from the amount instead of evaluating PBRT's exact combined mixed BSDF |
| `interface` / `none` | Implemented | 2 | Glass with eta = 1.0 (transparent medium boundary) |
| `subsurface` | Approximate | 10 | Spectral layered random-walk approximation, not PBRT's BSSRDF/probe-ray implementation |
| `diffusetransmission` | Implemented | 11 | Lambertian reflection/transmission branch |
| `measured` | Implemented | 12 | Loads RGL `.bsdf`; spectral `_spec.bsdf` tensors are evaluated at active render wavelengths on GPU; loaded tensor data round-trips through `.loom` v21+ and measured materials participate in material metadata/fingerprinting paths |

**Summary:** Core PBRT v4 materials are GPU-supported, including GPU tangent-space `normalmap` perturbation. Remaining material parity caveats are true BSSRDF subsurface and exact non-stochastic `mix` BSDF evaluation.

---

## 2. Lights

| PBRT v4 Light | Status | Notes |
|---|---|---|
| `point` | Implemented | Standard point light with PBRT `scale`/`power` handling |
| `distant` | Implemented | Parallel rays, scene-radius disk, PBRT `scale`/`illuminance` handling |
| `spot` | Implemented | Cone angle + falloff with PBRT `scale`/`power` handling, including GPU volpath medium direct lighting |
| `goniometric` | Implemented | IES-style angular distribution; accepts PBRT v4 `filename` map parameter, PBRT Y/Z light-space swap, map-integrated `power` scaling, and textured GPU volpath medium direct lighting |
| `projection` | Implemented | Projective texture map; accepts PBRT v4 `filename`; PBRT `fov` default, Y-flip transform, image-integrated `power` scaling, and textured GPU volpath medium direct lighting; light transform round-trips through `.loom` v3 |
| `infinite` (uniform) | Implemented | Constant environment light, including PBRT `illuminance` scaling |
| `infinite` (image) | Implemented | HDR environment map with importance sampling, including PBRT `illuminance` scaling |
| Area lights (diffuse) | Implemented with caveat | Emissive geometry (triangles, etc.); PBRT `filename` image emission is accepted, power-normalized from image luminance, and CPU sampled area lights evaluate image emission by UV. GPU wavefront/SPPM emissive-triangle sampling and direct mesh-emitter hits preserve UV-aware per-triangle texture averages; compact analytic light payloads and exact per-sample GPU texture lookup still use/fall back to average RGB emission |
| Portal lights | Implemented with caveat | Portal quad sampling for image infinite lights; not yet guaranteed PBRT-identical in all MIS/light-sampler contexts |

**Summary:** All core light types implemented. Remaining gap is full portal-light estimator parity.

---

## 3. Shapes

| PBRT v4 Shape | Status | Notes |
|---|---|---|
| `sphere` | Implemented | Analytic + Metal RT acceleration; supports PBRT `radius`, `zmin`, `zmax`, and `phimax` clipping |
| `cylinder` | Implemented | Analytic area sampling honors z extents and `phimax` |
| `disk` | Implemented | Analytic area sampling honors annulus and `phimax` |
| `trianglemesh` | Implemented | Native Metal acceleration structure |
| `plymesh` | Implemented | PLY loader → triangle mesh; honors `ReverseOrientation` |
| `bilinearmesh` | Implemented | Tessellated to triangles |
| `curve` | Implemented | Bezier curves, tessellated; area and light sampling use the tessellated surface approximation. "ribbon" curves follow their `N` normals (width scaled by the normal's facing to the ray, as in pbrt). |
| `loopsubdiv` | Implemented | Tessellated at scene build time in object space; honors `ReverseOrientation` |
| `nurbs` (compatibility extension) | Partial | Not registered by the local PBRT-v4 `Shape::Create()` factory; mac_pbrt tessellates it to triangles at scene build time for legacy/import compatibility. Supports non-rational `P`, `P` + `weights`, `point3 Pw` fallback, and `point4 Pw` homogeneous control points |

**Legacy compatibility shapes:** `cone`, `paraboloid`, and `hyperboloid` are supported by `SceneBuilder`, tessellated to triangles, and participate in tessellated area-light sampling, but the local PBRT-v4 reference source does not register those names in `Shape::Create()`. They should not be counted as PBRT-v4 shape parity.

**Summary:** All PBRT-v4 shape names in the local reference factory are represented, with NURBS as a compatibility extension. Curves, bilinear meshes, loop subdivision, and NURBS are tessellated rather than intersected with PBRT's intrinsic shape implementations.

---

## 4. Cameras

| PBRT v4 Camera | Status | Notes |
|---|---|---|
| `perspective` | Implemented | GPU + CPU paths; supports PBRT `screenwindow`, `frameaspectratio`, PBRT landscape/portrait default screen-window mapping, and PBRT-style swapped shutter ranges |
| `orthographic` | Implemented | GPU + CPU paths; supports PBRT `screenwindow`, `frameaspectratio`, and PBRT landscape/portrait default screen-window mapping |
| `spherical` | Implemented | PBRT v4 default equal-area mapping plus explicit `mapping "equirectangular"` |
| Depth of Field | Implemented | `lensradius`/`focaldistance` parsed from camera params and passed through to GPU thin-lens DoF |
| `realistic` | CPU implementation with GPU caveat | Lens files load into a CPU `RealisticCamera` with spherical element tracing, thick-lens focus, exit-pupil sampling, and PBRT-style ray weighting. GPU wavefront/SPPM still use a perspective approximation derived from the lens metadata until lens-table ray generation is ported to Metal. The `aperture` shapes (`gaussian`, `square`, `pentagon`, `star`, or an image file) are supported on CPU and GPU. |

**Summary:** 4 PBRT v4 camera names are accepted. `perspective`, `orthographic`, and `spherical` are native in CPU/GPU paths; `realistic` now has true CPU lens tracing, with GPU paths still approximated.

---

## 5. Samplers

| PBRT v4 Sampler | Status | Notes |
|---|---|---|
| `independent` | Implemented | Uniform random; sample index participates in per-pixel seeding so CPU multi-sample renders do not repeat the first draw |
| `halton` | Implemented with caveat | Low-discrepancy Halton sequence preserving `pixelsamples`, `seed`, and `randomization`; PBRT-style validation, including rejection of `fastowen`, is enforced, but digit permutation/Owen behavior remains simplified |
| `sobol` | Implemented with caveat | CPU Sobol digital-net sampler with per-pixel scrambling; preserves `pixelsamples`, `seed`, and `randomization`, but not PBRT's full padded/Owen-scrambled Sobol family. PBRT-style `randomization` validation is enforced, and as in PBRT v4, `Integrator "function"` rejects raw `sobol` and asks for `paddedsobol` |
| `stratified` | Implemented with GPU caveat | CPU jittered-grid sampler with `xsamples`, `ysamples`, and `jitter`; GPU wavefront still uses its native sampler path outside the camera/medium cleanup boundary |
| `paddedsobol` | Implemented with caveat | CPU Sobol-backed padded sampler preserving `pixelsamples`, `seed`, and `randomization`; simplified scrambling/indexing versus PBRT |
| `zsobol` | Implemented with caveat | CPU Sobol-backed Morton/Z-order sampler preserving `pixelsamples`, `seed`, and `randomization`; simplified scrambling/indexing versus PBRT |
| `pmj02bn` | Implemented with caveat | CPU progressive multi-jittered style sampler preserving `pixelsamples` and `seed`; PBRT-style diagnostics for non-power-of-4 counts and the 65536-sample table limit; table-free approximation of PBRT's PMJ02BN blue-noise tables |

**Summary:** 7 samplers implemented, 0 aliased, 0 missing. Omitted `Sampler` directives use PBRT's default `zsobol` sampler with 16 samples per pixel. CPU/shared sampler code now has explicit PBRT-shaped `startPixelSample(..., dimension:)` and `getPixel2D()` entry points, and GPU camera/medium sampling now routes through named sampler helpers. Strict GPU parity is still not done: non-independent GPU sampler families are approximate, and the surface material kernels still use local RNG streams for BSDF, direct-light, area-light, and Russian-roulette decisions instead of a PBRT-style per-ray `RaySamples` packet. The app warns users when GPU rendering approximates a non-independent sampler.

---

## 6. Integrators

| PBRT v4 Integrator | Status | Notes |
|---|---|---|
| `path` / `volpath` | Native GPU implementation with caveat | App/runtime routes these to the primary GPU wavefront renderer. This is the main production path, but it is not a source-identical port of PBRT's queue/data-layout/light-sampler architecture. The older CPU `SamplerIntegrator` remains minimal and only does direct lighting + specular bounces. Unlike pbrt's PathIntegrator, `path` also renders participating media here. |
| `simplevolpath` | Accepted, mapped to GPU wavefront | No dedicated PBRT `SimpleVolPathIntegrator`; accepted scenes run through the native GPU wavefront volumetric path |
| `ambientocclusion` | **CPU implementation** | Dedicated CPU AO integrator with PBRT-style `cossample` and `maxdistance`; returns white visibility weighted by cosine or uniform hemisphere sampling, uses `Interaction.spawnRay` offsets for visibility, and skips null/interface surfaces instead of treating them as blockers |
| `simplepath` | **CPU implementation** | Dedicated CPU SimplePath integrator with PBRT-style `samplelights` and `samplebsdf` toggles, direct light sampling without MIS, emissive/infinite-light handling for specular or no-light-sampling paths, PBRT-style skip-through handling for null/interface surfaces, and uniform fallback direction sampling when BSDF sampling is disabled |
| `bdpt` | Native GPU implementation with caveat | A scene that asks for `bdpt` renders with the wavefront path tracer (the app shows it as "Wavefront (BDPT fallback)"). The experimental `gpubdpt` choice ("GPU BDPT (Experimental)") routes through `GPUBDPTIntegrator`, a Metal bidirectional path with camera visible points, medium boundary tracking, spectral transport, GPU light-path connections, and an explicit visible-point/light-subpath connection pass with shadow rays, geometry terms, light-subpath medium sampling, HG phase connections for medium camera vertices, and spectral medium transmittance on explicit BDPT connections. The BDPT path no longer mixes in SPPM photon-density splats. Visible-point direct lighting and explicit light-subpath launch now use PBRT-style global power light selection for requested BDPT, visible-point NEE clamps after sampled-light PDF weighting and applies light-vs-BSDF MIS for non-delta area/image-infinite samples, requested BDPT stores camera visible-point slots per pixel/depth so later non-specular surface and medium vertices get both NEE/connection coverage and phase-sampled camera continuation, explicit GPU connections now obey PBRT's `s + t - 2 <= maxDepth` strategy bound, requested BDPT applies PBRT-style film `maxcomponentvalue` clamping to the full per-iteration pixel sample before progressive accumulation, camera paths that hit mesh emitters apply PBRT-style emission MIS, visible points carry camera-path PDF metadata for future endpoint-aware MIS, and requested BDPT samples wavelengths per camera sample rather than inheriting SPPM's shared per-iteration wavelength packet. The GPU light-subpath launch now covers point, distant, spot, image-infinite, area, and fallback infinite/other lights, with spot emission/evaluation aligned to PBRT's local +z cone convention; image infinite lights launch from HDR environment-map importance samples, and compact mesh-emitter area lights launch from their own triangle ranges with PBRT-style area-uniform shape sampling, matching area PDFs, and PBRT-style `SampleLe()` cosine throughput rather than power-sampling triangles inside the selected emitter. The CPU BDPT implementation remains in source as a reference/fallback aid. Remaining non-parity is exact PBRT endpoint `SampleLe`/`PDF_Le`, camera importance/PDF splats, exact null-collision connection PDF bookkeeping, boundary-aware shadow transmittance through arbitrary medium interfaces, and full multi-strategy BDPT MIS weighting |
| `mlt` | Accepted, mapped to SPPM | Metropolis light transport is not implemented; app maps requested `mlt` to GPU SPPM |
| `lightpath` | Accepted, mapped to GPU BDPT | Light tracing integrator is not source-identical yet; app maps requested `lightpath` to GPU BDPT because it already launches light subpaths and connects them to camera vertices. Remaining gap is PBRT's exact light-tracing camera-splat estimator |
| `sppm` | Implemented with caveat | GPU stochastic progressive photon mapping exists; `seed` is preserved, omitted `radius`/`photonsperiteration` now follow PBRT defaults, and distant/fallback-infinite photon launches use scene world bounds. Infinite-light photon launch samples environment-map radiance, but light/photon sampling and estimator validation are not fully PBRT-reference-equivalent |
| `randomwalk` | CPU implementation with caveat | Requested scenes route to an explicit CPU random-walk estimator that follows BSDF samples with direct light sampling disabled, matching PBRT's estimator shape for surface transport. Caveat: participating-medium random-walk events are not yet source-identical to PBRT's `SampleT_maj` path |
| `function` | CPU implementation with caveat | PBRT's diagnostic function integrator is implemented for `step`, `diagonal`, `disk`, `checkerboard`, `rotatedcheckerboard`, and `gaussian`; unknown function names are rejected, it writes a per-sample MSE curve, uses the CLI output path as the default MSE report filename, emits the optional `imagefilename` scalar reference image, applies PBRT-style stratified-sampler report/strata handling, uses the PBRT-style base-2/base-3 Halton diagnostic sequence, and fills the film with the sampled scalar function for previews. Caveat: Sobol/Halton scrambling details remain simplified versus PBRT |

**Summary:** All PBRT-v4 integrator names are accepted. GPU wavefront, GPU BDPT, and GPU SPPM are the primary renderers; requested `ambientocclusion`, `simplepath`, `randomwalk`, and `function` run through dedicated CPU integrator routes. True PBRT-equivalent MLT, source-identical LightPath, and source-identical SimpleVolPath are still absent.

---

## 7. Textures

| PBRT v4 Texture | Spectrum | Float | Notes |
|---|---|---|---|
| `imagemap` | Implemented | Implemented | MIPMap filtering, GPU texture cache (768 MB), PBRT `wrap` modes `repeat`/`black`/`clamp`, and PBRT `invert` on CPU/Loom texture graphs. GPU material upload consumes the resolved texture graph through existing baking/upload paths, including DiffuseTransmission transmittance textures |
| `constant` | Implemented | Implemented | |
| `scale` | Implemented | Implemented | |
| `directionmix` | Implemented | Implemented | Interpolates between two textures by `abs(dot(n, dir))`; preserved in `.loom` v19+ |
| `checkerboard` | Implemented | Implemented | 2D UV and 3D world-space variants supported |
| `mix` | Implemented | Implemented | Lerp between two textures |
| `fbm` | — | Implemented | Float only (no spectrum variant) |
| `wrinkled` | — | Implemented | Float only (no spectrum variant) |
| `bilerp` | Implemented | Implemented | CPU-evaluated bilerp texture support; GPU path consumes it via existing texture baking/upload flow; preserved in `.loom` v19+ |
| `dots` | Implemented | Implemented | 2D polka-dot texture; GPU path consumes it via existing procedural baking/upload flow; preserved in `.loom` v19+ |
| `marble` | Implemented | — | Spectrum-only PBRT texture; 3D noise/sine spline evaluated on CPU and consumed by GPU baking/upload; preserved in `.loom` v19+ |
| `windy` | — | Implemented | Float-only PBRT texture; 3D FBm wind/wave product evaluated on CPU and consumed by GPU baking/upload; preserved in `.loom` v19+ |
| `ptex` | **Missing** | **Missing** | Per-face texture (Ptex library) |

**Summary:** 12 PBRT v4 texture types implemented (8 full, 3 float-only, 1 spectrum-only). 1 missing.

---

## 8. Media

| PBRT v4 Medium | Status | Notes |
|---|---|---|
| `homogeneous` | Implemented with caveat | Delta tracking on GPU, absorption + scattering; queued medium pass now handles both surface-hit and escaped-ray segments; queued surface shadow rays carry finite homogeneous Beer transmittance; PBRT `Le`/`Lescale` medium emission contributes at sampled real events and round-trips through `.loom` v2, with exact absorption/null-event estimator parity still pending |
| `uniformgrid` | Implemented with caveat | `GridMedium` → 3D texture + null-collision delta tracking; fallback grid scatter events now spawn phase-scattered continuation rays instead of dropping paths; constant `Le`, scalar/grid `Lescale`, and `temperature` blackbody emission are parsed, serialized, uploaded, and sampled. Homogeneous-majorant grid metadata round-trips through `.loom` v20+. GPU medium kernels bind eight 3D medium-grid textures, enough for common multi-grid/emissive-volume scenes. Exact PBRT photometric normalization/emission estimator parity remains a caveat |
| `rgbgrid` | Partial | Parser, scene builder, Loom, GPU upload, wavefront medium sampling, and GPU SPPM visible-point/photon scattering support RGB-varying `sigma_a`/`sigma_s` grids plus PBRT `Le`/`Lescale` emission-grid data. Wavefront and SPPM share the eight-slot 3D medium-grid binding. GPU emission is accumulated at sampled real medium events; exact PBRT absorption/null-event estimator parity is still a caveat |
| `nanovdb` | Partial | Parser/loader path exists for NanoVDB-style grids, but PBRT-equivalent sparse NanoVDB feature coverage remains incomplete |
| `cloud` | Implemented with caveat | Parser/build path generates a dense procedural `GridMedium` from PBRT-style cloud parameters (`density`, `wispiness`, `frequency`, `p0`/`p1`, `resolution`) and preserves its homogeneous-majorant metadata in `.loom` v20+. This is functional but not source-identical PBRT `CloudMedium` sampling/noise/storage behavior |

**Summary:** Homogeneous, scalar grid, RGB grid, and cloud-derived dense grids work on the GPU wavefront medium path with a dedicated medium queue for active rays, including escaped-ray medium segments; scalar and RGB grids also scatter in GPU SPPM. Homogeneous, uniform-grid, and RGB-grid `Le`/`Lescale` emission data plus uniform-grid temperature emission are parsed/uploaded, serialized in `.loom` v2, and contribute at sampled real medium events in wavefront/SPPM. Medium grid binding now supports eight 3D texture slots; scenes exceeding that print a warning and still need an argument-buffer/texture-table follow-up. Finite queued surface direct-light shadows now attenuate through the current homogeneous medium. Full PBRT `MediumScatterWorkItem` parity is still incomplete for exact MIS/PDF bookkeeping, heterogeneous shadow transmittance, medium-emission estimator equivalence, and boundary-aware medium shadow traversal across every volumetric path.

---

## 9. Film & Filters

### Filters

| PBRT v4 Filter | Status |
|---|---|
| `gaussian` | Implemented, including PBRT v4 `sigma`, default radius, and normalized Gaussian evaluation |
| `triangle` | Implemented |
| `box` | Implemented |
| `mitchell` | Implemented |
| `sinc` (Lanczos) | Implemented |

All five PBRT v4 filters are implemented. PBRT `Filter` directives and legacy `PixelFilter` directives are both accepted.

### Film

| Feature | Status | Notes |
|---|---|---|
| `Option` directives | Implemented with caveat | Known PBRT options parse without unsupported-feature warnings. `seed` propagates to seeded samplers, GPU camera RNG, and SPPM/BDPT unless an explicit integrator seed overrides it; `disablepixeljitter` affects StratifiedSampler default jitter, GPU camera sample jitter, and CPU camera samples for dedicated CPU integrators; `disablewavelengthjitter` pins GPU wavelength packet sampling; `disabletexturefiltering` marks image textures for nearest GPU material sampling; `disableimagetextures` collapses lazy CPU image maps to a 1x1 average and routes GPU image maps through baked texture evaluation instead of file upload; `forcediffuse` coerces non-interface materials to matte representatives at parse/build time. Other known options are recognized but not all have renderer-wide behavior parity |
| RGB film output | Implemented | HDR (EXR) and LDR (PNG). EXR files hold the film colour space's own values and name non-sRGB spaces in `chromaticities`, as pbrt does. |
| Color spaces | Implemented | sRGB, DCI-P3, Rec2020, ACES |
| Tone mapping | Implemented | |
| Spectral rendering | Implemented | D65 illuminant, 4-wavelength packets, CIE XYZ sensor |
| Film filename / diagonal | Implemented | PBRT `Film` `filename` and physical `diagonal` are parsed, stored on `PBRTScene`, preserved in `.loom`, and used when constructing runtime film output |
| `.loom` cache compatibility | Implemented with caveat | Current writer emits v21; readers still accept older files, including projection-light payloads without transforms, medium payloads without emission or homogeneous-majorant metadata, legacy revolved-shape angle units, older area-light payloads without image data, legacy Gaussian `alpha` filter payloads, sampler payloads without Halton/Sobol randomization/seed, settings payloads without integrator `lightsampler`, texture graphs without explicit invert/procedural/composite nodes, plastic materials without an explicit `remaproughness` payload, material payloads without normal-map references or measured-BSDF tensors, light payloads without blackbody metadata, image-infinite lights without portal payloads, settings payloads without SPPM/function integrator details, camera payloads without realistic lens metadata, camera payloads without explicit `screenwindow`, shape payloads without native curve encoding, and compatibility-quadric payloads that previously fell back to spheres. Cached top-level and instanced area emitters are re-registered for placed direct light sampling on readback; v21 preserves textured area-light payloads, Gaussian `sigma`, Halton/Sobol sampler settings, Stratified sampler seed, integrator light-sampler strategy, PBRT imagemap `invert` texture nodes, implemented PBRT texture nodes (`checkerboard` 3D, `dots`, `bilerp`, `directionmix`, `windy`, `marble`, and float-to-spectrum references), derived conductor-`k` reflectance textures, subsurface and diffuse-transmission material texture dependencies, measured-BSDF tensor payloads, grid-medium homogeneous-majorant metadata, plastic `remaproughness`, material `normalmap` texture references, parsed light blackbody temperature/scale metadata, image-infinite portal quads, parsed SPPM/function integrator settings, CPU realistic-camera lens metadata, projective-camera `screenwindow`/`frameaspectratio` behavior, PBRT curve shape metadata, and compatibility cone/paraboloid/hyperboloid shape metadata |
| EXR multi-channel | **Missing** | No arbitrary AOV / multi-layer EXR output |
| Crop window | Implemented | PBRT `cropwindow` parses to normalized film bounds; CPU, wavefront GPU, and SPPM render cropped output while sampling full-raster camera coordinates |
| `GBufferFilm` / `SpectralFilm` output types | Accepted with explicit fallback | `Film "gbuffer"` and `Film "spectral"` names are parsed and preserved, but GUI/CLI renders warn and write RGB film output; no G-buffer AOVs or PBRT spectral film buckets yet |

---

## 10. Other Features

| Feature | Status | Notes |
|---|---|---|
| BVH (geometry) | Implemented | SAH BVH + Metal acceleration structures |
| `Accelerator` directive | Implemented with caveat | `Accelerator "bvh"` parses without warnings. `kdtree` is accepted but mapped to the Metal acceleration-structure path at render time |
| Light sampler / Light BVH | Implemented with caveat | Wavefront parses `Integrator ... "string lightsampler"` and switches direct-light/MIS PMFs between uniform, power, and contextual modes. Remaining caveat: `bvh` and `exhaustive` are PBRT-inspired contextual sampling over packed GPU light records, not source-identical `BVHLightSampler` tree traversal or `ExhaustiveLightSampler` weighted reservoir sampling An emitter of many triangles is one light record; one of its triangles is chosen by resampling a few area-drawn candidates by facing and distance, which approximates PBRT's per-triangle importance without changing the expected value. |
| Bump mapping | Implemented | Height-map finite-difference normals in all 6 shade kernels |
| Alpha cutout | Implemented with caveat | GPU intersection, queued shadow visibility, inline shadow fallback, and GPU SPPM visible-point shadow paths discard triangle hits below alpha threshold. Inline fallback cannot evaluate alpha on analytic-shape bounding boxes because those candidates do not carry triangle UV/material payloads |
| CPU ray spawning | Implemented | CPU shadow and continuation rays use direction-aware, scale-aware normal offsets rather than a fixed world-space offset, improving small-scene direct-light correctness |
| Instancing | Implemented | Metal instance acceleration structures |
| Spectral rendering | Implemented | RGB2Spec, full spectral pipeline |
| MetalFX denoiser | Implemented | Temporal denoiser for GPU wavefront path |
| Coordinate systems | Implemented | PBRT `CoordinateSystem` snapshots and `CoordSysTransform` restores named transforms, plus built-in `world` and `camera` transforms |
| Object instancing | Implemented with caveat | `ObjectBegin`/`ObjectInstance` build reusable prototypes; instanced emissive geometry now registers placed area-light sampling entries, and scaled-instance intersections return world-ray distances. Remaining caveat: non-uniformly transformed analytic instance light sampling uses the renderer's tessellated wrapper approximation |
| `Import` directive | Implemented with caveat | World-block imports resolve relative paths and merge imported scene contents. Unlike PBRT, parsing is currently synchronous and shares parser state more closely with `Include`; it avoids Include-only trailing-parameter merging |
| `Include` directive | Implemented with caveat | Include files resolve relative paths and parse inline. Include-only trailing medium parameters still merge into newly included homogeneous/uniform-grid media, and that merge now preserves the parsed emission, temperature, transforms, scale grids, and homogeneous-majorant payload instead of rebuilding a reduced medium. Remaining caveat: this is a targeted compatibility path for included media, not a full token-stream splice implementation |
| `ColorSpace` directive | Implemented with caveat | Known PBRT RGB spaces (`srgb`, `dci-p3`, `rec2020`, `aces2065-1`) are accepted and scoped in graphics state; parsed `rgb`/`color` parameters are converted into the renderer's sRGB-oriented Spectrumf basis. Remaining caveat: texture metadata/color encodings still follow the existing image loader path rather than PBRT's full color encoding stack |
| True displacement | **Missing** | No mesh tessellation from displacement maps |
| Animated transforms | Partial | Parser honors PBRT `ActiveTransform` and `TransformTimes` with separate start/end transform tracks; static CPU/GPU rendering uses start-time transforms and still lacks per-ray time sampling/motion-blur acceleration structures |
| True SSS | Approximate | Spectral layered random-walk approximation exists, but no PBRT BSSRDF/probe-ray workflow |
| Bump/displacement parameters | Implemented with caveat | PBRT material `displacement` and `bumpmap` resolve as float textures, including inline float constants and named textures, and feed the GPU bump path. This is shading normal perturbation, not true geometric displacement |
| Normal mapping | Implemented | PBRT `normalmap` material parameter is parsed, uploaded as a GPU texture, and applied in wavefront shade queues plus SPPM visible-point/photon passes before height-map bump perturbation |

---

## 11. Source-Level Audit Snapshot

The May 12, 2026 refresh compared the local PBRT-v4 factories under `pbrt-v4/src/pbrt` against mac_pbrt parser/build/runtime code under `Sources/mac_pbrt`.

Classification used here:

- **Accepted** means the PBRT directive/name is parsed and reaches a render path.
- **Compatible** means the scene can render through a native approximation or substitution.
- **Source-equivalent** means the implementation follows PBRT's algorithmic contract closely enough to expect comparable pixels.

| Subsystem | Local PBRT-v4 factory names | mac_pbrt source-level result |
|---|---|---|
| Materials | `diffuse`, `coateddiffuse`, `coatedconductor`, `diffusetransmission`, `dielectric`, `thindielectric`, `hair`, `conductor`, `measured`, `subsurface`, `mix`, `interface`/`none` | All names accepted. Major caveats remain exact `mix` combined-BSDF evaluation and PBRT BSSRDF subsurface |
| Lights | `point`, `spot`, `goniometric`, `projection`, `distant`, `infinite`; area `diffuse` | All names accepted. Remaining caveats are portal/infinite-light estimator parity and exact mesh-emitter/image-emission sampling in every GPU path |
| Shapes | `sphere`, `cylinder`, `disk`, `bilinearmesh`, `curve`, `trianglemesh`, `plymesh`, `loopsubdiv` | All names accepted. `bilinearmesh`, `curve`, and `loopsubdiv` are tessellated/native-mesh approximations; PBRT PLY displacement tessellation is missing. `nurbs`, `cone`, `paraboloid`, and `hyperboloid` are compatibility extensions rather than local PBRT-v4 factory names |
| Cameras | `perspective`, `orthographic`, `realistic`, `spherical` | `perspective`, `orthographic`, and `spherical` implemented. `realistic` parses into a CPU lens-tracing camera; GPU render paths currently warn and approximate it as perspective |
| Samplers | `zsobol`, `paddedsobol`, `halton`, `sobol`, `pmj02bn`, `independent`, `stratified` | All names accepted; CPU implementations exist, while GPU wavefront only has partial camera/medium sampler cleanup and still uses native/local RNG behavior for many surface decisions |
| Integrators | `path`, `function`, `simplepath`, `lightpath`, `simplevolpath`, `volpath`, `bdpt`, `mlt`, `ambientocclusion`, `randomwalk`, `sppm` | All names accepted. Primary GPU wavefront covers `path`/`volpath`; dedicated CPU AO/simplepath/randomwalk/function; native GPU BDPT and SPPM. `lightpath` maps to BDPT, `mlt` maps to SPPM, and `simplevolpath` falls through to wavefront, so those three are compatible rather than source-equivalent |
| Textures | Float: `constant`, `scale`, `mix`, `directionmix`, `bilerp`, `imagemap`, `checkerboard`, `dots`, `fbm`, `wrinkled`, `windy`, `ptex`; Spectrum: `constant`, `scale`, `mix`, `directionmix`, `bilerp`, `imagemap`, `checkerboard`, `dots`, `marble`, `ptex` | All non-Ptex names accepted in their PBRT float/spectrum domains. `ptex` remains missing |
| Media | `homogeneous`, `uniformgrid`, `rgbgrid`, `cloud`, `nanovdb` | All names accepted. `cloud` is a generated dense grid; `nanovdb` densifies loaded data; grid/RGB-grid paths are functional but not exact PBRT medium queue/emission/transmittance parity |
| Filters | `box`, `gaussian`, `mitchell`, `sinc`, `triangle` | All names accepted via `Filter` and legacy `PixelFilter`; Gaussian preserves PBRT `sigma` and normalized evaluation, and box evaluation follows PBRT's radius clipping |
| Film | `rgb`, `gbuffer`, `spectral` | Core RGB output implemented. `gbuffer` and `spectral` film names are accepted and preserved, then explicitly fall back to RGB output with a GUI/CLI warning; spectral transport exists internally, but PBRT spectral film buckets and G-buffer output are still missing as source-equivalent film outputs |

## 12. Implementation Roadmap

### Tier 1 — High Impact, Low-Medium Effort

These fixes unlock many existing PBRT v4 scenes with minimal code changes.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| ~~Fix DoF parsing~~ | ~~High~~ | ~~Very Low~~ | **Done.** Parser now reads `lensradius`/`focaldistance` from camera params. Also wired through Loom format. |
| ~~Wire up plastic material~~ | ~~High~~ | ~~Very Low~~ | **Done.** Added `"plastic"` case to `SceneBuilder.makeMaterial()` with `Kd`/`reflectance` fallback, `Ks`, `roughness`. |
| ~~Spatially varying mix material on GPU~~ | ~~High~~ | ~~Medium~~ | **Done.** GPU mix-material selection now samples the amount texture at the hit UV in wavefront and SPPM paths. Exact PBRT combined-BSDF evaluation remains a smaller material-model caveat. |
| ~~GPU normal mapping~~ | ~~High~~ | ~~Medium~~ | **Done.** PBRT `normalmap` parameters now feed a tangent-space normal-map texture slot in `GPU_Material`; wavefront shade queues and SPPM visible-point/photon passes apply it before bump mapping. |
| ~~Sobol sampler~~ | ~~Medium~~ | ~~Medium~~ | **Done.** `Sampler "sobol"` now instantiates a Sobol digital-net sampler instead of the Halton alias. Remaining sampler gaps are exact PBRT `SobolIntervalToIndex`/pixel-cell remapping, exact Owen-scrambling/table parity, and GPU `RaySamples` parity. |
| **True PBRT BSSRDF subsurface** | Medium | High | Replace the current spectral layered approximation with PBRT-style BSSRDF/probe-ray subsurface scattering. |

### Tier 2 — Medium Impact, Medium Effort

Common in complex scenes; improves compatibility with the broader PBRT v4 scene corpus.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| ~~Stratified sampler~~ | ~~Medium~~ | ~~Low~~ | **Done.** CPU sampler supports jittered `xsamples`/`ysamples` and deterministic PBRT-style `seed` plumbing; GPU wavefront warns when it approximates non-independent sampler behavior outside the camera/medium cleanup boundary. |
| Ptex texture support | Low | High | `ptex` remains absent; requires per-face texture storage/lookup and likely a Ptex dependency or compatible loader. |
| Portal light parity pass | Medium | High | Portal sampling exists; remaining work is PBRT-equivalent estimator/MIS validation in all environment-light contexts. |
| Animated transforms / motion blur | Medium | High | Requires `AnimatedTransform` with time interpolation, per-ray time sampling, and rebuilding acceleration structures or using motion keys. |

### Tier 3 — Niche, High Effort

Needed for specialized scenes; significant implementation work.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| Medium emission estimator parity | Medium | Medium | Homogeneous, uniform-grid, and RGB-grid PBRT `Le`/`Lescale` data now work in GPU wavefront and SPPM paths, including uniform-grid temperature blackbody emission. Medium `sigma_a`/`sigma_s` spectra are now packed as PBRT-style dense 360-830 nm tables and shader-sampled at rounded wavelengths. Remaining work is matching PBRT's exact absorption/null-event emission estimator, photometric normalization, and validation scenes. |
| NanoVDB volumes | Medium | High | Requires NanoVDB C library integration, 3D sparse texture upload, and grid traversal in Metal shaders. |
| Cloud medium parity | Medium | Medium | PBRT `cloud` now maps to a dense generated `GridMedium` with homogeneous majorant behavior and dense PBRT-style spectral coefficient packing. Remaining work is source-identical CloudMedium procedural storage/sampling, exact noise implementation validation, and reference-scene comparisons. |
| GPU RealisticCamera | Low | High | CPU lens-element tracing with exit-pupil sampling now exists. Remaining work is porting lens-table ray generation and aperture-image sampling to Metal wavefront/SPPM. |
| True PBRT subsurface scattering | Low | Very High | Dedicated BSSRDF/probe-ray queues and reference random-walk behavior. Current layered approximation is not exact. |
| True displacement mapping | Low | High | Requires adaptive tessellation driven by displacement texture. Increases geometry substantially. |
| NURBS parity refinement | Very Low | Medium | Basic scene-build tessellation and `point4 Pw` parsing exist; remaining work is adaptive tessellation/error control and closer validation against PBRT's NURBS conversion. |

### Tier 4 — Alternative Algorithms

Academic interest or specialized use cases. Not needed for scene compatibility.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| PBRT-exact BDPT endpoint/media parity | Low | High | GPU BDPT is now wired for requested `bdpt`, uses the Metal camera/light/medium traversal stack, and includes an explicit visible-point/light-subpath connection kernel with medium-event sampling, HG phase evaluation for medium vertices, homogeneous Beer transmittance, grid/RGB-grid ratio-tracked transmittance on explicit connections, and point/distant/spot/image-infinite/area/fallback-infinite light-subpath launches. The requested-BDPT path skips SPPM photon-density accumulation so low-sample previews are no longer polluted by sparse photon splats, image infinite lights launch from HDR environment-map importance samples, visible-point direct lighting and explicit light-subpath selection use PBRT-style global power light selection, visible-point NEE clamps after sampled-light PDF weighting and applies light-vs-BSDF MIS for non-delta area/image-infinite samples, requested BDPT stores per-depth camera visible points so later-bounce vertices receive NEE and explicit light-subpath connections, explicit GPU connections obey PBRT's `s + t - 2 <= maxDepth` strategy bound, camera paths that hit mesh emitters apply PBRT-style emission MIS, visible points carry camera-path PDF metadata for future endpoint-aware MIS and explicit connections use a local light-vs-camera MIS proxy and reject near-coincident vertices to avoid singular geometry fireflies, compact mesh-emitter light launches now use per-emitter triangle ranges with area-uniform PBRT shape PDFs and PBRT-style light-emission cosine throughput, and the shared SPPM/BDPT grid-medium helper now applies spectral `T_maj` ratios for null and real events. Remaining work is exact endpoint importance/PDFs/splats, full `SampleLe`/`PDF_Le` coverage, exact null-collision connection PDF bookkeeping, boundary-aware transmittance through arbitrary medium interfaces, full raw spectral-medium-table binding in all SPPM kernels, and PBRT's exact BDPT MIS strategy. |
| MLT integrator | Low | Very High | Metropolis light transport — inherently sequential. |
| Function/randomwalk integrators | Low | Medium | Dedicated CPU routes now exist for PBRT's diagnostic `function` integrator and surface-transport `randomwalk` estimator. `function` preserves PBRT's hard error for `Sampler "sobol"`; scenes should request `paddedsobol` for that diagnostic estimator. Remaining work is reporting minutiae for `function` and participating-medium random-walk parity. |
| SPPM parity pass | Low | High | GPU SPPM exists with PBRT `seed`, default radius/photon count, and scene-bound distant/fallback-infinite photon launch; remaining work is PBRT-equivalent light/photon sampling, remaining parameter coverage, and regression validation. |
| ~~`pmj02bn` sampler~~ | ~~Low~~ | ~~Medium~~ | **Done with caveat.** Scene declarations now use a deterministic PMJ-style sampler instead of independent fallback; exact PBRT precomputed PMJ02BN table parity and GPU sampler-packet parity remain caveats. |
| ~~`paddedsobol` sampler~~ | ~~Low~~ | ~~Medium~~ | **Done with caveat.** Scene declarations now use Sobol-backed samplers instead of independent fallback; exact PBRT Owen scrambling and GPU sampler-packet parity remain caveats. |
| ~~`zsobol` sampler~~ | ~~Low~~ | ~~Medium~~ | **Done with caveat.** Scene declarations now use Sobol-backed Morton/Z-order samplers instead of independent fallback, including PBRT's effective power-of-two sample-count behavior for non-power-of-two requests; exact PBRT digit permutation and GPU sampler-packet parity remain caveats. |
| `GBufferFilm` | Low | Medium | G-buffer output (normals, albedo, depth) for external denoisers. |
| ~~Crop window~~ | ~~Very Low~~ | ~~Low~~ | **Done.** `Film "rgb" "float cropwindow"` now restricts output resolution and offsets CPU/GPU camera samples into the full camera raster. |
| ~~Film filename / diagonal~~ | ~~Very Low~~ | ~~Very Low~~ | **Done.** `Film` `filename` and `diagonal` now survive PBRT parsing, scene building, `.loom` caching, and runtime `Film` creation. |

---

## Quick-Reference Scorecard

| Subsystem | Implemented | Stub/Alias | Missing | Parity |
|---|---|---|---|---|
| Materials | 12 PBRT names accepted | 2 model caveats | 0 names | ~88-90% |
| Lights | Direct + area names accepted | Portal/textured-emitter estimator caveats | 0 names | ~90% |
| Shapes | 8 PBRT names accepted + 4 extensions | Tessellated approximations | 0 PBRT-v4 names | ~88-90% |
| Cameras | 3 GPU-native + CPU realistic | GPU realistic approximation | 0 accepted-name gaps | ~82-85% |
| Samplers | 7 accepted | GPU/native scrambling and surface-sampling caveats | 0 names | 100% name coverage* |
| Integrators | 8 native/dedicated routes | 3 mapped/substituted | 0 names | ~55-60% |
| Textures | 12 accepted | Procedural/filter-footprint caveats | 1 (`ptex`) | ~90-92% |
| Media | 5 accepted | 5 compatibility/queue caveats | 0 names | ~70-72% |
| Filters | 5 | — | 0 | 100% |
| Film | RGB + crop window + metadata | Spectral transport internal only | 2 output film types | ~72-75% |

**Overall estimated feature parity: ~80%** for loading/rendering standard PBRT-v4 scenes, and lower for strict source-equivalent pixels in estimator-heavy scenes.
`*` Sampler names are covered, but exact PBRT Owen scrambling, PMJ02BN precomputed-table parity, and GPU wavefront sample-generation parity remain caveats. The current GPU warning is intentional: camera and medium sampling are cleaner now, but surface BSDF/direct-light/Russian-roulette samples still need a PBRT-style `RaySamples` packet or equivalent.
The remaining largest gaps are PBRT-exact BDPT endpoint/media parity, true MLT/LightPath, PBRT-equivalent SPPM validation, true BSSRDF subsurface, medium-emission estimator parity, full boundary-aware medium/interface parity, Ptex, participating-medium `randomwalk`, GPU RealisticCamera lens tracing, and missing film variants.
