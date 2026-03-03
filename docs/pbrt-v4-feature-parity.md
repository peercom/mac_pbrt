# PBRT v4 Feature Parity Status & Roadmap

> **Last updated:** 2026-03-03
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
11. [Implementation Roadmap](#11-implementation-roadmap)

---

## 1. Materials

| PBRT v4 Material | Status | GPU Type | Notes |
|---|---|---|---|
| `diffuse` / `matte` | Implemented | 0 | Lambertian BRDF |
| `mirror` | Implemented | 1 | Perfect specular reflection |
| `glass` / `dielectric` | Implemented | 2 | Smooth + rough variants |
| `metal` / `conductor` | Implemented | 3 | Artist + measured eta/k spectra |
| `plastic` | **Parser gap** | 4 | `PlasticMaterial` class, GPU type 4, and shade kernel all exist — but `SceneBuilder.makeMaterial()` has no `"plastic"` case, so scenes fall to `warnUnimplemented` |
| `coateddiffuse` | Implemented | 7 | LayeredBxDF with diffuse bottom |
| `coatedconductor` | Implemented | 8 | LayeredBxDF with conductor bottom |
| `thindielectric` | Implemented | 5 | Thin-film approximation |
| `hair` | Implemented | 6 | Marschner hair BCSDF |
| `mix` | **CPU only** | — | Parser builds `MixMaterial` correctly, but GPU encoding falls through to Matte (type 0, gray 0.5). No `MixMaterial` branch in `WavefrontIntegrator.swift` material dispatch; no mix handling in `Kernels.metal` |
| `interface` / `none` | Implemented | 2 | Glass with eta = 1.0 (transparent medium boundary) |
| `subsurface` | **Stub** | 0 | Mapped to `MatteMaterial` — no subsurface scattering |
| `diffusetransmission` | **Stub** | 0 | Mapped to `MatteMaterial` — no transmission component |
| `measured` | **Missing** | — | No parser case, no BSDF implementation |

**Summary:** 10 fully implemented, 1 parser gap (plastic), 1 CPU-only (mix), 2 stubs, 1 missing.

---

## 2. Lights

| PBRT v4 Light | Status | Notes |
|---|---|---|
| `point` | Implemented | Standard point light with spectrum |
| `distant` | Implemented | Parallel rays, scene-radius disk |
| `spot` | Implemented | Cone angle + falloff |
| `goniometric` | Implemented | IES-style angular distribution |
| `projection` | Implemented | Projective texture map |
| `infinite` (uniform) | Implemented | Constant environment light |
| `infinite` (image) | Implemented | HDR environment map with importance sampling |
| Area lights (diffuse) | Implemented | Emissive geometry (triangles, etc.) |
| Portal lights | **Missing** | No portal geometry tracking for environment lights |

**Summary:** All core light types implemented. Portal lights missing.

---

## 3. Shapes

| PBRT v4 Shape | Status | Notes |
|---|---|---|
| `sphere` | Implemented | Analytic + Metal RT acceleration |
| `cylinder` | Implemented | |
| `disk` | Implemented | |
| `cone` | Implemented | Tessellated to triangles |
| `paraboloid` | Implemented | Tessellated to triangles |
| `hyperboloid` | Implemented | Tessellated to triangles |
| `trianglemesh` | Implemented | Native Metal acceleration structure |
| `plymesh` | Implemented | PLY loader → triangle mesh |
| `bilinearmesh` | Implemented | Tessellated to triangles |
| `curve` | Implemented | Bezier curves, tessellated |
| `loopsubdiv` | **Missing** | Loop subdivision surfaces not implemented |
| `nurbs` | **Missing** | NURBS surfaces not implemented |

**Summary:** All common shapes implemented. Only loopsubdiv and nurbs missing.

---

## 4. Cameras

| PBRT v4 Camera | Status | Notes |
|---|---|---|
| `perspective` | Implemented | GPU + CPU paths |
| `orthographic` | Implemented | GPU + CPU paths |
| `spherical` | Implemented | Equirectangular + equal-area |
| Depth of Field | **Parser gap** | GPU camera struct has `lensRadius`/`focalDistance` fields, and `WavefrontIntegrator` passes them to GPU — but `Parser.swift` hardcodes `lensRadius: 0` and `focalDistance: 10`, ignoring scene file values |
| `realistic` | **Missing** | Lens-element simulation not implemented |
| `fisheye` | **Missing** | No fisheye projection |

**Summary:** 3 camera types working. DoF infrastructure exists but is disconnected at the parser. Realistic and fisheye cameras missing.

---

## 5. Samplers

| PBRT v4 Sampler | Status | Notes |
|---|---|---|
| `independent` | Implemented | Uniform random |
| `halton` | Implemented | Low-discrepancy Halton sequence |
| `sobol` | **Aliased** | Parsed but silently replaced with `HaltonSampler` (with warning) |
| `stratified` | **Missing** | Falls back to `IndependentSampler` |
| `pmj02bn` | **Missing** | Falls back to `IndependentSampler` |
| `paddedsobol` | **Missing** | Falls back to `IndependentSampler` |
| `zsobol` | **Missing** | Falls back to `IndependentSampler` |

**Summary:** 2 samplers implemented, 1 aliased, 4 missing (all fall back gracefully).

---

## 6. Integrators

| PBRT v4 Integrator | Status | Notes |
|---|---|---|
| `volpath` (GPU wavefront) | Implemented | Full 15-kernel wavefront path tracer with volumetric support |
| `path` / `volpath` (CPU) | **Minimal** | `SamplerIntegrator` does direct lighting + specular bounces only; no full path tracing |
| `simplepath` | **Missing** | |
| `bdpt` | **Missing** | Bidirectional path tracing |
| `mlt` | **Missing** | Metropolis light transport |
| `sppm` | **Missing** | Stochastic progressive photon mapping |

**Summary:** GPU wavefront integrator is the primary and fully-featured path. CPU integrator is minimal.

---

## 7. Textures

| PBRT v4 Texture | Spectrum | Float | Notes |
|---|---|---|---|
| `imagemap` | Implemented | Implemented | MIPMap filtering, GPU texture cache (768 MB) |
| `constant` | Implemented | Implemented | |
| `scale` | Implemented | Implemented | |
| `checkerboard` | Implemented | Implemented | 2D only; 3D variant not implemented |
| `mix` | Implemented | Implemented | Lerp between two textures |
| `fbm` | — | Implemented | Float only (no spectrum variant) |
| `wrinkled` | — | Implemented | Float only (no spectrum variant) |
| `bilerp` | **Missing** | **Missing** | No parser case |
| `marble` | **Missing** | **Missing** | |
| `windy` | **Missing** | **Missing** | |
| `dots` | **Missing** | **Missing** | |
| `uv` | **Missing** | **Missing** | |
| `ptex` | **Missing** | **Missing** | Per-face texture (Ptex library) |

**Summary:** 7 texture types implemented (5 full, 2 float-only). 6 missing.

---

## 8. Media

| PBRT v4 Medium | Status | Notes |
|---|---|---|
| `homogeneous` | Implemented | Delta tracking on GPU, absorption + scattering |
| `uniformgrid` | Implemented | `GridMedium` → 3D texture + null-collision delta tracking |
| `nanovdb` | **Missing** | OpenVDB/NanoVDB volume loading not implemented |
| `cloud` | **Missing** | Cloud medium (PBRT v4 extension) |

**Summary:** Homogeneous and grid media working. NanoVDB missing.

---

## 9. Film & Filters

### Filters

| PBRT v4 Filter | Status |
|---|---|
| `gaussian` | Implemented |
| `triangle` | Implemented |
| `box` | Implemented |
| `mitchell` | Implemented |
| `sinc` (Lanczos) | Implemented |

All five PBRT v4 filters are implemented.

### Film

| Feature | Status | Notes |
|---|---|---|
| RGB film output | Implemented | HDR (EXR) and LDR (PNG) |
| Color spaces | Implemented | sRGB, DCI-P3, Rec2020, ACES |
| Tone mapping | Implemented | |
| Spectral rendering | Implemented | D65 illuminant, 4-wavelength packets, CIE XYZ sensor |
| EXR multi-channel | **Missing** | No arbitrary AOV / multi-layer EXR output |
| Crop window | **Missing** | No pixel sub-region rendering |
| `GBufferFilm` | **Missing** | No G-buffer output film |

---

## 10. Other Features

| Feature | Status | Notes |
|---|---|---|
| BVH (geometry) | Implemented | SAH BVH + Metal acceleration structures |
| Light BVH | Implemented | Flux + cone clustering for importance sampling |
| Bump mapping | Implemented | Height-map finite-difference normals in all 6 shade kernels |
| Alpha cutout | Implemented | GPU intersection kernels discard hits below alpha threshold |
| Instancing | Implemented | Metal instance acceleration structures |
| Spectral rendering | Implemented | RGB2Spec, full spectral pipeline |
| MetalFX denoiser | Implemented | Temporal denoiser for GPU wavefront path |
| True displacement | **Missing** | No mesh tessellation from displacement maps |
| Animated transforms | **Missing** | `ActiveTransform` parsed but ignored; no per-ray time sampling; shutter open/close used for exposure only |
| True SSS | **Missing** | Random-walk subsurface scattering not implemented |
| Normal mapping | **Missing** | Only bump (height) maps; no tangent-space normal maps |

---

## 11. Implementation Roadmap

### Tier 1 — High Impact, Low-Medium Effort

These fixes unlock many existing PBRT v4 scenes with minimal code changes.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| **Fix DoF parsing** | High | Very Low | `Parser.swift` hardcodes `lensRadius: 0`. Read `lensradius` and `focaldistance` from camera params and pass to camera constructor. ~10 lines. |
| **Wire up plastic material** | High | Very Low | Add `case "plastic"` to `SceneBuilder.makeMaterial()` constructing `PlasticMaterial`. GPU type 4 and shade kernel already exist. ~20 lines. |
| **Fix mix material on GPU** | High | Medium | Option A: Flatten at build time — resolve the mix to one of the two sub-materials based on the mix amount. Option B: Encode both sub-materials and add GPU dispatch. Option A is simpler but lossy for spatially-varying mix textures. |
| **Sobol sampler** | Medium | Medium | Replace Halton alias with a proper Sobol sequence. Requires Sobol direction vectors and scrambling. Benefits convergence for many-sample renders. |
| **Subsurface → diffuse transmission** | Medium | Medium | Replace the Matte stub with a diffuse-transmission approximation (Christensen-Burley or dipole). More correct than pure Lambertian for translucent materials. |

### Tier 2 — Medium Impact, Medium Effort

Common in complex scenes; improves compatibility with the broader PBRT v4 scene corpus.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| `diffusetransmission` material | Medium | Medium | Implement `DiffuseTransmissionBxDF` — Lambertian reflection + transmission. New GPU material type. |
| Stratified sampler | Medium | Low | Jittered grid sampling. Straightforward to implement on CPU; GPU variant needs per-pixel state. |
| Loop subdivision | Medium | Medium | Subdivision surface evaluation at build time (tessellate to triangles before GPU upload). |
| `bilerp` texture | Low | Low | Bilinear interpolation of 4 corner values. Simple to add. |
| Missing procedural textures | Low | Low-Med | `marble`, `dots`, `windy`, `uv` — mostly noise-based; can be evaluated on CPU and baked to image textures for GPU. |
| Portal lights | Medium | High | Requires portal geometry tracking, visibility-aware environment light sampling, and changes to the light sampling kernel. |
| Animated transforms / motion blur | Medium | High | Requires `AnimatedTransform` with time interpolation, per-ray time sampling, and rebuilding acceleration structures or using motion keys. |

### Tier 3 — Niche, High Effort

Needed for specialized scenes; significant implementation work.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| NanoVDB volumes | Medium | High | Requires NanoVDB C library integration, 3D sparse texture upload, and grid traversal in Metal shaders. |
| Realistic camera | Low | High | Lens-element tracing with exit-pupil sampling. Entirely new camera model. |
| Measured BSDFs | Low | High | Requires loading measured BSDF data (e.g., MERL database), tabulated lookup + interpolation on GPU. |
| True subsurface scattering | Low | Very High | Random-walk SSS in volumetric media. Requires path tracing inside geometry with BSSRDF sampling. Major kernel changes. |
| True displacement mapping | Low | High | Requires adaptive tessellation driven by displacement texture. Increases geometry substantially. |
| NURBS | Very Low | Medium | NURBS evaluation + tessellation at build time. Rarely used in modern scenes. |

### Tier 4 — Alternative Algorithms

Academic interest or specialized use cases. Not needed for scene compatibility.

| Feature | Impact | Effort | Details |
|---|---|---|---|
| BDPT integrator | Low | Very High | Bidirectional path tracing — difficult to parallelize on GPU. |
| MLT integrator | Low | Very High | Metropolis light transport — inherently sequential. |
| SPPM integrator | Low | Very High | Stochastic progressive photon mapping. |
| `pmj02bn` sampler | Low | Medium | Progressive multi-jittered sequences. |
| `paddedsobol` sampler | Low | Medium | Padded Sobol sequences with Owen scrambling. |
| `zsobol` sampler | Low | Medium | Ziggurat-stratified Sobol. |
| `GBufferFilm` | Low | Medium | G-buffer output (normals, albedo, depth) for external denoisers. |
| Crop window | Very Low | Low | Restrict rendering to a pixel sub-region. Trivial but rarely needed. |

---

## Quick-Reference Scorecard

| Subsystem | Implemented | Stub/Alias | Missing | Parity |
|---|---|---|---|---|
| Materials | 10 | 3 | 1 | ~71% |
| Lights | 8 | — | 1 | ~89% |
| Shapes | 10 | — | 2 | ~83% |
| Cameras | 3 (+DoF infra) | — | 2 | ~60% |
| Samplers | 2 | 1 | 4 | ~29% |
| Integrators | 1 (full GPU) | 1 (minimal CPU) | 3 | ~33% |
| Textures | 7 | — | 6 | ~54% |
| Media | 2 | — | 2 | ~50% |
| Filters | 5 | — | 0 | 100% |
| Film | Core done | — | 3 | ~60% |

**Overall estimated parity: ~70%** of PBRT v4 features that matter for rendering standard scenes.
Tier 1 fixes alone would push this to ~80%.
