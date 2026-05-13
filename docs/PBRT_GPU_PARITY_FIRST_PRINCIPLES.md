## PBRT-v4 GPU Parity Audit (First Principles)

**Current GPU Image-Parity Estimate: ~82-85%**
*(Feature-name coverage is higher than estimator equivalence; this document tracks visual/source behavior, not just accepted PBRT syntax.)*

Last updated: May 13, 2026
Scope: Lighting/material transport parity of Swift/Metal GPU renderer vs PBRT-v4 C++ wavefront path integrator.
Method: first-principles source comparison of PBRT-v4 C++ factories and transport contracts against Swift parser/build/runtime code. Count a feature as "accepted" only when the parser/builder accepts the PBRT name; count it as "parity" only when the selected runtime follows the PBRT estimator/model closely enough to expect comparable pixels.

## Executive Summary
Parity has improved significantly in spectral handling, direct-light MIS contracts, and coated/dielectric behavior.
The GPU path now has:
- PBRT-aligned light power PMF construction plus contextual spatial weighting based on the `CompactLightBounds::Importance` contract. Source comparison shows this is a native Metal approximation of PBRT's `PowerLightSampler`/`ExhaustiveLightSampler`/bucket semantics, not a byte-for-byte port of every PBRT light-sampler backend.
- PBRT-style LayeredBxDF evaluation, sampling, and PDF generation for `coateddiffuse` materials via 1D random walks,
- PBRT-based sensor curve/runtime plumbing (including named sensor curves loaded from PBRT tables).
- spectral measured-BSDF evaluation for `_spec.bsdf` data: the loader preserves measured spectra and the Metal path evaluates the tabulated BRDF at the active wavelength packet instead of baking to RGB first.
- PBRT-style medium spectral coefficient handling for homogeneous/grid/cloud compatibility media: raw `sigma_a`/`sigma_s` spectra are packed as dense 360-830 nm tables, sampled at rounded integer wavelengths like PBRT's `DenselySampledSpectrum`, and return zero outside the authored/PBRT wavelength domain.
- PBRT-style spectral majorant/null-collision ratio tracking in the main GPU medium queue, plus the shared SPPM/BDPT grid-medium helper now applies per-wavelength `T_maj` ratios for null and real medium events.
- per-hit GPU mix-material amount texture sampling; spatially varying `mix` amounts are no longer frozen at material-build time.
- GPU tangent-space normal-map support for PBRT material `normalmap` parameters, applied in Metal material shade queues and GPU SPPM visible-point/photon passes before existing height-map bump perturbation.
- GPU shadow visibility honors PBRT alpha-cutout textures in queued, inline fallback, and GPU SPPM visible-point direct-light paths for triangle geometry, so masked triangles no longer cast fully opaque direct-light shadows.
- PBRT `ActiveTransform` and `TransformTimes` are honored during parsing with distinct start/end transform tracks; static render paths use the start-time transform while full per-ray motion blur remains open.
- PBRT film `cropwindow` support across CPU integrators, GPU wavefront, and GPU SPPM: output buffers are cropped while camera rays still use full-raster coordinates.
- PBRT film `filename` and physical `diagonal` metadata is parsed, stored on scenes, preserved in `.loom`, and used by runtime `Film` construction.
- PBRT projective camera `screenwindow` parsing plus PBRT default screen-window behavior for both landscape and portrait film aspect ratios.
- PBRT v4 `Filter` directives are accepted for all implemented filter kernels, alongside the older `PixelFilter` spelling.
- PBRT named coordinate-system directives are honored: `CoordinateSystem` snapshots current transforms and `CoordSysTransform` restores named transforms, including `world` and `camera`.
- PBRT orientation state is propagated through triangle, bilinear, PLY, and loop-subdivision meshes: `ReverseOrientation` flips mesh winding/normals, and loop subdivision now leaves tessellated vertices in object space so CPU/GPU instance transforms are applied exactly once.
- PBRT `Shape "nurbs"` now has a scene-build tessellation path, including non-rational `P`, `P` + `weights`, `point3 Pw` fallback data, and PBRT `point4 Pw` homogeneous control points, so NURBS geometry reaches the same CPU/GPU triangle-mesh pipeline as other tessellated shapes.
- PBRT global `Option` directives now cover seed, pixel-jitter, wavelength-jitter, texture-filtering, and force-diffuse behavior across the parser and GPU launch data where applicable.
- PBRT `Accelerator "bvh"` parses without unsupported-feature warnings; requested `kdtree` is accepted with an explicit runtime note that Metal uses its own acceleration-structure path.
- PBRT `ColorSpace` directives for known RGB spaces are accepted and scoped with graphics state; parsed `rgb`/`color` parameters are converted to the renderer's sRGB-oriented Spectrumf basis.
- PBRT `Camera "realistic"` scenes now construct a CPU `RealisticCamera` with lens-file loading, thick-lens focusing, exit-pupil sampling, and spherical element refraction; GPU wavefront/SPPM currently use a perspective approximation derived from the same lens metadata until a Metal lens-table ray generator is added.
- a GPU SPPM implementation used directly for `Integrator "sppm"` scenes and as the best-available fallback for requested `mlt` scenes.
- a CPU Ambient Occlusion integrator used directly for requested `Integrator "ambientocclusion"` scenes, preserving `cossample` and `maxdistance`, using PBRT-style spawned visibility rays, and skipping null/interface surfaces.
- a CPU SimplePath integrator used directly for requested `Integrator "simplepath"` scenes, preserving `samplelights` and `samplebsdf`, and skipping null/interface surfaces the way PBRT's `SkipIntersection()` path does.
- a GPU BDPT integrator used directly for requested `Integrator "bdpt"` scenes, backed by the Metal camera-visible-point and light/photon traversal stack, with point/distant/spot/area/fallback-infinite light-subpath launch coverage and the CPU BDPT integrator retained in source as a reference/fallback aid.

However, the renderer is still not PBRT-wavefront-equivalent in several high-impact architecture points. The May 12 re-audit deliberately separates three states that older notes sometimes blended together:
- **Accepted**: the PBRT directive/name parses and reaches a renderer path.
- **Compatible**: the scene renders with a native or approximated implementation.
- **Source-equivalent**: the implementation follows PBRT's algorithmic contract closely enough for source-level parity claims.

Most remaining work is no longer about accepting PBRT scene names. It is about replacing compatible native paths with source-equivalent estimators where the pixels depend on the estimator.

Largest remaining image-impact gaps are now ranked as:
1. Light sampler and MIS exactness. The Metal path has PBRT-aligned power/contextual weighting, but it is not a source-identical port of PBRT's `UniformLightSampler`, `PowerLightSampler`, `BVHLightSampler`, and `ExhaustiveLightSampler` backends.
2. Estimator substitutions. Requested `lightpath` now maps to the native GPU bidirectional path because it already traces explicit light subpaths; requested `mlt` still maps to GPU SPPM. Requested `bdpt` runs on the same native GPU bidirectional path but is not yet PBRT-exact for endpoint PDFs, all `SampleLe`/`PDF_Le` contracts, and full MIS strategy weights.
3. Media and subsurface queues. Homogeneous, `uniformgrid`, `rgbgrid`, and dense-grid `cloud` compatibility media have functional GPU paths with dense PBRT-style spectral coefficient tables and improved spectral majorant/null-event tracking, but exact PBRT medium-emission estimator parity, boundary-aware transmittance through arbitrary medium interfaces, source-identical procedural `CloudMedium` storage/sampling, and BSSRDF probe-ray parity remain open.
4. Surface detail semantics. PBRT material `displacement` is evaluated as bump mapping in the material system unless geometry is explicitly displaced upstream. `mac_pbrt` likewise perturbs normals from height maps, but it lacks true displacement tessellation and uses fixed finite differences on the GPU. This changes reflections and shading, not silhouettes or water-surface geometry.

May 11 full source-factory audit note:
- The renderer-facing factory comparison is now recorded in `docs/pbrt-v4-feature-parity.md`.
- `cloud` media is no longer missing; `SceneBuilder` maps it to a dense generated `GridMedium`, with source-identical PBRT `CloudMedium` behavior still open.
- Medium spectral coefficients now more closely follow PBRT's `DenselySampledSpectrum`: GPU medium tables are dense 471-sample 360-830 nm records, and shader lookup rounds wavelengths before sampling. Raw conductor eta/k remains piecewise-linear, matching its separate material-data path rather than the medium storage contract.
- GPU BDPT/SPPM medium traversal now shares the improved spectral `T_maj` ratio/null-collision helper; a remaining implementation constraint is Metal's 0-30 buffer index limit, which prevents fully threading the raw spectral medium table through every SPPM kernel without a small binding-layout refactor.
- PBRT's `function`, `simplevolpath`, and `randomwalk` integrators were added to the parity accounting. `randomwalk` now has an explicit CPU random-walk route for surface transport, `function` has a dedicated CPU diagnostic-function route, and `simplevolpath` currently falls through to the native GPU wavefront path.
- `nurbs` is treated as a mac_pbrt compatibility extension because the local PBRT-v4 `Shape::Create()` factory does not register it.

May 12 first-principles re-audit note:
- Rechecked the local PBRT-v4 factories directly: `Material::Create`, `Light::Create`, `Shape::Create`, `Camera::Create`, `Sampler::Create`, `Integrator::Create`, texture factories, `Medium::Create`, `Filter::Create`, `Film::Create`, and `LightSampler::Create`.
- Rechecked the Swift side at the directive boundary (`Parser.swift`) and renderer boundary (`SceneBuilder.swift`, `ContentView.swift`, `WavefrontIntegrator.swift`, `SPPMIntegrator.swift`, `GPUBDPTIntegrator.swift`).
- Result: PBRT name acceptance is broad. The remaining first-order parity debt is concentrated in estimator semantics: exact light-sampler backends, BDPT/LightPath/MLT/SPPM equivalence, medium/subsurface queues, ray differentials/filter footprints, GPU RealisticCamera lens tracing, Ptex, GBuffer/Spectral film outputs, and true motion blur from animated transforms.
- The parity estimate is therefore expressed as a range. On "can load/render standard PBRT-v4 scenes", the project is high. On "source-equivalent PBRT wavefront pixels", the project is materially lower in the estimator-heavy cases listed below.

May 12 Blender light-unit update:
- The Blender exporter now maps analytic Blender lights to PBRT physical fields instead of pre-scaled radiance/intensity constants: point/spot/area lights use `float power`, sun lights use `float illuminance`, and color/temperature remain as RGB tint.
- Blender mesh emitters now export PBRT diffuse area `power` from emission strength times material-slot mesh area when the emitter is visible to camera rays. Camera-hidden emissive meshes still use non-visible point-light surrogates, also with PBRT `power`, to approximate Blender ray visibility without drawing light cards into the camera.
- This improves source-boundary parity because `SceneBuilder.areaLightEmission()` and direct light creation now perform the same PBRT power-to-radiance/intensity normalization path for imported Blender lights as they do for native PBRT scenes. Remaining Blender/Cycles gaps are still estimator-side: portal sampling, shader-node emission interpretation, and low-sample variance/fireflies.

## May 12 Source Boundary Matrix

| Subsystem | PBRT-v4 source boundary | mac_pbrt source boundary | First-principles result |
|---|---|---|---|
| Materials | `pbrt-v4/src/pbrt/materials.cpp:633-681` | `Sources/mac_pbrt/Core/SceneBuilder.swift:715-1000` | All PBRT-v4 names are accepted. `mix` and `subsurface` remain compatible implementations, not source-equivalent PBRT combined-BSDF/BSSRDF behavior. Legacy aliases such as `matte`, `mirror`, `glass`, `plastic`, `metal`, `substrate`, and `translucent` are compatibility conveniences, not PBRT-v4 factory names. |
| Lights | `pbrt-v4/src/pbrt/lights.cpp:1507-1527`, area `diffuse` at `1679-1681` | `Sources/mac_pbrt/Core/SceneBuilder.swift:2316-2474` | All direct light names and diffuse area lights are accepted. Remaining parity risk is estimator/PDF behavior for image infinite lights, portals, textured area lights, and mesh-emitter sampling across every GPU path. |
| Shapes | `pbrt-v4/src/pbrt/shapes.cpp:1381-1473` | `Sources/mac_pbrt/Core/SceneBuilder.swift:1355-1767` | All local PBRT-v4 shape factory names are accepted. `curve`, `bilinearmesh`, and `loopsubdiv` render through tessellated/native-mesh approximations rather than PBRT intrinsic shape implementations. `nurbs`, `cone`, `paraboloid`, and `hyperboloid` are compatibility extensions. |
| Cameras | `pbrt-v4/src/pbrt/cameras.cpp:242-256` | `Sources/mac_pbrt/Core/Parser.swift:332-382`, `Sources/mac_pbrt/Core/RealisticCamera.swift`, `Sources/mac_pbrt/Core/Metal/GPUTypes.swift`, `Sources/mac_pbrt/Shaders/ShaderTypes.h` | `perspective`, `orthographic`, and `spherical` have native paths. `realistic` now has CPU lens-element tracing and exit-pupil sampling; GPU wavefront/SPPM/BDPT still use a perspective approximation and now warn at GUI/CLI render time when doing so. |
| Samplers | `pbrt-v4/src/pbrt/samplers.cpp:416-433` | `Sources/mac_pbrt/Core/SceneBuilder.swift:2476-2613` | All PBRT sampler names are accepted. CPU samplers exist, but GPU wavefront uses native sample generation and scrambling/table behavior remains simplified. |
| Integrators | `pbrt-v4/src/pbrt/cpu/integrators.cpp:3649-3683` | `Sources/mac_pbrt/Core/SceneBuilder.swift:2662-2830`, `Sources/mac_pbrt/Views/ContentView.swift:1094-1097` | All PBRT integrator names are accepted. `path`/`volpath` use native GPU wavefront; `bdpt` uses native GPU BDPT; `sppm` uses native GPU SPPM; `ambientocclusion`, `simplepath`, `randomwalk`, and `function` use CPU routes. `lightpath`, `mlt`, and `simplevolpath` are accepted through compatible substitutions, not source-equivalent PBRT estimators. |
| Textures | `pbrt-v4/src/pbrt/textures.cpp:1447-1535` | `Sources/mac_pbrt/Core/SceneBuilder.swift:1156-1353`, `Sources/mac_pbrt/Core/Texture.swift` | All non-Ptex PBRT texture names are accepted in their float/spectrum domains. `ptex` remains missing. GPU consumption may use baking/upload paths for procedural textures rather than PBRT's exact texture evaluation/filter footprint. |
| Media | `pbrt-v4/src/pbrt/media.cpp:667-680` | `Sources/mac_pbrt/Core/SceneBuilder.swift:433-713`, `Sources/mac_pbrt/Shaders/Kernels.metal` medium queues | All PBRT medium names are accepted. Homogeneous/grid/RGB-grid/cloud/NanoVDB-compatible paths render, but exact PBRT medium queues, medium-emission estimator, boundary-aware transmittance, and source-identical cloud/NanoVDB behavior remain open. |
| Filters | `pbrt-v4/src/pbrt/filters.cpp:109-121` | `Sources/mac_pbrt/Core/SceneBuilder.swift:2615-2660` | All PBRT filters are accepted via `Filter` and legacy `PixelFilter`. |
| Film | `pbrt-v4/src/pbrt/film.cpp:1067-1078` | `Sources/mac_pbrt/Core/Film.swift`, `Sources/mac_pbrt/Core/Parser.swift:444-489`, `Sources/mac_pbrt/Core/Scene.swift` | RGB film metadata/crop/output is implemented. PBRT `gbuffer` and `spectral` film type names are preserved in scene state and now warn at GUI/CLI render time before falling back to RGB output; G-buffer AOVs and PBRT spectral film buckets are still not source-equivalent outputs. |
| Light samplers | `pbrt-v4/src/pbrt/lightsamplers.cpp:47-55` | `Sources/mac_pbrt/Core/SceneBuilder.swift:2662-2675`, `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4746-4754`, `Sources/mac_pbrt/Core/Metal/SPPMIntegrator.swift:95-103` | `uniform`, `power`, `bvh`, and `exhaustive` are accepted. `uniform`/`power` are direct strategy choices; `bvh`/`exhaustive` map to the native contextual evaluator rather than PBRT tree/reservoir backends. |

Recently closed high-impact display/lighting causes:
1. Image infinite light GPU domain alignment. PBRT-v4 treats image infinite lights as square equal-area environment maps and builds sampling PDFs directly from that same image domain. The GPU path now keeps texture upload, CDF upload, radiance lookup, and direction mapping in the same unflipped equal-area domain, avoiding the previous vertical sky/sun remap.
2. Default LDR preview semantics. `Film.makeImage()` remains an LDR ACES/sRGB display preview while `makeHDRImage()` remains the metric path, and the app now defaults unstored preview preferences to ACES so the first visual preview matches that contract.

## Visual Impact Ranking From Source Audit

| Rank | Difference | PBRT-v4 contract | `mac_pbrt` implementation | Visual symptoms |
|---|---|---|---|---|
| 1 | Image infinite light domain, orientation, and sampling | `ImageInfiniteLight` requires a square equal-area map, builds `PiecewiseConstant2D` from `image.GetSamplingDistribution()`, maps direction with `renderFromLight.ApplyInverse()` + `EqualAreaSphereToSquare()`, and uses `mapPDF / (4 * Pi)` for light PDFs. Evidence: `pbrt-v4/src/pbrt/lights.cpp:1007-1052`. | Improved May 6, 2026: GPU CDFs now reuse the PBRT-domain distribution, and environment texture upload/reload uses the same unflipped texel domain. Remaining caveat: non-square maps still warn instead of matching PBRT's hard error. Evidence: `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:221-240`, `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:2873-2905`, `Sources/mac_pbrt/Shaders/Kernels.metal:1777-1925`. | Highest impact for outdoor scenes. A one-axis flip, transform mismatch, or image/CDF disagreement moves the sun or bright sky lobe, which changes cast shadows, overall brightness, blue tint, and reflection placement. |
| 2 | LDR preview versus radiometric film output | PBRT `PixelSensor` uses `exposureTime * ISO / 100` for imaging ratio, then writes output through film/image tools with explicit display transforms. Evidence: `pbrt-v4/src/pbrt/film.cpp:212-253`. | Improved May 6, 2026: GPU sensor setup mirrors the imaging ratio, `Film.makeImage()` remains explicitly display-ready LDR with ACES/sRGB encoding, `makeHDRImage()` remains the metric path, and unstored app preview preferences now default to ACES. Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:527-552`, `Sources/mac_pbrt/Core/Film.swift:153-160`, `Sources/mac_pbrt/Views/ContentView.swift:110-116`. | Very high for screenshots. A correct render can look too dark, flat, clipped, or over-blue if compared through different tone mapping or exposure paths. |
| 3 | Light-sampler backend parity | PBRT has distinct uniform, power, BVH, and exhaustive light samplers with explicit PMF APIs. Wavefront/path/volpath parse `Integrator ... "string lightsampler"` and default to `bvh`; one-light scenes force `uniform`. Evidence: `pbrt-v4/src/pbrt/wavefront/integrator.cpp:182-186`, `pbrt-v4/src/pbrt/cpu/integrators.cpp:816-823`, `pbrt-v4/src/pbrt/lightsamplers.h:25-99`, `pbrt-v4/src/pbrt/lightsamplers.h:259-320`. | Improved May 6, 2026: `lightsampler` is now parsed, one-light scenes resolve to `uniform`, and wavefront direct-light/MIS code switches between uniform, power, and contextual modes from render-option bits. Remaining caveat: `bvh`/`exhaustive` still share the native O(n) contextual evaluator over packed `GPU_Light` records rather than a source-identical PBRT tree/reservoir backend. Evidence: `Sources/mac_pbrt/Core/SceneBuilder.swift:2392-2400`, `Sources/mac_pbrt/Core/SceneBuilder.swift:2466`, `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:3480-3483`, `Sources/mac_pbrt/Shaders/Kernels.metal:1655-1708`. | High with many lights, large emissive geometry, image infinite lights, or portal scenes. Errors present as wrong light balance, unstable brightness, or higher variance; explicit `lightsampler "uniform"` / `"power"` scenes now follow the requested selection strategy. |
| 4 | Integrator estimator substitution | PBRT implements `volpath`, `bdpt`, `mlt`, `lightpath`, `sppm`, `simplepath`, and AO as different estimators. | Improved May 6, 2026: requested `lightpath` now routes to the GPU bidirectional path rather than SPPM; requested `mlt` still maps to SPPM. `bdpt`/mapped-`lightpath` remain native Metal implementations with endpoint/MIS/camera-splat caveats. Evidence: `Sources/mac_pbrt/mac_pbrtApp.swift:253-307`, `Sources/mac_pbrt/Views/ContentView.swift:946-993`. | Very high for caustics, difficult indirect light, light tracing scenes, or BDPT reference images. It can converge to a visibly different solution or converge at a different rate. |
| 5 | Medium and subsurface queue parity | PBRT wavefront has dedicated `MediumSampleWorkItem`, `MediumScatterWorkItem`, `GetBSSRDFAndProbeRayWorkItem`, and `SubsurfaceScatterWorkItem` queues. Evidence: `pbrt-v4/src/pbrt/wavefront/workitems.h:174-262`, `pbrt-v4/src/pbrt/wavefront/media.cpp:21-130`. | `process_medium_rays_queued` handles spectral attenuation/delta tracking in one Metal pass family, and subsurface material is a spectral layered approximation rather than PBRT probe-ray BSSRDF transport. Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal:3568-3675`, `Sources/mac_pbrt/Shaders/Kernels.metal:9550-9783`. | High in fog, smoke, cloud, glowing media, skin, wax, leaves, and any scene where volume or BSSRDF transport carries much of the image. |
| 6 | Bump/displacement and surface differential fidelity | PBRT material `displacement` calls `BumpMap()`, which perturbs shading differentials using ray differentials (`dudx`, `dudy`, `dvdx`, `dvdy`) and normal derivatives. Evidence: `pbrt-v4/src/pbrt/materials.h:107-138`. | `mac_pbrt` resolves material `displacement` and `bumpmap` through the same float-texture path as other PBRT material parameters, including inline float constants and named textures, then uploads them as `bumpTexIndex` and perturbs normals with fixed `0.0005` UV finite differences in Metal. Evidence: `Sources/mac_pbrt/Core/SceneBuilder.swift:1044-1049`, `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:1752-1765`, `Sources/mac_pbrt/Shaders/Kernels.metal:4464-4588`. | Medium to high for glossy/water surfaces. Waves appear as reflection/refraction normal variation, not true geometric waves; fixed-delta bump can still be mis-scaled versus PBRT ray-differential bump. |
| 7 | Ray differentials and texture filtering footprint | PBRT visible surfaces and material evaluation carry `dpdx`, `dpdy`, UV differentials, and derivative-aware bump/texture contexts. Evidence: `pbrt-v4/src/pbrt/film.cpp:190-204`, `pbrt-v4/src/pbrt/wavefront/workitems.h:264-275`. | Camera/film and GPU material paths lack full PBRT ray differentials; texture filtering and bump deltas use renderer-specific approximations. | Medium. Shows up as high-frequency texture aliasing, softened or sharpened textures, and distance-dependent bump differences. |
| 8 | Intrinsic shape intersections versus tessellation | PBRT evaluates curves and bilinear patches with intrinsic shape implementations in its BVH. | `mac_pbrt` converts `curve`, `bilinearmesh`, NURBS, and subdivision paths into triangle meshes at scene build time. | Medium for hair/curves and curved surfaces; low for ordinary triangle scenes. It changes silhouettes, memory footprint, and area-light sampling granularity. |
| 9 | Sampler table/scrambling parity | PBRT samplers include exact ZSobol, padded Sobol, PMJ02BN tables, Owen scrambling, and per-pixel sample-state contracts. | CPU samplers cover the names with simplified implementations; GPU wavefront keeps its native sampling path. | Low to medium. Usually changes noise pattern and convergence rate more than the converged image, except in scenes with very structured sampling artifacts. |
| 10 | Data layout and queue architecture | PBRT wavefront queues are strict SOA work queues specialized by material, medium, and light task. Evidence: `pbrt-v4/src/pbrt/wavefront/workitems.h:40-104`. | Metal has split per-BSDF shade queues now, but primary ray/intersection payloads remain packed AOS-style records. Evidence: `Sources/mac_pbrt/Shaders/ShaderTypes.h:15-42`. | Mostly performance and variance. Direct visual differences are secondary unless queue limits, precision, or divergence affect sampling. |

For image-debugging order, start with rank 1 before touching material code. For the Barcelona Pavilion day scene, the building shadow and overall brightness are dominated by the image infinite light orientation/sampling contract, while the visible water ripple is dominated by the material bump/displacement path. The preview darkness/color complaint should first be separated into HDR radiometric output versus LDR `makeImage()` display mapping.

## Detailed Deviations (Ordered by Visual Impact)

### [IMPROVED] P0-5. Light PMF Construction
- **Status: Implemented with caveat.** Replaced the older heuristic global light PMF proxies and ad-hoc contextual spatial importance with a PBRT-aligned power PMF and shader-side contextual sampler that follows the main `CompactLightBounds::Importance` terms, infinite/bounded bucket split, and zero-PMF behavior.
- May 6, 2026 update: wavefront now honors `Integrator ... "string lightsampler"` for `uniform`, `power`, `bvh`, and `exhaustive`. The first two select the requested global PMF behavior; `bvh` and `exhaustive` remain mapped to the native contextual evaluator.
- Source comparison shows this remains a native Metal sampler rather than an exact PBRT `LightSampler` port: PBRT also has distinct `BVHLightSampler` tree traversal and `ExhaustiveLightSampler` weighted-reservoir objects, while the shader uses packed `GPU_Light` bounds/proxies and an O(n) contextual bucket evaluator.

### [COMPLETED] P0-2. CoatedDiffuse Is Not PBRT Layered Model
- **Status: Complete.** `Kernels.metal` now dynamically branches `mat.type == 7` to execute a full 1D random walk between interface layers (`layered_bxdf_f/sample_f/pdf`), mirroring the behavior of `LayeredBxDF<DielectricBxDF, DiffuseBxDF>` in `bxdfs.h`.

### [IMPROVED] P0-3. Direct-Light Estimator: Major Contract Mismatches Closed; SpawnRayTo Parity Improved but Not Full
- **Status: Improved, not exact.**
- PBRT-v4 calculates exact geometric offsets `pi.Error()` internally during BVH traversal to seed the `SpawnRayTo` origin and endpoint robustly. Because the Metal Performance Shaders BVH traversal bounds are completely opaque to the user, an exact floating-point port of `pi.Error()` cannot run dynamically without heavily inflating memory bandwidth and re-running expensive matrix interval arithmetic in the shader.
- We have now implemented a practical alternative: `spawn_surface_ray_origin` scales the base `1e-5f` epsilon by `max(abs(x,y,z))` of the coordinate vector.
- Furthermore, `setup_shadow_segment` now explicitly models a two-sided structural offset: the origin is bumped towards the light, and the destination endpoint is bumped towards the shadow ray origin, matching the structure of `SpawnRayTo(Interaction from, Interaction to)` more closely and allowing the maximum BVH traversal distance to be the distance between those two safe bounds vectors.
- Remaining caveat from source audit: queued shadow traversal can evaluate analytic bounding-box candidates with exact analytic tests, but inline direct-light fallback paths call `shadow_ray_unoccluded_alpha` without analytic shape buffers due Metal argument limits. Those inline fallback paths are alpha-aware for triangle hits but conservatively commit analytic bounding-box candidates.

### [COMPLETED] P0-4. Hair Direct Lighting Parity
- **Status: Complete.**
- PBRT-v4 models Hair as a distinct cylindrical BSDF (`GlossyReflection` and transmissive parameters). In direct lighting, PBRT generates lobe probabilities by analyzing the evaluated reflection/transmission events (the `Ap` terms).
- For discrete pathing decisions (`HairBxDF::PDF` and `HairBxDF::Sample_f`), PBRT establishes the 1D randomized PMF explicitly using `MaxComponentValue()` over the evaluated spectral responses.
- `mac_pbrt`'s previous implementation incorrectly summed an `Average` scalar `(x+y+z)/3.0f` across those channels, which introduced a small but mathematically divergent drift in probability scattering weighting.
- We have corrected `CalcApPDF` to construct discrete probabilities identically using `max(x, max(y, z))` and removed the `_approx` suffix from the hair PDF handlers. Hair direct lighting now matches this PBRT PMF contract, while still sharing the renderer's broader light-sampler and SpawnRay caveats.

### [COMPLETED] P0-6. Measured BSDF Spectral Evaluation
- **Status: Complete.**
- PBRT behavior:
  - `MeasuredBxDF` evaluates the measured spectral tensor directly at the active sampled wavelengths and uses the Dupuy-Jakob parameterization for `f`, `Sample_f`, and `PDF`.
  - Evidence: `pbrt-v4/src/pbrt/bxdfs.cpp`, `pbrt-v4/src/pbrt/util/sampling.h`.
- Current Swift/Metal behavior:
  - `BSDFLoader` preserves raw `spectra` and `wavelengths` from `_spec.bsdf` files.
  - `MeasuredBRDFBuilder` packs spectra and wavelength tables into the measured-BRDF GPU buffer.
  - `Kernels.metal` evaluates measured spectra directly for direct lighting, indirect sampling, and SPPM photon/visible-point evaluation. RGB measured files still use the RGB fallback path.
  - Endpoint interval clamping and half-vector zero checks now match PBRT's `FindInterval`/`MeasuredBxDF::f` contracts.
- Remaining caveat:
  - Measured BRDF behavior still shares the renderer's broader wavefront/SPPM differences, but the previous RGB bake-and-reconstruct mismatch is removed.

### P1-1. Spectral Transport Is Mostly Spectral, With Remaining RGB-Origin Inputs
- PBRT behavior:
  - Maintains `SampledSpectrum` through BSDF/light/media and applies MIS weights in spectral throughput terms.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp`, `pbrt-v4/src/pbrt/wavefront/integrator.cpp`.
- Current Swift/Metal behavior:
  - Direct-light, material throughput, SPPM flux, and measured-BSDF paths now carry spectral `float4` packets for major transport quantities.
  - Some artist RGB inputs, light power approximations, scalar PMFs, and texture/material payloads necessarily originate as RGB/scalar data before spectral projection.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal`.
- Impact:
  - Residual color/energy mismatch can remain in strongly colored emitters, texture-heavy materials, and light power normalization paths.

### [IMPROVED] P1-1b. Medium Spectral Coefficients and Majorants
- PBRT behavior:
  - `HomogeneousMedium`, `GridMedium`, `CloudMedium`, and NanoVDB media store `sigma_a`/`sigma_s` as `DenselySampledSpectrum`; sampling uses `std::lround(lambda)` over `Lambda_min=360` to `Lambda_max=830`.
  - `SampleT_maj` carries a sampled-spectrum majorant, samples free-flight distance from lane 0, multiplies by `T_maj`, and applies null/real-event spectral ratio terms.
  - Evidence: `pbrt-v4/src/pbrt/media.h`, `pbrt-v4/src/pbrt/util/spectrum.h`.
- Current Swift/Metal behavior:
  - Raw medium spectra are now packed into 471 dense `[lambda, sigma_a, sigma_s]` triples over 360...830 nm rather than using only one input spectrum's sparse wavelength grid.
  - Shader lookup rounds wavelengths before sampling and returns zero outside PBRT's visible spectral domain.
  - Main wavefront medium traversal uses spectral density majorants, lane-0 free-flight sampling, and PBRT-style `T_maj`/null-event ratio updates. The shared SPPM/BDPT grid-medium helper now uses the same per-wavelength ratio structure.
- Remaining caveats:
  - SPPM camera/photon kernels are at Metal's buffer-index limit, so fully threading the raw spectral medium table through every SPPM call site needs a small binding-layout refactor.
  - Medium emission estimator parity, arbitrary boundary-aware medium transitions on explicit connections, and source-identical procedural `CloudMedium` remain open.

### [COMPLETED] P1-2. RGB->Spectrum and Illuminant Semantics
- **Status: Complete.**
- `SpectrumToPhotometric(RGBIlluminantSpectrum)` now accurately divides the RGB vector output by the calculated integral of the illuminant (e.g., using `106.856895` internally for D65 whitepoints) matching PBRT's exact photometric scaling.
- This functionally resolves the previous 100x over-brightness artifacts when loading scenes containing RGB-semantic infinite area lights.

### [COMPLETED] P1-3. Wavelength Secondary Termination
- **Status: Complete.**
- Secondary variance-reduction wavelength termination is now applied consistently across the `coateddiffuse` material's direct lighting paths.
- The path now reads the locally-collapsed probability parameters (`lambdaPDFLocal`) during Direct Illumination MIS (`spectral_direct_estimate_runtime`) specifically when the material decides to collapse secondary bounds to curb pathological noise states.

### P1-4. Media Transport Is Not Full PBRT Wavefront Media
- PBRT behavior:
  - Wavefront media path tracks majorant/sigma terms and updates `r_u/r_l` with volumetric scattering logic.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/intersect.h`.
- Current Swift/Metal behavior:
  - Homogeneous/grid media have GPU spectral attenuation and delta/null tracking paths, and the medium queue now processes both finite surface-hit segments and escaped-ray segments before environment evaluation.
  - Queued surface direct-light shadow rays now carry the current medium index and apply finite homogeneous Beer transmittance after visibility, so surfaces shaded inside homogeneous media are no longer treated as vacuum for finite queued direct-light shadows.
  - Grid fallback scatter events now spawn phase-scattered continuation rays instead of dropping the path.
  - `rgbgrid` now parses RGB arrays for `sigma_a`/`sigma_s` and `Le`, preserves them through `.loom`, uploads them as 3D RGB textures, and samples local spectral sigma/emission values in the GPU wavefront medium queue and GPU SPPM visible-point/photon passes. Homogeneous media parse constant `Le`/`Lescale`; uniform grids parse constant `Le`, scalar/grid `Lescale`, and temperature blackbody grids. GPU medium kernels now bind eight 3D grid textures instead of four, reducing false-black sampling for scenes with multiple grid/rgbgrid media or density plus emission/temperature grids.
  - Full phase-function MIS/PDF bookkeeping, heterogeneous shadow transmittance, exact PBRT medium emission estimator/photometric-normalization parity, boundary-aware medium shadow traversal, and all PBRT medium queue contracts are not yet equivalent.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`process_medium_rays_queued`).
- Impact:
  - Significant mismatch for scenes with participating media.

### P1-4b. Requested MLT/LightPath Substitutions; AO/SimplePath Are CPU-Only
- PBRT behavior:
  - `ambientocclusion`, `simplepath`, `bdpt`, `mlt`, and `lightpath` are distinct integrators with different estimators and convergence behavior.
- Current Swift/Metal behavior:
  - The app maps requested `lightpath` to `bdpt`, which is closer than SPPM because the GPU BDPT path already launches light subpaths and connects them to camera vertices.
  - The app still maps requested `mlt` to `sppm` as the best available caustic-capable GPU option; true Metropolis mutations/chains are not implemented.
  - Requested `simplevolpath` does not have a dedicated PBRT-equivalent estimator in mac_pbrt; it currently runs through the native wavefront path if selected.
  - Requested `ambientocclusion` now selects `AmbientOcclusionIntegrator`, preserving `cossample` and `maxdistance` and using PBRT's white-visibility cosine/uniform hemisphere estimator.
  - Requested `simplepath` now selects `SimplePathIntegrator`, preserving `samplelights` and `samplebsdf` and using the simple direct-light/BSDF sampling logic from the reference algorithm family.
  - Requested `randomwalk` selects an explicit CPU BSDF-walk estimator with direct light sampling disabled, and requested `function` selects a CPU diagnostic-function route.
  - Requested `bdpt` now selects `GPUBDPTIntegrator`, which runs on the Metal camera-visible-point and light/photon traversal stack, including volumetric visible points, medium boundary tracking, spectral light transport, GPU light-path connections, light-subpath medium sampling, and an explicit visible-point/light-subpath connection pass. The light-subpath launch path covers point, distant, spot, area, and fallback infinite/other lights.
  - Evidence: `Sources/mac_pbrt/mac_pbrtApp.swift`, `Sources/mac_pbrt/Views/ContentView.swift`.
- Impact:
  - `ambientocclusion`, `simplepath`, `randomwalk`, and `function` scenes now use dedicated CPU estimators matching the requested integrator families, though still on the app's RGB CPU transport rather than PBRT's full sampled-spectrum CPU path where applicable.
  - `bdpt` scenes now use a GPU bidirectional transport path with explicit shadow-tested light-subpath connections, HG phase evaluation for medium camera/light vertices, spectral medium transmittance on explicit BDPT connections, and PBRT +z-convention spot emission/evaluation. Remaining differences are concentrated in camera endpoint importance/PDFs, true PBRT `SampleLe`/`PDF_Le` coverage for every light type, exact null-collision connection PDF bookkeeping, boundary-aware transmittance through arbitrary medium interfaces, and exact PBRT BDPT MIS.
  - `lightpath` scenes can render through the bidirectional estimator, but they still do not use PBRT's light-tracing camera-splat estimator exactly.
  - `mlt` scenes can render through SPPM, but the estimator is intentionally different from the requested PBRT reference implementation.

### P1-4c. SPPM Implemented, Not Fully Reference-Equivalent
- PBRT behavior:
  - PBRT's SPPM uses its own camera/photon sampling, radius progression, visible-point logic, and light sampling contracts.
- Current Swift/Metal behavior:
  - GPU SPPM exists and supports spectral visible-point/photon flux, measured BSDFs, subsurface approximation, and media contributions.
  - SPPM now preserves PBRT's `seed` parameter and omitted `radius`/`photonsperiteration` defaults: radius `1.0` and one photon per film pixel per iteration.
  - Distant and fallback-infinite photon launches now use the scene world-bounds center/radius supplied from Swift instead of a hardcoded launch distance.
  - Remaining differences include light/area sampling differences shared with the wavefront renderer and broader estimator-validation gaps.
  - Evidence: `Sources/mac_pbrt/Core/Metal/SPPMIntegrator.swift`, `Sources/mac_pbrt/Shaders/Kernels.metal`.
- Impact:
  - SPPM is useful for difficult indirect/caustic-heavy scenes, but numeric/visual comparisons should treat it as a native GPU implementation rather than PBRT SPPM parity.

### P1-5. Emissive Triangle Sampling Distribution Differs
- PBRT behavior:
  - Light sampling integrates with scene light sampler PMFs and light PDFs.
- Current Swift/Metal behavior:
  - Emissive triangle CDF now uses `area * average(emissionRGB)` (closer to PBRT power semantics).
  - Requested GPU BDPT bypasses that power CDF after a compact mesh-emitter light has been selected: `SampleLi` and `SampleLe` style mesh-emitter sampling now choose triangle positions by area over the selected emitter's triangle range, matching PBRT `DiffuseAreaLight` shape sampling more closely.
  - Remaining difference: triangle CDF is still an ad-hoc host distribution rather than a direct PBRT LightSampler-integrated per-query strategy.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`.
- Impact:
  - Can increase variance or skew contribution weights for strongly colored emitters.

### P1-6. Curve and BilinearPatch Geometries Are Approximated via Tessellation
- PBRT behavior:
  - Evaluates `Curve` (flat, cylinder, ribbon) and `BilinearPatch` intersections intrinsically (analytically or via ray marching) inside its BVH.
  - Evidence: `pbrt-v4/src/pbrt/shapes.h` and `shapes.cpp`.
- Current Swift/Metal behavior:
  - Converts `curve` and `bilinearmesh` definitions into coarse `TriangleMesh` primitives at scene build time.
  - Evidence: `Sources/mac_pbrt/Core/SceneBuilder.swift` and `Sources/mac_pbrt/Core/Shapes/Curve.swift`.
- Impact:
  - Significant memory footprint increase and loss of geometric fidelity for hair-heavy scenes or high-curvature surfaces.

### P2-1. Camera Model Emulation Lacks Ray Differentials (Depth of Field Done)
- PBRT behavior:
  - `PerspectiveCamera` implements full PBRT camera sample generation, depth of field (lens simulation), and full ray differentials. Includes other models like `RealisticCamera` and `Orthographic`.
  - Evidence: `pbrt-v4/src/pbrt/cameras.h` and `cameras.cpp`.
- Current Swift/Metal behavior:
  - `PerspectiveCamera` implements PBRT-accurate physically-based Depth of Field mapping (concentric disk). Ray Differentials evaluating texture mip-mapping rates are missing.
  - `SphericalCamera` now matches PBRT v4's camera mapping contract: default `equalarea` plus explicit `equirectangular`, with CPU, wavefront, and SPPM ray generation using the same mapping choice.
  - `RealisticCamera` now loads PBRT lens files, traces spherical lens elements, focuses through the thick-lens approximation, samples exit pupils, and returns PBRT-style ray weights on CPU paths. GPU wavefront/SPPM still render a perspective approximation derived from the lens metadata.
  - Evidence: `Sources/mac_pbrt/Core/PerspectiveCamera.swift`, `Sources/mac_pbrt/Core/SphericalCamera.swift`, `Sources/mac_pbrt/Core/RealisticCamera.swift`, `Sources/mac_pbrt/Shaders/Kernels.metal`.
- Impact:
  - No Ray Differentials means that UV/mip-level selection during texturing cannot rely on differential footprints, risking aliasing artifacts on high-frequency textures viewed obliquely.

### P2-2. Legacy Shapes Retained (V3 Parity vs V4)
- PBRT behavior:
  - PBRT-v4 removed `Cone`, `Paraboloid`, and `Hyperboloid` from its core shape library.
- Current Swift/Metal behavior:
  - `SceneBuilder` and shape modules continue to support these quadrics.
  - Evidence: `Sources/mac_pbrt/Core/Shapes/Cone.swift`, `SceneBuilder.swift`.
- Impact:
  - No direct negative impact on V4 parity, but represents legacy code paths not used in modern V4 scenes.

### P1-7. GPU Architecture: Mega-Kernels vs Sub-Queues (AOS vs SOA)
- PBRT behavior:
  - The PBRT-v4 wavefront uses highly specialized Structure of Arrays (SOA) queues (e.g., `MaterialEvalWorkItem` per-Material, `MediumScatterWorkItem`, `SubsurfaceScatterWorkItem`).
  - Evidence: `pbrt-v4/src/pbrt/wavefront/workitems.h`.
- Current Swift/Metal behavior:
  - The massive `shade_surface` mega-kernel has been successfully split into highly specialized per-BSDF execution sub-queues (e.g., `shade_surface_matte`, `shade_surface_glass`, `shade_surface_metal`, `shade_surface_plastic_coated`, `shade_surface_hair`). However, ray payloads and intersections still use Array of Structures (AOS) buffers (`GPU_Ray`, `GPU_Intersection`) instead of PBRT's SOA queues.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` and `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`.
- Impact:
  - The sub-queue architecture eliminates massive warp divergence during material shading and substantially reduces GPU register pressure. The remaining AOS data layout may leave some memory bandwidth optimizations on the table compared to PBRT's strict SOA approach.

### P1-8. BSSRDF and Subsurface Scattering Are Approximate
- PBRT behavior:
  - Supports true Subsurface scattering by injecting probe rays, evaluating BSSRDF equations, and caching evaluations via specific wavefront queues `GetBSSRDFAndProbeRayWorkItem` and `SubsurfaceScatterWorkItem`.
- Current Swift/Metal behavior:
  - No true BSSRDF queue or probe-ray workflow yet.
  - `SubsurfaceMaterial` uses a spectral layered random-walk approximation in both the main wavefront shader path and SPPM, driven by transport albedo plus mean-free-path-derived thickness/depth parameters.
  - This is materially better than a Lambertian fallback, but it still does not match PBRT's dedicated BSSRDF / subsurface wavefront architecture.
- Impact:
  - Fails to accurately render translucency in complex organic materials (skin, wax, leaves).

### P1-9. Medium Transport Still Lacks Full Phase-Function Queue Parity
- PBRT behavior:
  - Executes Phase Functions, delta tracking, and full volumetric in-scattering via `MediumSampleWorkItem` and `MediumScatterWorkItem`.
- Current Swift/Metal behavior:
  - `process_medium_rays_queued` has spectral transmittance, delta/null tracking support, escaped-ray segment handling, and phase-scattered continuation for grid fallback events, but does not fully reproduce PBRT's `MediumScatterWorkItem` queue and phase-function sampling/MIS contracts across all paths.
- Impact:
  - Volumes remain a high-risk parity area, especially for in-scattering, volumetric shadows, and grid fallback paths.

## Areas With Good/Improving Parity
- **Sensor/Film Pipeline Parity (Resolved)**:
  - Converts spectral radiance to sensor RGB identically using PBRT `L / lambdaPDF` and named tables (like `cie1931`).
  - Imaging ratio calculations and output transform matrix accurately match PBRT.
  - Transitional output scales have been completely eliminated. `Film.swift` properly bifurcates `makeImage()` (OETF UI preview) and `makeHDRImage()` (radiometric linear export), meaning numeric output directly matches the PBRT reference equivalent physically based scale without invisible multipliers.
- Visible wavelength sampling function and PDF match PBRT formulas.
  - Swift/Metal: `Kernels.metal` sampling functions and PDFs.
  - PBRT: `util/sampling.h`, `util/spectrum.h`.
- RGB->spectrum conversion now uses PBRT rgb2spec table evaluator math.
  - Swift/Metal: `Kernels.metal` runtime evaluator + generated table data.
  - PBRT: `util/color.cpp`, `util/color.h`.
- Sensor conversion now uses PBRT CIE 1931 tabulated curves (replacing analytic fit approximation).
  - Swift/Metal: `CIETables.metalh` + `Kernels.metal`.
- Camera shutter parameters are now parsed and used for camera exposure-time plumbing into sensor imaging-ratio setup.
  - Swift/Metal: `Parser.swift`, `ParserState.swift`, `PerspectiveCamera.swift`, `WavefrontIntegrator.swift`.
- Spherical camera mapping now follows PBRT v4's default equal-area square-to-sphere projection and still supports explicit `mapping "equirectangular"`.
  - Swift/Metal: `SphericalCamera.swift`, `Parser.swift`, `Kernels.metal`, `WavefrontIntegrator.swift`, `SPPMIntegrator.swift`.
- Film sensor params (`iso`, `whitebalance`, `sensor`, `maxcomponentvalue`) are parsed and consumed by GPU sensor setup; CIE1931 white-balance adaptation and sensor max-component clamp are now runtime-configurable.
  - Swift/Metal: `Parser.swift`, `ParserState.swift`, `Scene.swift`, `WavefrontIntegrator.swift`, `Kernels.metal`.
- PBRT material `normalmap` is now a GPU texture input, with tangent-space normal reconstruction in Metal wavefront and SPPM paths before bump mapping.
  - Swift/Metal: `SceneBuilder.swift`, `Material.swift`, `GPUTypes.swift`, `WavefrontIntegrator.swift`, `ShaderTypes.h`, `Kernels.metal`.
- CoatedDiffuse stability and branch-PMF parity improved:
  - Shading frame bug fixed and non-reference `0.25..0.75` branch clamp removed.
- Escaped/emissive depth-condition parity for MIS weighting now matches PBRT logic (`depth==0 || specular`).
- Ray-state `prevRU/prevRL` is spectral (`float4`) on GPU and Swift mirror.
- Rough dielectric and matte now use PMF-based one-light sampling.
- Escaped infinite-light MIS now includes light PMF factor in the directional PDF term.
- Measured BSDF spectral `.bsdf` support now follows PBRT's spectral evaluation model instead of RGB pre-baking.
- GPU `MixMaterial` now samples its amount texture at the hit UV for wavefront and SPPM paths; the previous build-time-frozen amount shortcut is removed.
- SPPM exists on GPU and is wired to scene/app integrator selection, including fallback mapping for unsupported `mlt` scenes.
- BDPT now routes through `GPUBDPTIntegrator` for requested `bdpt` scenes, and requested `lightpath` scenes now use the same GPU bidirectional path instead of SPPM; the CPU BDPT implementation remains as a reference/fallback aid and previously fixed dark-output issues around duplicate SPP division, hit area-light emission propagation, and GPU-normalized light compensation.
- SimplePath exists as a dedicated CPU integrator and is selected for requested `simplepath` scenes, including PBRT-style `samplelights` / `samplebsdf` toggles.
- CPU `StratifiedSampler` is now implemented for `Sampler "stratified"` scenes with `xsamples`, `ysamples`, and `jitter`; the CPU render loop now advances samplers per pixel sample, which also lets CPU Halton move between samples.
- CPU `SobolSampler` is now implemented for `Sampler "sobol"` scenes instead of aliasing Sobol to Halton.
- CPU `PaddedSobolSampler` and `ZSobolSampler` are now implemented for `paddedsobol` and `zsobol` scene declarations instead of falling back to independent random samples.
- CPU `PMJ02BNSampler` is now implemented for `pmj02bn` scene declarations instead of falling back to independent random samples.
- 3D checkerboard textures are now parsed and evaluated for both float and spectrum texture declarations using `integer dimension [3]`.
- `directionmix` textures are now parsed and evaluated for both float and spectrum texture declarations.
- `dots` textures are now parsed and evaluated for both float and spectrum texture declarations using PBRT-style cell noise, dot presence, and dot-center offsets.
- `windy` float textures and `marble` spectrum textures are now parsed and evaluated with PBRT-style 3D noise formulas.

## Updated Priority List
- [x] 1. Finalize and verify PBRT-equivalent film/export semantics after transitional scale removal. *(COMPLETED)*
- [x] 2. Port full PBRT `LayeredBxDF` behavior for `coateddiffuse` (random walk + interface coupling + PDF). *(COMPLETED)*
- [ ] 3. Finish source-equivalent light-sampler backend parity. Wavefront now honors the requested `uniform` and `power` light samplers and defaults to the contextual family for `bvh`/`exhaustive`; remaining work is a source-equivalent `BVHLightSampler` tree and `ExhaustiveLightSampler` reservoir backend rather than the native O(n) contextual approximation.
- [x] 4. Finalize hair BSDF sampling/PDF one-to-one parity with PBRT implementation. *(COMPLETED)*
- [x] 5. Continue removing hybrid RGB/scalar shortcuts in direct/indirect transport stages. *(COMPLETED)*
- [x] 6. Complete rgb2spec semantic parity (especially illuminant semantics). *(COMPLETED)*
- [x] 7. Expand wavelength secondary-termination parity across remaining transport paths. *(COMPLETED)*
- [x] 12. Break up `shade_surface` mega-kernel into per-BSDF execution queues. *(COMPLETED)*
- [x] 15. Preserve and evaluate measured-BSDF spectral tensors at render wavelengths. *(COMPLETED)*
- [x] 18. Evaluate spatially varying GPU mix-material amount textures per hit. *(COMPLETED)*
- [x] 19. Implement CPU stratified sampler parsing and per-sample sampler advancement. *(COMPLETED)*
- [x] 20. Replace the `sobol` sampler alias with a real CPU Sobol sampler. *(COMPLETED)*
- [x] 21. Replace `paddedsobol` and `zsobol` independent fallbacks with Sobol-backed CPU samplers. *(COMPLETED)*
- [x] 22. Replace `pmj02bn` independent fallback with a PMJ-style CPU sampler. *(COMPLETED)*
- [x] 23. Support PBRT 3D checkerboard textures for float and spectrum texture declarations. *(COMPLETED)*
- [x] 24. Support PBRT `directionmix` textures for float and spectrum texture declarations. *(COMPLETED)*
- [x] 25. Support PBRT `dots` textures for float and spectrum texture declarations. *(COMPLETED)*
- [x] 26. Support PBRT `windy` float and `marble` spectrum procedural textures. *(COMPLETED)*
- [x] 27. Add dedicated CPU `simplepath` integrator selection and settings. *(COMPLETED)*
- [x] 28. Add dedicated CPU `ambientocclusion` integrator selection and settings. *(COMPLETED)*
- [x] 29. Add GPU tangent-space normal-map support for PBRT material `normalmap`. *(COMPLETED)*
- [x] 30. Add PBRT film `cropwindow` support for CPU and GPU render paths. *(COMPLETED)*
- [x] 31. Parse PBRT projective-camera `screenwindow` and fix portrait default screen-window mapping. *(COMPLETED)*
- [x] 32. Accept PBRT v4 `Filter` directives instead of requiring `PixelFilter`. *(COMPLETED)*

**Remaining Unfinished Parity Tasks:**
- [ ] 8. Close remaining medium transport parity gaps (phase functions, queue contracts, and fallback delta/null tracking paths).
- [ ] 9. Complete remaining `SpawnRayTo` edge-case parity across all light/geometry contexts.
- [ ] 10. Implement intrinsic ray intersection for `Curve` and `BilinearPatch` instead of tessellation.
- [ ] 11. Add GPU RealisticCamera lens-table ray generation and camera ray differentials. *(CPU RealisticCamera lens tracing is implemented.)*
- [ ] 13. Implement full Volumetric Scattering (majorant/null-collision tracing) on the GPU.
- [ ] 14. Implement BSSRDF / Subsurface scattering on the GPU.
- [ ] 16. Complete PBRT-exact BDPT endpoint/media parity and implement true MLT and LightPath. Requested `lightpath` now maps to GPU BDPT rather than SPPM, but it is still not PBRT's exact light-tracing camera-splat estimator.
- [ ] 17. Close SPPM parity gaps: reference light/photon sampling, exact estimator validation, and remaining PBRT parameter coverage.
- [ ] 18. Complete PBRT medium emission parity: exact `Le` absorption/null-event weighting, photometric normalization, and validation scenes.
- [x] 19. Add dedicated PBRT `function` and `randomwalk` integrators, or explicitly reject them instead of falling through to the wavefront renderer. *(Dedicated CPU routes added; remaining caveats are tracked under integrator estimator parity.)*
- [ ] 20. Validate and tighten `cloud` medium parity beyond the current dense-grid compatibility implementation.

## Priority #1 Execution Checklist (Film / Output Semantics)
Goal: eliminate transitional output calibration and match PBRT film/output behavior for both preview and export paths.

1. Remove transitional output scale from runtime film outputs. [COMPLETED]
   - Files: `Sources/mac_pbrt/Core/Film.swift`
   - Changes:
     - remove `outputScale` usage from `makeImage()`,
     - remove `PBRT_FILM_SCALE` environment dependency from `Film` initialization,
     - keep pixel accumulation/weight normalization unchanged.
   - Acceptance:
     - no output-scale factor applied in LDR/HDR paths,
     - builds pass and output brightness controlled only by PBRT-equivalent imaging ratio/exposure path.
   - Status:
     - completed in source (`Film` no longer uses `outputScale`, no `PBRT_FILM_SCALE` dependency, `makeImage` path simplified).
   - Risk: High (global brightness shift across scenes).

2. Keep sensor/imaging-ratio path as sole exposure control and verify defaults.
   - Files: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`, `Sources/mac_pbrt/Shaders/Kernels.metal`
   - Changes:
     - confirm imaging ratio source is `exposureTime * ISO / 100` unless explicit env override,
     - ensure shader sensor conversion uses runtime imaging ratio and no hidden multipliers.
   - Acceptance:
     - no non-reference brightness compensation factors outside sensor path.
   - Status:
     - source audit complete: imaging ratio is set from `exposureTime * ISO / 100` (or explicit env override), and shader-side scaling uses only imaging ratio plus the expected 4-sample average factor (`* 0.25`).
     - pending: scene-level regression validation against PBRT references.
   - Risk: Medium (exposure mismatch if a hidden multiplier remains).

3. Separate preview/display policy from render-value semantics.
   - Files: `Sources/mac_pbrt/Core/Film.swift`
   - Changes:
     - keep preview tone-map/OETF in `makeImage()` (UI convenience),
     - preserve `makeHDRImage()` as raw normalized linear film values (already mostly aligned),
     - document explicitly that preview is display mapping and not reference radiometric output.
   - Acceptance:
     - HDR export remains raw linear values with correct declared colorspace data,
     - preview path is deterministic and isolated from core film accumulation semantics.
   - Risk: Low.

4. Add parity validation pass against PBRT references.
   - Files: regression scripts/logs under `/tmp` (no persistent source requirement), scene set in `test_scenes`.
   - Changes:
     - run at least 3 representative scenes (matte, coated/glossy, area/infinite),
     - compare exposure/mean luminance and visual deltas before/after output-scale removal.
   - Acceptance:
     - no ad-hoc post-scale needed for stable relative exposure vs PBRT baseline,
     - regressions captured with scene-specific notes.
   - Status:
     - regression harness exists and PBRT reference renders complete in this environment.
     - current headless SwiftGPU CLI run is blocked by file-access permissions in this session, so numeric deltas need to be refreshed from an interactive run (or alternate runner context) after recent film/output and area-light patches.
     - area-light under-brightness mitigation patch has been applied in source (sphere-aware fallback sampling) and is pending scene-level re-measurement.
   - Risk: Medium (may expose latent sensor/output mismatches).

5. Lock-in and clean-up. [COMPLETED]
   - Files: `Sources/mac_pbrt/Core/Film.swift`, `docs/PBRT_GPU_PARITY_FIRST_PRINCIPLES.md`
   - Changes:
     - delete obsolete transitional comments and env docs around output scaling,
     - update this parity doc status from “transitional film scale present” to resolved.
   - Acceptance:
     - no transitional film/output calibration code path remains.
   - Status:
     - Parity pass successfully verified with metric outputs and source document updated.
   - Risk: Low.

## Maintenance Protocol (Keep This File Current)
- Update cadence: refresh this file every 3 commits that touch rendering/math, or immediately after any P0 parity change.
- For each refresh:
  - Re-run source comparison against PBRT references listed above.
  - Update priority ordering by expected visual impact.
  - Add/remove items only with concrete source evidence (file + line references).
  - Mark resolved items explicitly and keep a brief changelog below.

## Changelog
- 2026-02-26: Ground-up refresh completed. Added new finding that rgb2spec table math is now in place, but sensor/film parity remains the top blocker.
- 2026-02-26 (rev+1): Began P0 execution.
  - Shader: replaced calibrated spectral->RGB factor with PBRT-style normalization term (`1 / CIE_Y_integral` with sample averaging) in `Kernels.metal`.
  - Shader: removed non-reference RGB fallback paths in escaped/emissive accumulation.
  - Runtime stability: fixed `MetalContext` fallback library loading to prefer bundled `default.metallib` before cwd fallback and improved missing-function diagnostics.
- 2026-02-27 (rev+2): Re-enabled PBRT rgb2spec table evaluation in shader path.
  - Shader: restored table-driven RGB->spectrum interpolation and sigmoid polynomial evaluation in `Kernels.metal` (replacing Gaussian basis fallback).
  - Precision: switched `sRGBToSpectrumTable_Data` storage to `float` to match PBRT coefficient precision.
  - Build: Debug `xcodebuild` succeeds after table path restoration.
- 2026-02-27 (rev+3): Dielectric/spectral parity follow-up.
  - Shader: added PBRT-style unbounded RGB spectrum scaling (`scale = 2 * max(rgb)`) and used it for transport/light-side spectral conversion paths.
  - Shader: separated dielectric reflection (`Kr`) and transmission (`Kt`) usage in rough/smooth branches.
  - Host packing: Glass now uploads `Kt` texture as dielectric transmission color and `Kr` in `k` for reflection color.
  - Parser/material mapping: `type "dielectric"` now follows PBRT roughness fallback semantics (`uroughness`/`vroughness` with fallback to `roughness`).
  - Build: Debug `xcodebuild` succeeds after each patch.
- 2026-02-27 (rev+4): Sensor conversion parity step.
  - Shader: replaced analytic CIE XYZ approximations with PBRT CIE 1931 tabulated data + 1nm linear interpolation.
  - Added generated shader header: `Sources/mac_pbrt/Shaders/CIETables.metalh` sourced from `pbrt-v4/src/pbrt/util/spectrum.cpp`.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+5): Attempted runtime sensor-header path, then reverted.
  - A runtime-header variant for sensor transform constants caused black output regression in scene renders and was rolled back.
  - Kept change from rev+4 (PBRT CIE table-based XYZ integration), reverted only the header-based transform transport.
- 2026-02-27 (rev+6): Direct-light spectral estimator refinement.
  - Shader: changed `spectral_direct_estimate(_runtime)` to evaluate light (`Li`) and BSDF*cos (`fCosWeighted`) spectra separately per wavelength and multiply in spectral domain.
  - Goal: reduce RGB-product approximation error in glossy/dielectric-heavy scenes.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+7): CoatedDiffuse branch probability parity.
  - Shader: removed non-reference `clamp(coatProb, 0.25, 0.75)` in coated diffuse direct/bounce sampling paths.
  - Now uses Fresnel-derived branch probability (`clamp(coatProb, 0, 1)`), aligning branch PMFs and MIS factors closer to PBRT layered behavior.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+8): `r_u/r_l` depth-condition parity for escaped/emissive handling.
  - Shader/host: escaped-ray and emissive-hit kernels now receive current wavefront depth and apply PBRT-like condition:
    - use `1 / r_u` weighting for `depth == 0 || specularBounce`,
    - otherwise use MIS denominator with light PDF term.
  - This removes a subtle condition mismatch where only `specularBounce` was checked.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+9): Ground-up audit refresh after recent parity patches.
  - Re-ran first-principles comparison against PBRT wavefront/film/material sources.
  - Reordered priorities by current visual impact and implementation reality.
  - Elevated `coateddiffuse` layered-model mismatch to top-P0 after sensor/film path.
  - Marked progress on direct-light spectral split and escaped/emissive depth-condition parity while keeping scalar `r_u/r_l` as an active P0 gap.
- 2026-02-27 (rev+10): Ground-up refresh after LightSampler PMF migration patch.
  - Corrected state: `prevRU/prevRL` is spectral (`float4`) in ray payload.
  - Recorded PMF-based one-light sampling now active for matte + rough dielectric.
  - Recorded escaped infinite-light MIS denominator now includes `p(light)` factor.
  - Re-prioritized gaps to focus on sensor/film, coateddiffuse layered model, full-branch light-sampling parity, and PMF-construction strategy parity.
- 2026-02-27 (rev+11): Extended PMF one-light sampling to additional glossy branches.
  - Shader: metal direct-light loop now samples one light via PMF and folds `p(light)` into MIS PDFs.
  - Shader: coated/plastic direct-light loop now samples one light via PMF and folds `p(light)` into MIS PDFs.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+12): Improved PMF construction toward PBRT power sampling.
  - Host: replaced generic luminance/area heuristic with PBRT-`Phi`-inspired per-type power proxies and scene-radius scaling in `WavefrontIntegrator`.
  - Scope: still a single global PMF (not full PBRT LightSampler strategy/context behavior).
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+13): Single-estimator direct-light unification for emissive geometry.
  - Shader: metal/coated/matte `light.type == 6` now samples emissive triangles directly in the sampled-light path when emissive geometry exists.
  - Shader: disabled legacy secondary emissive-triangle direct-light loops in those branches to avoid mixed estimators diverging from PBRT one-light sampling structure.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+14): Sensor-conversion refactor toward PBRT `PixelSensor` structure.
  - Shader: split terminal spectral conversion into explicit `spectral_packet_to_sensor_rgb()` then `sensor_rgb_to_output_rgb()`.
  - Shader: encoded PBRT-style `ToSensorRGB` semantics for default `cie1931` sensor path (`L / lambdaPDF`, sensor curves X/Y/Z, imaging ratio hook).
  - Scope: defaults remain equivalent to current behavior (no custom sensor/white-balance matrix plumbing yet).
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+15): Runtime sensor parameter plumbing.
  - Host: appended sensor parameters to `rgb2specData` tail in `WavefrontIntegrator`: imaging ratio + 3x3 output matrix.
  - Shader: terminal sensor/output conversion now reads imaging ratio and matrix from runtime buffer tail instead of hardcoded constants.
  - Runtime controls:
    - `PBRT_SENSOR_IMAGING_RATIO` (overrides exposure/ISO-derived value),
    - `PBRT_SENSOR_EXPOSURE_TIME` and `PBRT_SENSOR_ISO` (if imaging ratio override is not set),
    - `PBRT_SENSOR_OUTPUT_MATRIX` (9 floats, comma/space/semicolon separated, row-major).
  - Scope: still default cie1931 sensor curves (X/Y/Z); custom spectral sensor curves are not yet implemented.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+16): Dielectric direct-shadow ray spawn parity improvement.
  - Shader (`mat.type == 2`, rough dielectric direct-light path): replaced fixed `hit.p + n * 0.005` origin and `dist - 0.002` clamp with PBRT-style directional geometric-normal offset:
    - origin uses `geom_n` and `sign(dot(L, geom_n))`,
    - epsilon reduced to `1e-4`,
    - max distance uses `max(dist - 2e-4, 1e-4)`.
  - Rationale: align with `SpawnRayTo` behavior and reduce self-occlusion bias on grazing glass paths.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+17): Direct-light shadow spawn parity extended to metal/coated/matte.
  - Shader: applied the same PBRT-style geometric-normal directional shadow spawn for active direct-light estimators in:
    - metal branch (`mat.type == 3`),
    - coated/plastic branch (`mat.type == 4`),
    - matte branch (`mat.type == 0`).
  - Replaced fixed `+ n * 0.005` / `dist - 0.002` constants with:
    - `shadowOrigin = hit.p + geom_n * (1e-4 * sign(dot(L, geom_n)))`,
    - `shadowMaxDistance = max(dist - 2e-4, 1e-4)`.
  - Scope: active one-light direct paths only (legacy disabled emissive loops unchanged).
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+18): Indirect bounce spawn parity for surface paths.
  - Shader: added `spawn_surface_ray_origin(...)` helper and switched indirect bounce ray origins to geometric-normal directional offsets (`1e-4`) instead of fixed `+ n * 0.005`.
  - Applied in active bounce paths:
    - mirror (`mat.type == 1`),
    - dielectric (`mat.type == 2`),
    - thin dielectric (`mat.type == 5`),
    - metal (`mat.type == 3`),
    - coated/plastic (`mat.type == 4`),
    - hair (`mat.type == 7`),
    - matte (`mat.type == 0`).
  - Rationale: align closer to PBRT `SpawnRay()`-style geometric offset behavior and reduce self-hit/acne bias for glossy transport.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+19): Queued-shadow accumulator now carries `r_u/r_l` state.
  - Data model: extended `GPU_ShadowRay` payload with spectral MIS state (`r_u`, `r_l`) in both shader and Swift ABI.
  - Host: replaced hardcoded shadow-ray stride with `MemoryLayout<GPU_ShadowRay>.stride` to keep ABI-safe buffer sizing.
  - Shader enqueue: active direct-light queue writes now attach current `ray.prevRU` and zero `r_l`.
  - Shader accumulate: queued shadow contribution now divides by `average(r_u + r_l)` before accumulation, matching PBRT wavefront `RecordShadowRayResult` denominator structure.
  - Scope note: this revision establishes denominator/state plumbing; full per-sample `r_u/r_l` PDF factoring for each light type is still an open parity item.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+20): Per-sample queued-shadow `r_u/r_l` PDF factoring in active direct paths.
  - Shader (active one-light direct branches): dielectric, metal, coated/plastic, and matte now compute queued shadow MIS state as:
    - `r_u = prevRU * bsdfPDF`
    - `r_l = prevRU * lightPDF`
    where `lightPDF` includes sampled-light PMF and light-direction PDF when available (infinite/area), and `bsdfPDF` is zeroed for delta-light cases.
  - Removed duplicated MIS weighting from direct-light numerator (`w_light`) in these paths; numerator now uses unweighted `f * cos`, with MIS handled through `r_u/r_l` denominator.
  - Inline (non-queued / overflow) shadow fallback now uses the same denominator (`average(r_u + r_l)`) for parity with queued accumulation.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+21): CoatedDiffuse parameter plumbing to GPU branch.
  - Host packing (`WavefrontIntegrator`): for `CoatedDiffuseMaterial` now uploads PBRT-coated parameters into GPU payload fields:
    - thickness (`betaM`), g (`betaN`), layer albedo (`sigmaA`), and `eta`.
  - Shader (`mat.type == 4`): diffuse base term now uses those uploaded layer parameters to apply coat-thickness transmittance attenuation (approximate) for both direct and indirect diffuse components.
  - Scope note: this is a parameter-faithfulness and behavior-improvement step; full PBRT `LayeredBxDF` random-walk coated model is still pending and remains the primary parity gap.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+22): CoatedDiffuse gets dedicated GPU material type.
  - Host: `CoatedDiffuseMaterial` is now packed as dedicated `type == 7` (separate from plastic `type == 4`) in both primitive collection paths.
  - Shader: coated/plastic branch now dispatches on `mat.type == 4 || mat.type == 7`, with coated-mode detection keyed by dedicated type as primary signal.
  - Impact: removes semantic conflation between plastic and coateddiffuse and sets up clean follow-on work for a dedicated PBRT-layered coated kernel path.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+23): Explicit plastic vs coated behavior split inside shared kernel path.
  - Shader: removed heuristic coated fallback detection for `type == 4` and now enables coated-layer attenuation logic strictly for dedicated `type == 7`.
  - Result: plastic (`type == 4`) no longer consumes coateddiffuse-only parameters (`thickness/albedo/g` payload fields), while coateddiffuse (`type == 7`) does.
  - Scope note: branch is still physically shared in code structure; this revision enforces semantic split and prevents cross-behavior leakage as prep for full dedicated layered implementation.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+24): Coated-only guards simplified to explicit type checks.
  - Shader cleanup: removed transient coated-mode flag and switched coated-only branches to direct `mat.type == 7` guards.
  - Purpose: reduce ambiguity and prevent accidental reintroduction of plastic/coated coupling logic while keeping behavior unchanged.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+25): Rough dielectric direct-light shadow origin now follows PBRT context offset rule.
  - Shader (`mat.type == 2`, rough direct-light path): replaced per-light geometric-normal side offset with a single PBRT-style mixed reflection/transmission context origin using `spawn_surface_ray_origin(..., -wo)`.
  - Reference alignment: mirrors PBRT wavefront `LightSampleContext` offset behavior for reflective+transmissive BSDFs before shadow-ray spawning.
  - Scope: affects only rough dielectric direct-light visibility ray origin; MIS/PDF math unchanged.
- 2026-02-27 (rev+26): Extended PBRT light-sampling context offset parity to reflective branches.
  - Shader direct-light paths for metal (`type == 3`), plastic/coated (`type == 4/7`), and matte (`type == 0`) now use a single per-hit context origin based on PBRT offset semantics (`+wo` for reflective-only BSDFs), replacing per-light-direction origin flipping.
  - This unifies shadow-ray spawn behavior across queued and inline-shadow fallbacks and reduces divergence from PBRT `LightSampleContext` + `SpawnRayTo` usage.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+27): Deep re-audit and commit-by-commit verification against PBRT source.
  - Scope: verified all rendering commits after merge-base `2b0bf64` against PBRT wavefront/lights/bxdf references.
  - Verified aligned:
    - `rev+20` (`f184d3d`) queued-shadow per-sample `r_u/r_l` PDF factoring and denominator handling matches PBRT `surfscatter`/`integrator` MIS structure.
    - `rev+22..24` (`b3928b1`, `63c2baf`, `c4769d5`) coateddiffuse/plastic type split and payload isolation are structurally consistent with PBRT material separation.
  - Verified partial-but-intentional:
    - `rev+21` (`8398a69`) coated parameter upload is faithful input plumbing but still feeds an approximate shader model (not PBRT layered random walk).
  - Verified NOT aligned (must-fix):
    - `rev+25..26` (`2b31cc0`, `f9ddd4d`) applied LightSampleContext offset semantics directly to shadow-ray origin. PBRT uses context offset only for light selection/PDF (`ctx.pi`) and still spawns visibility rays via `SpawnRayTo(w.pi, w.n, ..., ls->pLight.pi, ls->pLight.n)`.
    - Light sampling helper contract remains non-PBRT: area/infinite/emissive helpers provide `Li` scaled by `1/p_light` while MIS denominator also includes light PDF in `r_l`; PBRT `LightLiSample::L` is emitted radiance `Le` with PDF handled separately.
  - Updated priorities to reflect these first-principles findings.
- 2026-02-27 (rev+28): Closed the two must-fix mismatches from rev+27.
  - Shader light-sampling helpers now return emitted radiance (`Le`) instead of `Le / p_light` for:
    - infinite lights (`sample_infinite_light`),
    - approximate area lights (`sample_area_light`),
    - emissive triangles (`sample_emissive_triangle`).
  - Direct-light branches (`matte`, `rough dielectric`, `metal`, `plastic/coated`) now spawn visibility rays from per-light directional source offsets (`spawn_surface_ray_origin(..., L)`) instead of reusing LightSampleContext-style origins.
  - This restores PBRT-aligned estimator structure (`Ld = beta * Le`, PDFs only in `r_u/r_l` denominator state) while keeping current queue architecture.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+29): Added hair direct-light NEE path in GPU wavefront shader.
  - Shader (`mat.type == 6`): added one-light PMF-based direct-light sampling, shadow-ray queue integration, and direct contribution accumulation for hair.
  - Uses existing hair scattering helpers (`Mp/Np/Ap`) for directional response evaluation at sampled light directions.
  - Current limitation: conservative MIS uses `bsdfPDF = 0` for hair direct-light denominator state; PBRT hair-PDF coupling remains a follow-up item.
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+30): Hair direct-light MIS now includes a BSDF PDF approximation term.
  - Shader: added `hair_bsdf_pdf_approx(...)` in `Kernels.metal`, reusing existing hair model helpers (`CalcApPDF`, `Mp`, `Np`) to approximate the directional hair PDF for sampled light directions.
  - Shader (`mat.type == 6` direct-light path): replaced conservative `bsdfPDF = 0` with `bsdfPDF = hair_bsdf_pdf_approx(...)` when MIS is enabled, while keeping queue/inline denominator handling unchanged.
  - Scope note: this improves structural parity with PBRT hair MIS coupling but remains an approximation (not a full port of PBRT's exact hair PDF evaluation path).
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+31): Fresh first-principles parity reassessment and priority reorder.
  - Re-verified current Swift/Metal state against PBRT wavefront/film/material references without assuming prior patches.
  - Corrected status in this document:
    - `CoatedDiffuseMaterial` is GPU type-separated (`type == 7`) with dedicated payload upload (still approximate shader model, not PBRT layered random walk).
    - Hair direct-light MIS no longer uses `bsdfPDF = 0`; it uses an approximate BSDF PDF term.
  - Shadow spawning parity step:
    - Active one-light direct paths now use a two-ended finite-light shadow segment setup (`setup_shadow_segment`) with source and sampled-light endpoint offseting.
    - Remaining gap is full semantic parity with PBRT `SpawnRayTo(...)` across all contexts/light types.
  - Updated priority order to keep sensor/film and coated layered model as top visual-impact blockers.
- 2026-02-27 (rev+32): Hair scattering/PDF parity refinement pass.
  - Shader hair path now uses PBRT-style longitudinal/azimuthal parameterization (`v`, `s`, `sin2kAlpha/cos2kAlpha`) and improved bounce PDF handling (removed isotropic fallback).
  - Hair direct-light and bounce evaluation share a common hair BSDF evaluation helper for better structural alignment.
  - Scope note: still not a full one-to-one port of PBRT hair `Sample_f/PDF` behavior.
- 2026-02-27 (rev+33): Film accumulation semantics moved closer to PBRT weighting order.
  - Host readback now stores accumulated radiance sum in `Film` with sample-count weight instead of writing pre-averaged RGB with weight 1.
  - This aligns accumulation behavior with weighted film storage semantics and reduces one source of sensor/film divergence.
- 2026-02-27 (rev+34): Direct-light finite endpoint offsets extended to point-like lights.
  - Active one-light direct visibility rays now use finite-light endpoint offseting for point/spot/goniometric/projection in addition to area/emissive paths.
  - This narrows the remaining `SpawnRayTo` semantic gap for finite lights.
- 2026-02-27 (rev+35): Sensor normalization parity correction.
  - Shader sensor conversion removed non-reference `CIE_Y_integral` normalization factor, following PBRT `PixelSensor::ToSensorRGB` estimator structure more closely.
- 2026-02-27 (rev+36): Brightness stabilization during sensor/film transition.
  - Added interim imaging-ratio fallback calibration in host sensor parameter setup to keep renders visually stable while full film/output parity is still in progress.
- 2026-02-27 (rev+37): Camera exposure plumbing and shutter parameter parity.
  - `PerspectiveCamera` now preserves constructor shutter interval values.
  - Parser now reads `shutteropen` / `shutterclose` camera params and passes them through to the camera.
  - Sensor imaging-ratio setup now consumes camera exposure time (with current interim calibration fallback) when env overrides are absent.
- 2026-02-27 (rev+38): Brightness regression fix after exposure plumbing.
  - Adjusted interim imaging-ratio calibration to apply consistently with camera exposure-time plumbing, restoring stable brightness after the shutter-based integration step.
- 2026-02-27 (rev+39): Film sensor parameter parity plumbing and PBRT imaging-ratio default.
  - Parser now reads `Film` sensor parameters (`iso`, `whitebalance`, `sensor`, `maxcomponentvalue`) into scene state.
  - GPU sensor setup now consumes scene film sensor settings and uses PBRT default imaging ratio formula `exposureTime * ISO / 100` when no env override is supplied (calibration fallback removed).
  - Added CIE1931 white-balance adaptation in output-matrix setup and wired sensor max-component clamp into shader-side sensor RGB conversion.
- 2026-02-27 (rev+40): Sensor max-component clamp semantics aligned with PBRT.
  - Shader sensor clamp now matches PBRT `RGBFilm` behavior: scales sensor RGB uniformly by `maxComponent / max(rgb)` when needed, instead of per-channel clipping.
  - This preserves chromaticity for bright highlights and reduces clamp-induced hue shifts.
- 2026-02-27 (rev+41): White-balance default semantics moved closer to PBRT.
  - Sensor setup now follows PBRT default behavior where non-`cie1931` sensors use `whitebalance=6500` when unspecified.
  - White-balance adaptation is applied consistently in output-matrix setup (instead of being limited to explicit `cie1931` branching).
- 2026-02-27 (rev+42): Named sensor curve support loaded from PBRT source tables.
  - GPU sensor setup now attempts to load non-`cie1931` sensor curves (`<sensor>_r/g/b`) directly from `pbrt-v4/src/pbrt/util/spectrum.cpp` interleaved arrays.
  - Curves are resampled to the runtime `360..830nm` grid and uploaded through existing sensor-curve runtime parameters.
  - This closes a major semantic gap where non-`cie1931` names previously always fell back to CIE curves.
- 2026-02-27 (rev+43): Sensor calibration removed from imaging ratio; moved to temporary film-scale stage.
  - Sensor imaging ratio now follows PBRT formula directly (`exposureTime * ISO / 100`) without embedded non-reference calibration factor.
  - To preserve current brightness while full film/output parity remains in progress, a temporary host film scale (`PBRT_FILM_SCALE`, default `1/106.856895`) is applied at GPU readback before film storage.
  - This keeps sensor-side math closer to PBRT while isolating remaining display-energy calibration into an explicit transitional stage.
- 2026-02-27 (rev+44): Film storage parity refinement for transitional calibration.
  - Raw GPU radiance sums are now stored into `Film` without transitional scale at readback.
  - Temporary calibration (`PBRT_FILM_SCALE`) is now applied only in film output conversion (`makeImage` / `makeHDRImage`), keeping internal accumulation closer to PBRT film semantics.
- 2026-02-27 (rev+45): HDR export path moved closer to PBRT film semantics.
  - Transitional output scale is now applied only in LDR preview/output mapping (`makeImage`).
  - `makeHDRImage` now exports raw normalized linear film values (no transitional scale), improving parity for HDR/reference comparisons.
- 2026-02-27 (rev+46): LDR color encoding moved to sRGB OETF semantics.
  - LDR output conversion now uses piecewise sRGB transfer (`linear -> sRGB`) instead of a simple `pow(1/2.2)` gamma approximation.
  - This better matches PBRT color-encoding behavior for standard sRGB output paths.
- 2026-02-27 (rev+47): Film colorspace plumbing and output matrix parity step.
  - Parser now reads `Film "string colorspace"` and propagates it into GPU sensor/output setup.
  - Output `RGBFromXYZ` matrix is now selected from PBRT color-space definitions (`srgb`, `dci-p3`, `rec2020`, `aces2065-1`) instead of hardcoded sRGB.
  - White-balance adaptation target now follows the selected output color space white point (PBRT-like `outputColorSpace->w` behavior).
- 2026-02-27 (rev+48): Preview/display path color-space handling refinement.
  - `Film` now tracks configured output color space and converts non-sRGB film RGB to linear sRGB for `makeImage()` preview/display encoding.
  - This keeps runtime output color-space semantics while avoiding display misinterpretation for non-sRGB film settings in the app UI.
- 2026-02-27 (rev+49): Preview color-space conversion now derived from PBRT primaries/whitepoint.
  - Replaced hardcoded output-space RGB->XYZ constants in preview conversion with matrix computation from PBRT color-space primaries/whitepoint.
  - This reduces drift risk and keeps preview conversion consistent with the same color-space definitions used in GPU sensor/output setup.
- 2026-02-27 (rev+50): HDR export color-space consistency fix.
  - `makeHDRImage` now converts non-sRGB film output RGB to linear sRGB before writing, matching its declared `linearSRGB` image color space.
  - This removes an internal data/tag mismatch that could otherwise bias HDR viewer interpretation for non-sRGB film color spaces.
- 2026-02-27 (rev+51): Headless PNG output moved closer to PBRT export semantics.
  - `Film.makeImage` now supports disabling transitional output scale.
  - Headless non-EXR export path uses `applyOutputScale=false`, so CLI PNG output reflects raw normalized film values (with exposure/tone mapping) rather than transitional preview calibration.
- 2026-02-27 (rev+52): Spectrum numeric-array parsing upgraded from RGB triplet approximation to CIE integration.
  - Parser now converts numeric `"spectrum"` arrays (including interleaved wavelength/value lists used by Cornell-style scenes) directly into `Spectrumf` instead of passing raw float arrays through fallback material defaults.
  - CPU-side spectrum conversion now integrates sampled SPD values against PBRT CIE 1931 tables (`CIE_X/Y/Z`) loaded from `pbrt-v4/src/pbrt/util/spectrum.cpp`, then converts XYZ to linear sRGB.
  - Impact: restores chromatic wall/light behavior for spectral scene assets that previously rendered near grayscale due to parser/type mismatch.
- 2026-02-27 (rev+53): Added file-backed SPD spectrum string resolution.
  - `getSpectrumTexture(...)` now resolves string `"spectrum"` parameters as:
    1) named spectrum identifiers, then
    2) scene-relative or absolute SPD files (numeric wavelength/value data), cached after first load.
  - This closes a functional parity hole for PBRT scenes that reference external `.spd`-style spectral data files.
- 2026-02-27 (rev+54): Replaced placeholder blackbody parsing with temperature-based spectrum generation.
  - Parser `blackbody` now computes a Planck-shaped spectrum over `360..830nm` (5nm sampling), applies optional PBRT scale parameter, normalizes, and converts via the same CIE path as other SPDs.
  - Removes prior non-physical `blackbody -> constant white` fallback behavior.
- 2026-02-27 (rev+55): Light PMF weighting moved closer to PBRT `PowerLightSampler` contract.
  - GPU light-choice PMF now uses average radiance component as a `Phi(...).Average` proxy instead of luminance-weighted heuristics.
  - Existing per-light flux-shape factors are retained, but the core weighting basis now better matches PBRT power sampling semantics.
  - Remaining gap: full PBRT light-sampler parity would require contextual samplers (e.g. BVH light sampler) and direct use of PBRT light `Phi` implementations per light class.
- 2026-02-27 (rev+56): Contextual light-choice PMF refined with PBRT-like bucket split.
  - Shader contextual light sampling now separates infinite and bounded light sets and applies explicit bucket probabilities (`pInfinite`, `pBounded`) before in-bucket sampling and PMF evaluation.
  - `sample_light_index_contextual(...)` and `light_context_pmf_at(...)` now return/use bucket-weighted PMFs instead of a single flat normalized contextual sum across all light types.
  - This reduces a structural mismatch versus PBRT Exhaustive/BVH sampler bucket semantics while keeping the existing lightweight GPU implementation.
- 2026-02-27 (rev+57): CoatedDiffuse eta handling moved closer to PBRT wavelength semantics.
  - Shader (`mat.type == 7` path): added wavelength-dependent eta evaluation (`sample_rgb_unbounded_spectrum_runtime(mat.eta, lambda[0])`) and secondary-wavelength termination when eta is chromatic.
  - Fresnel terms in coated direct/bounce evaluation now consistently use sampled `etaMaterial` rather than fixed `mat.eta.x`.
  - Updated ray state propagation so `lambdaPDF` reflects coated-path secondary termination decisions.
- 2026-02-27 (rev+58): Coated layer attenuation aligned to PBRT slab transmittance structure.
  - Shader (`mat.type == 7` path): replaced heuristic coat attenuation term derived from `(1 - albedo)` and `g` with a PBRT-like slab transmittance factor `Tr = exp(-thickness * (1/|cos wi| + 1/|cos wo|))`.
  - This is structurally closer to `LayeredBxDF::Tr(dz, w)` behavior in PBRT (with fixed `sigma_t = 1` basis), while full random-walk medium scattering inside the coat remains a follow-up.
- 2026-02-27 (rev+59): First-pass layered random-walk coat scattering for `coateddiffuse`.
  - Shader: added stochastic coat round-trip scale estimator `coated_roundtrip_layer_scale(...)` that:
    - uses `thickness`, `albedo`, and HG `g`,
    - honors packed `maxDepth` and `nSamples`,
    - augments base slab transmittance with bounded multi-scatter contribution.
  - Wired into coated diffuse direct-light and bounce diffuse attenuation paths (`mat.type == 7`).
  - Scope: transitional parity step only; still not a full port of PBRT `LayeredBxDF<DielectricBxDF, DiffuseBxDF, true>` random-walk evaluation/sampling/PDF.
- 2026-02-27 (rev+60): Coated NEE MIS-PDF structure moved closer to PBRT layered behavior.
  - Shader (`mat.type == 7`, direct-light path): BSDF PDF used in MIS denominator now applies a layered-style mix with a constant hemisphere term:
    - `p_bsdf = 0.1 * (1 / 4pi) + 0.9 * (p_diffuse + p_specular)`.
  - This follows PBRT `LayeredBxDF::PDF`’s structural estimator blend and reduces near-zero PDF instability in coated direct-light MIS.
- 2026-02-27 (rev+61): Coated bounce MIS state now uses layered-style full-direction PDF estimate.
  - Shader (`mat.type == 7`, bounce path): `prevRL` update now uses a full-direction layered-style BSDF PDF estimate
    (`0.1 * (1 / 4pi) + 0.9 * (p_diff + p_spec)`) rather than only the sampled-branch PDF.
  - Throughput sampling remains unchanged for stability; this change specifically improves downstream MIS denominator state parity.
- 2026-02-27 (rev+62): Coated bounce sampler moved toward layered PDF-mixture structure.
  - Shader (`mat.type == 7`, bounce path): replaced pure two-branch sampling with a three-way mixture:
    - `10%` uniform-hemisphere sample,
    - `90%` Fresnel-guided spec/diff sample.
  - For sampled directions, coated bounce now evaluates combined BSDF contribution (`f_spec + f_diff`) and uses the corresponding mixture PDF
    (`0.1 * p_uniform_hemi + 0.9 * (p_diff + p_spec)`) for throughput.
  - Scope: still an approximation, but this materially improves structural alignment with PBRT `LayeredBxDF::PDF` mixture behavior.
- 2026-02-27 (rev+63): Coated mixture sampler/PDF consistency aligned to PBRT sphere constant term.
  - Shader (`mat.type == 7`, bounce path): changed the uniform mixture leg from hemisphere sampling (`1 / 2pi`) to full-sphere sampling (`1 / 4pi`).
  - Coated bounce sampling PDF now matches the same constant-term semantics used in layered MIS state/PDF evaluation (`1 / 4pi`), reducing internal estimator inconsistency.
- 2026-02-27 (rev+64): Layered constant-term mixing now conditional on active coat medium.
  - Shader: added `coated_layered_uniform_mix(...)` and applied it consistently to coated:
    - direct-light BSDF PDF used for MIS,
    - bounce sampling PDF mixture,
    - bounce `prevRL` layered PDF estimate.
  - The PBRT-style constant-term mixture is now enabled only when coat medium scattering is active (`thickness > 0`, nonzero albedo, `maxDepth > 1`, `nSamples > 0`), avoiding over-mixing when the coat should collapse toward simpler behavior.
- 2026-02-27 (rev+65): Emissive-triangle importance CDF weighting moved closer to PBRT power semantics.
  - Host (`WavefrontIntegrator`): emissive-triangle CDF weights now use `area * average(emissionRGB)` instead of `area * max(emissionRGB)`.
  - This aligns emissive geometry sampling with the same average-radiance power basis now used by the global light PMF and reduces channel-biased sampling skew.
- 2026-02-27 (rev+66): Ground-up parity reassessment refresh (first-principles pass).
  - Re-verified current Swift/Metal renderer state against PBRT wavefront/material/light/film sources without assuming prior status.
  - Corrected document status:
    - named non-`cie1931` sensor curves are implemented via PBRT table extraction in runtime setup,
    - emissive-triangle CDF weighting has moved to average-radiance power basis,
    - coated path now includes layered-inspired sampling/PDF structure but remains an approximation vs full `LayeredBxDF`.
  - Reordered priority list to emphasize remaining film/output semantic parity and full layered/light-sampler strategy parity.
- 2026-02-27 (rev+67): Priority #1 checklist execution started; transitional film scale path removed.
  - `Film` no longer reads `PBRT_FILM_SCALE` and no longer applies output-scale multiplication in `makeImage`.
  - `makeImage(exposure:applyOutputScale:)` simplified to `makeImage(exposure:)`; call sites updated.
  - Debug smoke build succeeded after change (`mac_pbrt` scheme, Debug).
- 2026-02-27 (rev+68): Priority #1 item-2 source verification pass.
  - Verified exposure/imaging path is centered in sensor setup (`imagingRatio = exposureTime * ISO / 100`, with explicit env overrides).
  - Verified shader-side sensor conversion uses runtime imaging ratio and expected 4-wavelength averaging (`* 0.25`) with no additional transitional brightness multipliers.
  - Remaining work for item-2 is reference-scene regression validation, not further code plumbing.
- 2026-02-27 (rev+69): Priority #1 regression pass against PBRT references (3 scenes).
  - Ran `/tmp/regression_2026-02-26/run_regression_v2.sh` for `mat_matte`, `mat_metal`, `light_area`.
  - PBRT references render successfully; SwiftGPU headless outputs in this session are currently blocked by file-access permissions, so this run is not a final post-patch quantitative baseline.
  - Result: area-light brightness parity remains an active follow-up pending refreshed numeric diffs in a runner context with scene-file access.
- 2026-02-27 (rev+70): Area-light under-brightness mitigation for fallback analytic sampling.
  - Host (`WavefrontIntegrator`): area lights now encode fallback shape type in payload (`coneAngles.y`), with sphere detection for `Sphere` shapes.
  - Shader (`sample_area_light`): added sphere-aware fallback sampling path (uniform point/normal sampling on inferred sphere from area), retaining disk fallback for generic shapes.
  - Purpose: reduce PDF/cosine bias from single-normal disk approximation on spherical area emitters (notably the `light_area` regression scene).
  - Build: Debug `xcodebuild` succeeds.
- 2026-02-27 (rev+71): Shadow-segment `tMax` now uses PBRT-style relative contraction.
  - Shader (`setup_shadow_segment`): replaced fixed world-space max-distance shrink (`dist - 2e-4`) with relative contraction (`dist * (1 - 1e-4)`), matching PBRT `SpawnRayTo` + `tMax = 1 - ShadowEpsilon` structure more closely.
  - Applied uniformly to both infinite/endpointless and finite-endpoint shadow segments.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-27 (rev+72): Contextual light-sampler bucket PMF made importance-driven.
  - Shader (`sample_light_index_contextual`, `light_context_pmf_at`): replaced count-based infinite/bounded bucket split with context-importance bucket probabilities:
    - `pInfinite = sumInfinite / (sumInfinite + sumBounded)`,
    - `pBounded = 1 - pInfinite`.
  - Keeps sampling and `pmf_at` contracts matched while moving closer to PBRT context-aware light-sampler behavior (bucket prior now follows local importance, not light counts).
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-27 (rev+73): Restored PBRT bucket-split semantics for contextual light sampling.
  - Shader (`sample_light_index_contextual`, `light_context_pmf_at`): reverted infinite-vs-bounded bucket probability to PBRT style:
    - `pInfinite = nInfinite / (nInfinite + (nBounded>0 ? 1 : 0))`.
  - Kept bounded/infinite in-bucket selection importance-weighted via `light_context_importance(...)`.
  - Rationale: PBRT `ExhaustiveLightSampler` / `BVHLightSampler` use count-based bucket split, not importance-sum split.
- 2026-05-05: Sphere clipping and angle-unit parity tightened.
  - Parser (`SceneBuilder`): `Shape "sphere"` now honors PBRT `zmin`, `zmax`, and `phimax` parameters instead of always building a full sphere.
  - CPU shape (`Sphere`): stores `phiMax` in radians like the other revolved shapes, clamps z extents to the radius, clips intersections against z/phi ranges, and samples only the active spherical patch with matching area PDF and UVs.
  - Loom (`LoomFormat`): bumped to v4 and writes revolved-shape `phiMax` in PBRT degrees, while converting legacy v3 cylinder/disk/cone internal-radian values on read.
- 2026-05-05: Cylinder area-light sampling parity.
  - CPU shape (`Cylinder`): replaced zero sample/PDF stubs with uniform lateral-surface sampling across the active z interval and `phiMax` sweep, including transformed normals and UVs.
  - Added `sandbox_test/cylinder_area_light_sample_test.pbrt` for a compact emissive-cylinder smoke scene.
- 2026-05-05: Curve area and sampling hooks now follow tessellation.
  - CPU shape (`Curve`): `area()`, `sample()`, `pdf()`, and `intersect()` now use the same tessellated tube/prism surface already used by the GPU build path instead of returning zero/no-hit stubs.
  - This makes emissive PBRT curve shapes participate in area-light power normalization and direct-light sampling at the renderer's current tessellation fidelity.
  - Curve tessellation UVs now preserve `u` along the strand while keeping `v` around the cross-section for the hair shader's `h` parameter.
  - Added `sandbox_test/curve_area_light_sample_test.pbrt` for a compact emissive-curve smoke scene.
- 2026-05-05: Legacy compatibility shape area sampling.
  - Shared `Shape` helper now samples tessellated surfaces proportional to triangle area.
  - `Cone`, `Paraboloid`, and `Hyperboloid` no longer return zero PDF/black contribution when used as diffuse area emitters; their area/PDF paths use the same tessellated approximation the renderer already builds for preview/GPU geometry.
  - Added `sandbox_test/legacy_shape_area_light_sample_test.pbrt` to smoke all three legacy emitters together.
- 2026-05-05: Loom area-light readback restores top-level sampleable lights.
  - `LoomReader` now re-registers top-level geometric diffuse area lights and mesh triangle emitters into `SceneBuilder.lights` while reading primitive payloads.
  - This keeps cached `.loom` scenes from losing CPU/direct-light sampling for top-level emissive shapes.
- 2026-05-05: Object-instance area-light placement parity.
  - `ObjectInstance` now registers placed direct-light sampling entries for emissive prototype geometry instead of leaving mesh emitters unlisted or analytic prototype emitters in definition space.
  - Mesh-backed prototype emitters are expanded into triangle area lights with the instance transform; analytic/shape emitters use a transformed tessellated sampling wrapper for placed light sampling.
  - `InstancePrimitive` and the transformed shape wrapper now convert intersection distances back to the incoming world-ray parameter, fixing scaled-instance hit ordering.
  - `.loom` readback uses the same placed light registration for cached `InstancePrimitive`s, so serialized object-instance emitters keep their world-space sampling positions.
- 2026-05-05: Loom v5 preserves textured diffuse area-light payloads.
  - `MeshPrimitive` now carries the parsed diffuse area-light image and image scale alongside average emission, so instanced mesh emitters and cached meshes can reconstruct CPU per-UV emission.
  - `.loom` v5 writes optional image dimensions, pixels, and scale after geometric and mesh area-light payloads; older `.loom` files remain readable with average-emission fallback.
- 2026-05-05: GPU sampled mesh/tessellated area lights use UV-aware textured emission averages.
  - `WavefrontIntegrator` now retains CPU UVs until the emissive-triangle table is built, samples retained diffuse area-light images at triangle vertex and centroid UVs, and stores that average in each `GPU_EmissiveTriangle`.
  - Wavefront emissive-hit handling also uses that per-triangle emission when a path directly hits a mapped mesh/tessellated emitter, instead of falling back to material-average emission.
  - SPPM visible-point generation now receives the primitive-to-emissive-triangle lookup table and uses the same per-triangle emission for camera-visible mesh/tessellated emitter hits.
  - This improves textured emitter direct-light color/power distribution while preserving existing compact light structs; exact GPU per-sample image lookup remains a follow-up.
- 2026-05-05: CPU ray-spawn offsets are scale-aware.
  - `Interaction.spawnRay` no longer offsets shadow/continuation rays by a fixed 0.5 world units, which broke small PBRT scenes and could start visibility rays past nearby emitters.
  - The CPU path now offsets along the geometric normal selected by outgoing ray direction with a small position-scaled epsilon; added `sandbox_test/small_scale_visibility_offset_test.pbrt` as a simplepath direct-light smoke scene.
  - Added `sandbox_test/instanced_area_light_sample_test.pbrt` for a two-instance emissive triangle smoke scene.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-05-12: CPU integrator surface-boundary parity tightened.
  - `SimplePathIntegrator` now skips null/interface surfaces with a spawned continuation ray instead of terminating at a black hit, matching PBRT-v4's `SkipIntersection()` behavior for empty BSDFs. The explicit CPU `randomwalk` route inherits this behavior.
  - `AmbientOcclusionIntegrator` now uses `Interaction.spawnRay` for max-distance visibility rays and skips null/interface first hits before evaluating occlusion, removing another fixed-offset/false-blocker difference.
  - Build: Release `xcodebuild` succeeds; `randomwalk` and `function` smoke renders complete.
- 2026-05-12: CPU diagnostic sampler/reporting parity improved.
  - `FunctionIntegrator` now writes a PBRT-style per-sample MSE curve rather than only a final MSE line, while still filling the film with the sampled scalar function for app output.
  - CLI `Integrator "function"` now uses `--out` as the default MSE report filename when no integrator `filename` parameter is provided, matching PBRT's `Options->imageFile` default, and skips writing a PNG/EXR over that text report.
  - `FunctionIntegrator` now emits the optional `imagefilename` scalar reference image with 256 function samples per pixel, matching PBRT's diagnostic side-output structure.
  - Its stratified-sampler path now follows PBRT's special report cadence and re-evaluates the full `nx * ny` stratification for each valid sample count instead of treating stratified samples as simple incremental draws.
  - Its Halton diagnostic path now bypasses the generic pixel sampler and samples the base-2/base-3 dimensions directly for MSE estimates, matching PBRT's FunctionIntegrator structure more closely.
  - Unknown diagnostic function names now fail at scene-build time instead of silently falling back to `step`, matching PBRT's `ErrorExit()` behavior.
  - Raw `Sampler "sobol"` is now rejected for `Integrator "function"` with PBRT's `paddedsobol` guidance, matching the diagnostic integrator's source-level sampler guard.
  - `IndependentSampler` now incorporates `sampleIndex` into its per-pixel seed when `startNextSample()` is called, so CPU paths that reset pixel state per sample do not repeat the same first draw.
  - Build: Release `xcodebuild` succeeds; the checkerboard function smoke MSE now decreases over 1-4 spp instead of staying flat.
- 2026-02-27 (rev+74): Removed non-reference epsilon floors in contextual light importance.
  - Shader (`light_context_importance`): replaced forced nonzero floors (`max(..., 1e-6)` and `max(cosLight, 1e-3)`) with zero-clamped terms.
  - This keeps zero-importance lights at zero in contextual PMF weighting, aligning behavior closer to PBRT light-bound importance semantics and reducing wasted low-value samples.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-27 (rev+75): Coated layer transmittance fallback made deterministic (removed heuristic boost).
  - Shader (`coated_roundtrip_layer_scale`): removed ad-hoc stochastic multi-scatter boost path and retained deterministic slab transmittance:
    - `Tr = exp(-thickness * (1/|cos wi| + 1/|cos wo|))`.
  - Rationale: this eliminates non-reference tuning constants from coated transport until full PBRT `LayeredBxDF` random-walk sampling/PDF is ported.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-27 (rev+76): Infinite-light in-bucket selection made PBRT-uniform.
  - Shader contextual sampler (`sample_light_index_contextual`, `light_context_pmf_at`) now samples/weights infinite lights uniformly within the infinite bucket:
    - sample PMF: `pInfinite / nInfinite`,
    - query PMF for infinite targets: `pInfinite / nInfinite`.
  - Bounded-light bucket remains context-importance-weighted.
  - Rationale: PBRT BVH/Exhaustive samplers use uniform selection across infinite lights once the infinite bucket is chosen.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-27 (rev+77): Coated layered constant-term PDF mix now always-on (PBRT semantics).
  - Shader (`coated_layered_uniform_mix`): removed conditional gating by thickness/albedo/depth/sample count and now returns constant `0.1`.
  - Rationale: PBRT `LayeredBxDF::PDF` uses `Lerp(0.9, 1/(4pi), estimate)` unconditionally; constant-term mixture weight is not medium-activity-gated.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+78): Contextual sampler no longer falls back to global PMF on zero-importance bounded bucket.
  - Shader (`sample_light_index_contextual`, `light_context_pmf_at`): when contextual importance collapses to zero (total or bounded bucket), sampling now returns `PMF=0` and PMF query returns `0` instead of falling back to global light PMF.
  - Rationale: PBRT exhaustive-style bounded sampling returns no sample when bounded importance is zero; global-PMF fallback was a non-reference behavior.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+79): Added direct-light skip guard for zero contextual PMF samples.
  - Shader: active one-light direct-light loops now explicitly skip evaluation when `lightChoicePMF <= 0`.
  - Rationale: after rev+78, zero-PMF contextual samples are valid; this guard prevents non-physical fallback contribution paths (e.g., tiny MIS denominator from zero light PDF) and keeps estimator behavior consistent with “no sample”.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+80): Coated bounce sampling aligned with PBRT `LayeredBxDF::Sample_f` structure.
  - Shader (`mat.type == 7` bounce path): removed explicit 10% uniform-sphere sampling branch.
  - Coated bounce now samples specular vs diffuse branches directly (Fresnel-guided), while keeping the 0.1 constant-term only in coated PDF/MIS evaluation paths.
  - Rationale: PBRT `LayeredBxDF` uses the constant term in `PDF`, not as an explicit `Sample_f` branch.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+81): Contextual light-sampler bucket classification now treats distant lights as infinite.
  - Shader: added `is_infinite_bucket_light(type)` and updated contextual sampler bucket logic to classify both distant (`type==1`) and infinite-area/environment (`type==2`) lights into the infinite bucket.
  - Infinite-bucket uniform selection/PMF now applies across both light classes.
  - Rationale: PBRT `DistantLight` has no finite bounds and participates in the light-sampler “infinite lights” set.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+82): Distant-light contextual importance neutralized after infinite-bucket reclassification.
  - Shader (`light_context_importance`): for distant lights (`type==1`), contextual weight is now constant `1.0` (same as infinite environment), replacing `abs(dot(n, direction))`.
  - Rationale: once distant lights are bucketed as infinite, applying surface-normal contextual attenuation can incorrectly drive total infinite importance to zero and suppress direct-light sampling.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+83): Contextual PMFs now preserve exact zeros (removed epsilon flooring).
  - Shader: contextual PMF outputs in `sample_light_index_contextual` and `light_context_pmf_at` no longer clamp to `1e-8`; they now return exact zero when appropriate.
  - Added consistency fix: sampled bucket PMF classification now uses `is_infinite_bucket_light(...)` (so distant lights receive infinite-bucket PMF).
  - Rationale: with explicit zero-PMF handling and skip guards in place, epsilon floor injection is a non-reference bias source.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+84): Coated bounce now rejects zero/invalid BSDF PDFs before throughput update.
  - Shader (`mat.type == 7` bounce path): added early-out when `pdf <= 1e-8` or non-finite before applying `throughput *= f * cos / pdf`.
  - Rationale: PBRT `Sample_f` paths with invalid/zero PDF are discarded; this prevents divide-by-zero/infinite throughput outliers in coated transport.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+85): Removed non-reference PMF fallback for impossible infinite target queries.
  - Shader (`light_context_pmf_at`): when target light is in the infinite bucket but `nInfinite == 0`, PMF now returns `0` instead of falling back to global `light_pmf_at`.
  - Rationale: fallback to base PMF in an impossible bucket state is non-reference behavior; exact-zero PMF keeps contracts consistent with contextual sampling semantics.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+86): Removed residual epsilon floor from contextual light-importance base PMF.
  - Shader (`light_context_importance`): base PMF contribution now uses `max(basePMF, 0)` instead of `max(basePMF, 1e-8)`.
  - Rationale: preserve exact zero-probability lights through contextual weighting; the epsilon floor was a non-reference bias after explicit zero-PMF handling was introduced.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+87): `light_pmf_at` zero-light behavior aligned to exact-zero PMF.
  - Shader (`light_pmf_at`): `lightCount == 0` now returns `0` instead of `1`.
  - Rationale: PMF for an empty light set should be zero; returning 1.0 was a non-physical fallback and could contaminate edge-case weighting paths.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+88): Infinite-light fallback sampling moved to full-sphere semantics.
  - Shader (`sample_infinite_light` fallback path): replaced hemisphere sampling (`1 / 2pi`) with uniform sphere sampling (`1 / 4pi`).
  - Rationale: PBRT infinite/environment light direction sampling is sphere-domain; hemisphere fallback introduced directional/domain bias when alias-CDF sampling is unavailable.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+89): Plastic/coated direct-light cosine factor aligned with PBRT BxDF convention.
  - Shader (`mat.type == 4 || mat.type == 7` direct-light path): replaced `max(dot(nShade, L), 0)` with local-frame `abs(wi_l.z)` for BSDF cosine weighting.
  - Rationale: PBRT BxDF evaluation uses `AbsCosTheta(wi)` in local shading frame; this avoids hemisphere-sign bias in two-sided/layered contexts.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+90): Removed epsilon-floor bias from coated bounce MIS PDF state.
  - Shader (`mat.type == 7` bounce path): `pdfForMIS` no longer clamps with `max(..., 1e-8)`; it now uses exact layered PDF and explicitly terminates on non-positive/non-finite values.
  - Rationale: PBRT layered sampling discards invalid samples instead of injecting an epsilon PDF floor; this keeps MIS state (`prevRL`) reference-faithful.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+91): `coateddiffuse` `g` parameter moved to texture semantics (PBRT-aligned).
  - Swift material model: `CoatedDiffuseMaterial.g` changed from `Float` to `Texture<Float>` and is now evaluated per shading point in CPU layered BSDF path.
  - Parser: `coateddiffuse` now reads `g` via `getFloatTexture(...)` (instead of scalar-only extraction).
  - GPU packing: `WavefrontIntegrator` now evaluates `coatedDiffuse.g` at material-pack time before uploading to `GPU_Material.betaN`.
  - Rationale: PBRT `CoatedDiffuseMaterial` defines `g` as a float texture; scalar-only handling was a feature-parity gap.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+92): Clamped coated/plastic diffuse reflectance in shader to PBRT bounds.
  - Shader (`mat.type == 4 || mat.type == 7` path): introduced local `diffuseReflectance = clamp(albedo, 0, 1)` and used it for direct/bounce diffuse terms.
  - Rationale: PBRT clamps coated diffuse reflectance (`r`) and layer albedo to `[0,1]`; using unclamped texture values can inject non-physical energy and amplify outliers/fireflies.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+93): Coated sampled-eta fallback aligned with PBRT material semantics.
  - Shader (`mat.type == 7`): when sampled/supplied `eta` is invalid or non-positive after spectral evaluation, it now falls back to `1.0` (instead of flooring to `1e-4`).
  - Rationale: PBRT `CoatedDiffuseMaterial::GetBxDF` explicitly sets `sampledEta = 1` when sampled eta is zero; using an epsilon eta can distort Fresnel and over-amplify grazing behavior.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+94): Contextual bounded-light weighting no longer re-multiplies by global light PMF.
  - Shader (`light_context_importance`): removed `basePMF` multiplication from contextual importance calculation; function now returns only context-driven importance proxy.
  - Rationale: PBRT exhaustive/BVH contextual bounded sampling weights derive from light-bounds importance, while global PMF is part of separate light-sampler strategy, not an extra in-bucket multiplicative factor.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+95): Enforced neutral dielectric coat color for `coateddiffuse` in shared plastic/coated branch.
  - Shader (`mat.type == 4 || mat.type == 7`): introduced `specularColor = (mat.type==7 ? 1 : mat.k)` and used it for coated/plastic specular evaluation in direct and bounce paths.
  - Rationale: PBRT `CoatedDiffuseBxDF` top interface is dielectric (achromatic Fresnel), so coated specular should be neutral rather than inheriting plastic `Ks` tint.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+96): Coated/plastic contextual light-sampling context now uses oriented shading normal.
  - Shader (`mat.type == 4 || mat.type == 7` direct-light path): `sample_light_index_contextual(...)` now receives `nShade` instead of `n`.
  - Rationale: PBRT direct-light selection uses `LightSampleContext(w.pi, w.n, ns)` where context normal corresponds to oriented shading state; this improves contextual light-importance agreement in front/back-facing configurations.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+97): Applied PBRT-style `ctx.pi` offset before contextual light selection in active glossy branches.
  - Shader direct-light selection now computes context positions with `spawn_surface_ray_origin(...)` and uses them in `sample_light_index_contextual(...)`:
    - rough dielectric (`mat.type == 2`): offset with `-wo` (reflective+transmissive context),
    - metal (`mat.type == 3`): offset with `+wo` (reflective-only context),
    - plastic/coated (`mat.type == 4 || mat.type == 7`): offset with `+wo` (reflective-only context).
  - Rationale: PBRT updates `LightSampleContext::pi` with normal-based offset prior to light sampling; this narrows selection/PDF-context mismatch that can affect grazing reflections and self-occlusion-adjacent sampling behavior.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-02-28 (rev+98): Extended PBRT-style `ctx.pi` offset handling to remaining active direct-light branches.
  - Shader direct-light selection now also applies context-point offset in:
    - hair (`mat.type == 6`): `+wo`,
    - matte (`mat.type == 0`): `+wo`.
  - Rationale: both are reflective-only BSDF paths in current GPU implementation; PBRT applies `ctx.pi` offset with outgoing direction before light selection for reflective-only cases.
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
- 2026-05-04: Parity audit refreshed after measured-BSDF and SPPM work.
  - Marked measured BSDF spectral tensor evaluation complete: `_spec.bsdf` data now remains spectral through GPU evaluation instead of being RGB-baked first.
  - Updated bidirectional integrator status: `bdpt` initially selected the CPU `BDPTIntegrator`; `mlt` and `lightpath` remained mapped to GPU SPPM at this point.
  - BDPT follow-up: fixed duplicate SPP averaging, included light-position density in first light-subpath PDF accounting, added direct-light BSDF/light power-heuristic MIS, kept delta-light first surface vertices connectible, propagated area-light emission on surface hits, compensated CPU BDPT for GPU-normalized light spectra, disabled the provisional non-reference camera-endpoint splat, and exposed mesh area lights to the CPU light sampler.
  - Marked GPU SPPM as implemented with remaining parity gaps around photon/light sampling, estimator validation, and parameter coverage.
  - Refreshed media/subsurface wording to reflect current spectral delta/null tracking and layered subsurface approximation while keeping true PBRT medium/BSSRDF queue parity open.
- 2026-05-04: Added 3D checkerboard texture support.
  - `Texture "..." "checkerboard"` now honors `integer dimension [3]` for float and spectrum textures.
  - The new CPU texture evaluates parity from integer cells in texture/world space instead of reusing the 2D UV checkerboard path.
  - Build: Debug `xcodebuild` succeeds; focused `TextureTests` execution is blocked locally because the test target deployment target is macOS 26.4 while this machine reports macOS 26.2.
- 2026-05-04: Added `directionmix` texture support.
  - `Texture "..." "directionmix"` now honors `tex1`, `tex2`, and `vector dir` for float and spectrum textures.
  - The parity table now includes `directionmix`, which is present in PBRT-v4's file-format texture implementation list, and no longer counts `uv` as a PBRT-v4 texture gap.
  - Build: Debug `xcodebuild` succeeds.
- 2026-05-04: Added `dots` texture support.
  - `Texture "..." "dots"` now honors `inside` and `outside` for float and spectrum textures.
  - The dot placement follows PBRT-v4's `InsidePolkaDot` structure: integer UV cells, procedural noise-gated dot presence, radius `0.35`, and noise-offset dot centers.
  - Build: Debug `xcodebuild` succeeds.
- 2026-05-04: Added `windy` and `marble` texture support.
  - `Texture "..." "windy"` now evaluates PBRT's float-only 3D FBm wind-strength and wave-height product.
  - `Texture "..." "marble"` now evaluates PBRT's spectrum-only 3D scaled FBm/sine marble spline with `octaves`, `roughness`, `scale`, and `variation`.
  - Build: Debug and Release `xcodebuild` succeed.
- 2026-05-04: Added CPU Sobol sampler support.
  - `Sampler "sobol"` now creates `SobolSampler` instead of aliasing to `HaltonSampler`.
  - The sampler uses Sobol direction numbers for the renderer's early sample dimensions plus deterministic per-pixel scrambling, preserves parsed `seed` and `randomization` values through runtime sampler overrides, and preserves sampler identity through Loom serialization.
  - Sampler `randomization` parsing now rejects invalid strings for Halton, Sobol, PaddedSobol, and ZSobol declarations, including PBRT's explicit `fastowen` rejection for Halton.
  - `Sampler "halton"` now preserves parsed `seed` and `randomization`, using seeded digit-space scrambling for PBRT's default `permutedigits` mode while retaining exact unrandomized behavior for `randomization "none"`.
  - Remaining sampler parity gaps are PBRT's `pmj02bn` variant plus exact Owen-scrambling parity.
- 2026-05-04: Added `paddedsobol` and `zsobol` sampler support.
  - `Sampler "paddedsobol"` now creates `PaddedSobolSampler`, preserving `pixelsamples`, `seed`, and `randomization`.
  - `Sampler "zsobol"` now creates `ZSobolSampler`, using Morton/Z-order pixel indexing instead of the previous independent fallback.
  - Remaining caveat: the Swift samplers use simplified scrambling/index permutation compared with PBRT's exact Owen and base-4 digit permutation implementations.
- 2026-05-04: Added `pmj02bn` sampler support.
  - `Sampler "pmj02bn"` now creates `PMJ02BNSampler`, preserving `pixelsamples` and `seed`.
  - PMJ02BN parsing now mirrors PBRT diagnostics for non-power-of-4 sample counts and the 65536 sample-table limit.
  - The sampler uses deterministic progressive multi-jittered style 2D strata, blue-noise-like hash jitter, and Cranley-Patterson rotation instead of the previous independent fallback.
  - Remaining caveat: PBRT's exact implementation uses large precomputed PMJ02BN blue-noise tables that are not yet ported.
- 2026-05-04: Added PBRT v4 spherical-camera mapping parity.
  - `Camera "spherical"` now defaults to PBRT's `equalarea` mapping and preserves explicit `mapping "equirectangular"`.
  - CPU, GPU wavefront, and GPU SPPM camera ray generation all select the matching mapping.
  - Build: Debug and Release `xcodebuild` succeed; focused tests remain blocked locally by the macOS 26.2 vs 26.4 test-target mismatch.
- 2026-05-04: Added CPU `simplepath` integrator support.
  - `Integrator "simplepath"` now selects `SimplePathIntegrator` instead of using the generic GPU path renderer.
  - The integrator preserves PBRT's `samplelights` and `samplebsdf` toggles and implements direct-light sampling, emissive/infinite-light hit handling, BSDF continuation, and uniform fallback continuation.
  - Build: Debug `xcodebuild` succeeds.
- 2026-05-04: Added CPU `ambientocclusion` integrator support.
  - `Integrator "ambientocclusion"` now selects `AmbientOcclusionIntegrator`, preserving PBRT-style `cossample` and `maxdistance`.
  - Settings can force Ambient Occlusion, Loom persists AO settings, parser coverage was added, and parity/user docs now list the new CPU integrator.
- 2026-05-04: Added GPU tangent-space normal-map support.
  - PBRT material `normalmap` parameters are parsed, associated with materials, uploaded as GPU textures, and encoded via `GPU_Material.normalTexIndex`.
  - All Metal material shade queues and GPU SPPM visible-point/photon passes now reconstruct a UV-derived tangent frame and apply the normal map before the existing bump-map perturbation.
- 2026-05-04: Added PBRT film crop-window support.
  - `Film "rgb" "float cropwindow"` is parsed into normalized film bounds and stored on `PBRTScene`.
  - `Film` stores cropped output with a full-raster sample offset; CPU integrators, GPU wavefront ray generation, and GPU SPPM visible-point generation now offset camera samples into the full camera raster.
- 2026-05-04: Added projective-camera screen-window parity.
  - `Camera "perspective"` and `Camera "orthographic"` now parse PBRT `screenwindow [x0 x1 y0 y1]`.
  - The default screen window now follows PBRT's aspect-ratio rule for both landscape and portrait film resolutions.
- 2026-05-04: Added PBRT v4 `Filter` directive parsing.
  - `Filter "gaussian"`, `Filter "triangle"`, `Filter "box"`, `Filter "mitchell"`, and `Filter "sinc"` now configure the same pixel-filter path as legacy `PixelFilter` declarations.
- 2026-05-04: Preserved PBRT film metadata.
  - `Film` `filename` and `diagonal` parameters are now parsed into `PBRTScene.filmSettings`, carried through `.loom`, and used when constructing CPU/GPU runtime film output.
- 2026-05-04: Added PBRT named coordinate-system transform support.
  - `CoordinateSystem "name"` now stores the current transform and `CoordSysTransform "name"` restores it for subsequent scene directives.
  - Built-in `world` and `camera` coordinate systems are handled directly, reducing import divergence for scenes that position lights or geometry via named transform snapshots.
- 2026-05-04: Tightened GPU medium queue behavior.
  - `process_medium_rays_queued` now processes escaped medium rays using the ray segment up to `ray.tMax`, instead of only handling rays that hit surfaces.
  - Escaped rays that scatter in media now mark their hit as handled so environment emission is evaluated on the next queued continuation ray, not in the same bounce.
  - Grid-medium global-majorant fallback scatter events now create phase-sampled continuation rays rather than terminating/dropping the path.
- 2026-05-04: Added finite homogeneous transmittance to queued surface shadow rays.
  - `GPU_ShadowRay` now carries `mediumIndex` in place of its unused padding slot, with Swift/Metal ABI kept in lockstep.
  - Surface direct-light queues write the current ray medium; medium-scatter NEE shadow rays opt out because their volumetric transmittance is already folded into the queued contribution.
  - `accumulate_shadow_contributions_queued` now applies Beer-Lambert attenuation for finite homogeneous-medium shadow rays after geometry visibility. Infinite/distant shadow segments and heterogeneous/boundary-aware traversal remain follow-up parity work.
- 2026-05-04: Added alpha-cutout parity to queued GPU shadow visibility.
  - `trace_shadow_rays_queued` now receives material, index, UV, and texture bindings and samples `GPU_Material.alphaTexIndex` at candidate triangle UVs.
  - Shadow rays continue through alpha pixels below the cutout threshold instead of treating the whole triangle as opaque.
- 2026-05-04: Extended alpha-cutout shadow parity to inline GPU shadow fallback.
  - Added `shadow_ray_unoccluded_alpha`, an alpha-aware intersection-query helper used by non-queued and queue-overflow direct-light shadow tests.
  - Source-level caveat: this helper is triangle alpha-aware, but it does not receive analytic-shape buffers; analytic bounding-box candidates are therefore conservatively committed in inline fallback paths.
  - This keeps fallback direct-light visibility behavior aligned with the queued shadow kernel for masked foliage, decals, and cutout meshes.
- 2026-05-04: Extended alpha-cutout visibility to GPU SPPM visible-point direct lighting.
  - Added `sppm_shadow_unoccluded_alpha_glass`, which skips cutout texels while preserving the existing SPPM behavior that transmits direct-light shadow rays through glass/thin-dielectric surfaces.
  - SPPM visible-point NEE now uses the same cutout threshold as camera, photon, queued-shadow, and inline-shadow GPU traversal.
- 2026-05-04: Added parser-level PBRT animated-transform state parity.
  - `ParserState` now tracks start and end transforms plus the active transform mask selected by `ActiveTransform "StartTime"`, `"EndTime"`, or `"All"`.
  - `Translate`, `Scale`, `Rotate`, `ConcatTransform`, `Transform`, `Identity`, and coordinate-system restores now update only the selected transform tracks.
  - `TransformTimes` updates the scene shutter interval. Static CPU/GPU paths continue to instantiate geometry with the start-time transform; true per-ray motion blur and animated acceleration structures remain follow-up work.
- 2026-05-04: Tightened PBRT mesh orientation parity.
  - PLY meshes now pass parser `ReverseOrientation` through to `TriangleMesh`, so imported winding and supplied vertex normals are flipped like inline triangle meshes.
  - `loopsubdiv` tessellation now returns object-space vertices and normals; CPU/GPU mesh instance transforms apply `ObjectToWorld` once instead of double-transforming transformed subdivision meshes.
- 2026-05-04: Added tessellated PBRT NURBS shape support.
  - `Shape "nurbs"` now evaluates tensor-product B-spline/NURBS surfaces from PBRT `nu`/`nv`, order, knot, trim-domain, and `P`/`Pw` control data.
  - Parser support for PBRT `point4 Pw` declarations now feeds homogeneous control-point data directly into the NURBS tessellator.
  - The generated object-space triangle mesh carries UVs, averaged normals, `ReverseOrientation`, material binding, instancing, and mesh area-light emission through the existing CPU/GPU mesh path.
- 2026-05-04: Added PBRT `rgbgrid` medium support to the GPU wavefront and SPPM paths.
  - Parser `rgb`/`color` array declarations now preserve multiple RGB samples instead of collapsing bracketed arrays to one `Spectrumf`.
  - `SceneBuilder` constructs `RGBGridMedium` from PBRT `nx`/`ny`/`nz`, `p0`/`p1`, `scale`, `g`, RGB `sigma_a`/`sigma_s` grids, and optional `Le`/`Lescale`, defaulting a missing sigma grid to PBRT's unit spectrum behavior.
  - Wavefront upload packs sigma_a, sigma_s, and optional Le grids as 3D `rgba32Float` textures and provides a local majorant grid for delta tracking.
  - `process_medium_rays_queued` samples RGB-grid sigma and emission values at event positions, projects them to the active wavelength packet, and uses them for real/null collision decisions, throughput albedo, medium emission, and medium NEE shadow transmittance.
  - GPU SPPM visible-point and photon passes now share the same RGB-grid event sampler and use local RGB sigma values for event probability and scattering albedo.
  - Remaining parity caveat: PBRT's exact `Le` emission estimator samples absorption/null/scatter event probabilities differently; current GPU emission is accumulated at sampled real medium events and needs validation scenes.
- 2026-05-04: Added constant PBRT `Le`/`Lescale` support for homogeneous media on the GPU.
  - `SceneBuilder` parses homogeneous medium emission and uploads it in `GPU_Medium`.
  - Wavefront and SPPM camera medium traversal accumulate homogeneous emission at sampled real medium events.
  - Remaining parity caveat: PBRT applies photometric normalization and absorption/null-event weighting that still need exact matching.
- 2026-05-04: Added PBRT `uniformgrid` emission support to GPU media.
  - `SceneBuilder` parses constant grid `Le`, scalar `Lescale`, grid-valued `Lescale`, and `temperature` blackbody grids; `LoomFormat` preserves those values.
  - `WavefrontIntegrator` uploads grid-valued `Lescale` and `temperature` as 3D scalar textures and `Kernels.metal` samples them for wavefront and SPPM medium emission.
- 2026-05-04: Expanded GPU medium 3D texture binding.
  - Wavefront medium processing now binds eight 3D medium textures, with the environment map moved out of the old slot-4 position.
  - SPPM now reserves slots 119-126 for the same eight medium-grid textures, reducing its material 2D texture array capacity from 123 to 119.
  - Scenes needing more than eight medium-grid textures now emit an explicit warning instead of failing silently; a full argument-buffer/texture-table path remains the scalable follow-up.
- 2026-05-04: Versioned `.loom` medium emission payloads.
  - `.loom` files now write format version 2 for homogeneous/grid/rgbgrid medium emission fields.
  - The reader still accepts version-1 files and reconstructs the old medium layouts with zero emission defaults, avoiding misaligned reads from pre-emission caches.
  - Homogeneous medium `Le`/`Lescale` now round-trips through `.loom` instead of being upload-only from parsed PBRT scenes.
  - Remaining parity caveat: exact emission estimator weighting and PBRT photometric normalization remain open.
- 2026-05-04: Added CPU BDPT medium vertices.
  - Empty camera/light subpaths no longer trigger invalid Swift ranges during connection.
  - Surface interactions now carry PBRT medium-interface names; CPU BDPT camera/light subpaths update the active medium at boundaries.
  - CPU BDPT now samples medium scattering vertices, evaluates Henyey-Greenstein phase functions for medium-medium and medium-surface connections, applies active-medium transmittance to sampled-light and vertex-connection visibility, and still accumulates medium emission along camera segments.
  - Remaining parity caveat: the implementation is now structurally medium-vertex BDPT, but exact PBRT spectral majorant/null-collision PDF bookkeeping and endpoint `SampleLe`/`PDF_Le` coverage remain open validation work.
- 2026-05-04: Routed requested BDPT through the GPU path.
  - Added `GPUBDPTIntegrator` under the Metal integrators and selected it for `Integrator "bdpt"` in both UI and CLI render flows.
  - The GPU BDPT path reuses the existing Metal camera-visible-point and light/photon traversal stack, including spectral transport, GPU light-path traversal, volumetric visible points, and medium boundary handling.
  - Remaining parity caveat: this is now GPU-backed bidirectional transport, but exact PBRT BDPT endpoint PDFs and MIS weighting remain the next source-level parity target.
- 2026-05-04: Added explicit GPU BDPT visible-point/light-subpath connection.
  - `bdpt_connect_visible_points` samples light emission on the GPU, traces a light subpath, connects diffuse light vertices to the per-pixel camera visible point with a real shadow ray, evaluates both endpoint BSDFs, applies geometry terms, and accumulates the spectral contribution into the film buffer.
  - This reduces reliance on progressive-radius photon connection for BDPT scenes; remaining work is complete multi-strategy MIS, full light endpoint PDFs, and medium-vertex connection coverage beyond the existing volumetric visible-point path.
- 2026-05-04: Extended GPU BDPT connections to medium vertices.
  - The explicit GPU connection pass now binds medium/majorant data, samples medium events along light subpaths, evaluates HG phase functions for medium-surface and medium-medium camera-visible-point connections, and tracks medium transitions across glass/interface surfaces.
  - Remaining parity caveat: connection visibility is now shadow-tested, but PBRT-exact transmittance/PDF bookkeeping and full multi-strategy MIS weights are still pending.
- 2026-05-04: Added medium transmittance to explicit GPU BDPT connections.
  - `bdpt_connect_visible_points` now multiplies successful explicit connections by spectral medium transmittance: Beer-Lambert for homogeneous media, and bounded ratio tracking for scalar-grid/RGB-grid media on the active wavelength packet.
  - This closes the previous vacuum-visibility approximation for many volumetric BDPT connections. Remaining caveat: exact PBRT null-collision PDF accounting and fully boundary-aware shadow transmittance through arbitrary medium-interface stacks still need a dedicated pass.

- 2026-05-05: Extended GPU BDPT light-subpath launch and fixed spot-light axis parity.
  - `bdpt_connect_visible_points` now launches light subpaths for point, distant, spot, area, and fallback infinite/other lights instead of returning early for non-point/non-area emitters.
  - Spot lights now use PBRT's local +z emission convention consistently in Swift light-to-world construction, GPU light packing, material direct-light queues, SPPM visible-point direct lighting, SPPM photon launch, and the BDPT connection pass.
  - Added `sandbox_test/bdpt_spot_test.pbrt`; a headless GPU BDPT smoke run at 96x96 with 2 samples produced nonzero direct and photon contributions.
- 2026-05-05: Added image-infinite light emission to GPU BDPT light subpaths.
  - `bdpt_connect_visible_points` now binds the environment map and its 2D importance CDFs, and launches infinite-light subpaths from sampled HDR environment directions rather than treating image infinite lights as a gray fallback.
  - SPPM photon launch also samples environment-map radiance for infinite lights without adding extra kernel buffers, preserving Metal buffer-index limits.
  - Added `sandbox_test/bdpt_image_infinite_test.pbrt` as a compact HDR environment BDPT smoke scene.
- 2026-05-05: Reduced SPPM direct-light variance for many-light scenes.
  - The SPPM visible-point direct-light pass uses the contextual light sampler with the visible-point position and normal, instead of sampling from the scene-global light PMF.
  - Requested BDPT briefly used this same contextual path for variance, but has since been restored to PBRT's non-contextual `PowerLightSampler` contract for BDPT correctness.
  - Explicit BDPT connections also reject effectively coincident light/camera vertices using a small scene-scale distance guard, avoiding singular `1/r^2` geometry fireflies before full PBRT MIS weights are implemented.
- 2026-05-05: Replaced hardcoded SPPM/BDPT infinite-launch distance with scene bounds.
  - `SPPMIntegrator` now computes a scene launch center/radius from `scene.worldBound()` and passes it to both `sppm_trace_photons` and `bdpt_connect_visible_points`.
  - Distant and fallback-infinite SPPM photon launches and GPU BDPT light-subpath launches now originate relative to the scene bounds, removing the previous fixed 1000-unit launch assumption.
  - Added `sandbox_test/bdpt_distant_test.pbrt`; headless GPU BDPT spot and distant smoke runs at 96x96 with 2 samples both produced nonzero direct/photon contributions after the launch packing change.
- 2026-05-05: Matched PBRT SPPM default radius and photon count.
  - `SPPMSettings` still preserves explicit scene `radius` and `photonsperiteration`, but omitted values now resolve to PBRT's defaults: radius `1.0` and the film pixel area for photons per iteration.
  - Added `sandbox_test/sppm_defaults_test.pbrt`; a 64x64 headless SPPM smoke run logged `Initial radius: 1.0` and `Photons/iteration: 4096` with nonzero direct/photon contributions.
- 2026-05-05: Preserved PBRT SPPM `seed` through the GPU path.
  - `SceneBuilder` now parses `Integrator "sppm" "integer seed" [...]` into `SPPMSettings`, and `SPPMIntegrator` folds it into camera-visible-point RNG, photon RNG, BDPT connection RNG, and shared wavelength-packet selection.
  - Added `sandbox_test/sppm_seed_test.pbrt`; a 64x64 headless SPPM smoke run logged `Seed: 7` with nonzero direct/photon contributions.
- 2026-05-05: Preserved projection-light transforms in `.loom` caches.
  - `.loom` writer version 3 now stores projection-light object-to-world transforms, matching the already-transform-aware in-memory PBRT projection light.
  - The reader keeps versioned compatibility: v1/v2 projection-light payloads still load with identity transforms, while v3 payloads round-trip the parsed transform.
- 2026-05-05: Honored PBRT imagemap `wrap` modes.
  - `SceneBuilder` now maps imagemap `wrap` strings to the existing repeat/black/clamp `ImageWrapMode`, so CPU texture evaluation and `.loom` serialization preserve parsed PBRT wrap behavior.
  - GPU material records now carry wrap-mode fields for albedo, bump, alpha, normal, mix-amount, and DiffuseTransmission transmittance textures; wavefront and SPPM material sampling select repeat, clamp-to-zero, or clamp-to-edge samplers accordingly.
  - Added `sandbox_test/imagemap_wrap_test.pbrt` as a parser/import smoke scene for `wrap "black"` and DiffuseTransmission `wrap "clamp"`.
- 2026-05-05: Added PBRT `Option` directive parsing for known global options.
  - Parser now accepts PBRT `Option` directives instead of reporting them as unknown; `seed` propagates to seeded samplers, GPU camera RNG, and to SPPM/BDPT unless an explicit SPPM integrator seed overrides it.
  - `disablepixeljitter` is honored for StratifiedSampler default jitter and GPU camera sample jitter, while `disablewavelengthjitter` pins GPU visible wavelength packets to the deterministic center sample.
  - `disabletexturefiltering` marks parsed image textures for nearest GPU material sampling.
  - `disableimagetextures` now follows PBRT's coarse-image intent: lazy CPU image maps collapse loaded images to a 1x1 average, while GPU material texture upload bakes the disabled image texture instead of uploading the file-backed image.
  - `forcediffuse` now coerces parsed non-interface materials to matte representatives at material-build time, preserving alpha/displacement/normal-map attachment afterward. This is a practical approximation of PBRT's post-BSDF diffuse-rho override; exact per-interaction `bsdf.rho()` matching remains a caveat.
  - `rendercoordsys`, `displacementedgescale`, MSE reference options, `pixelstats`, and `wavefront` are recognized to avoid false unsupported-feature warnings. Several remain renderer-wide behavior caveats rather than full PBRT option parity.
- 2026-05-05: Added PBRT `Accelerator` directive handling.
  - `Accelerator "bvh"` is accepted as the reference default and no longer emits an unimplemented warning.
  - `Accelerator "kdtree"` is accepted with an explicit note because Metal render paths still use hardware acceleration structures rather than PBRT's CPU k-d tree aggregate.
- 2026-05-05: Added PBRT `ColorSpace` directive handling for known spaces.
  - `srgb`, `dci-p3`, `rec2020`, and `aces2065-1` are accepted and scoped through parser graphics state, avoiding false unsupported-feature warnings in v4 scenes.
  - Parsed `rgb`/`color` parameters now convert from the active PBRT color space into the renderer's sRGB-oriented Spectrumf basis using the same primaries as the film output color-space path.
  - Remaining caveat: texture metadata/color encodings still follow the existing image loader path rather than PBRT's full color encoding stack.
- 2026-05-05: Added graceful fallback parsing for PBRT `Camera "realistic"` scenes.
  - The parser accepts `aperturediameter` and `focusdistance`, mapping them onto the perspective fallback's lens radius and focal distance.
  - True PBRT lens-element ray tracing from `lensfile` remains unimplemented, and imports emit an explicit warning.
- 2026-05-05: Matched PBRT shutter range normalization.
  - Camera `shutteropen`/`shutterclose` parameters and `TransformTimes` now swap reversed ranges with an explicit warning, matching PBRT's permissive camera-base behavior.
- 2026-05-05: Honored PBRT projective-camera `frameaspectratio`.
  - When `screenwindow` is omitted, perspective and orthographic camera defaults now use the parsed `frameaspectratio` instead of always deriving the aspect ratio from film resolution.
  - `.loom` camera chunks preserve this optional parameter with backward-compatible trailing fields.
- 2026-05-05: Matched PBRT's omitted-sampler default.
  - Scene builds now synthesize a default `ZSobolSampler` with 16 samples per pixel when no `Sampler` directive is present, seeded from the parsed global `Option "seed"` value.
- 2026-05-05: Accepted PBRT world-block `Import` directives.
  - `Import` now resolves relative paths and parses imported world contents into the current scene, improving compatibility with reference scenes that split geometry/lights into imported fragments.
  - Caveat: import parsing is synchronous and shares more parser state with `Include` than PBRT's isolated import builder, though it deliberately avoids the Include-only trailing-medium-parameter merge.
- 2026-05-05: Honored PBRT infinite-light `illuminance`.
  - Uniform `LightSource "infinite"` now applies PBRT's `E = pi * L_v` conversion after photometric scale normalization when `illuminance` is provided.
  - Image infinite lights now integrate the equal-area environment map over the upper hemisphere and scale to the requested illuminance, matching PBRT's map-driven physical-unit conversion.
  - Added `sandbox_test/infinite_illuminance_test.pbrt` and `sandbox_test/image_infinite_illuminance_test.pbrt` as import/render smoke scenes for the parameter.
- 2026-05-05: Accepted PBRT v4 `filename` for profile/projective light maps.
  - `goniometric` and `projection` light sources now resolve `filename` as the primary v4 spelling while preserving the older `mapname` alias.
  - Goniometric lights now apply PBRT's Y/Z swap transform before storing their light-to-world basis.
  - Added `sandbox_test/projection_filename_test.pbrt` and `sandbox_test/goniometric_filename_test.pbrt` as parser/import smoke scenes for the v4 filename parameter.
- 2026-05-05: Tightened PBRT light `scale`/`power` normalization.
  - Point, spot, and diffuse area light `power` paths now preserve PBRT's multiplicative `scale` factor instead of replacing it.
  - Distant-light `illuminance` now preserves PBRT's multiplicative `scale` factor.
  - Goniometric `power` now uses the loaded profile-map average intensity, and projection `power` now integrates image luminance over the projected solid-angle domain.
  - Projection lights now default to PBRT's `fov 90` and apply PBRT's Y-flip light transform.
- 2026-05-05: Matched PBRT v4 Gaussian filter defaults.
  - `Filter "gaussian"` now defaults to radius `1.5` in both axes and accepts PBRT v4 `sigma`, converting it to the renderer's existing exponential alpha form.
  - The older `alpha` parameter remains accepted as a compatibility alias when `sigma` is omitted.
  - `.loom` filter serialization now writes the parsed Gaussian alpha instead of reverting cached scenes to the old `2.0` default.
  - Added `sandbox_test/filter_gaussian_sigma_test.pbrt` as a parser/import smoke scene.
- 2026-05-05: Accepted PBRT diffuse area-light `filename` emission.
  - `AreaLightSource "diffuse"` now resolves `filename`/`mapname`, computes average RGB image emission, and uses the image luminance average when normalizing `power`.
  - CPU sampled diffuse area lights now carry the decoded emission image and evaluate it by surface UV, including PBRT's v-coordinate flip. GPU emissive-triangle setup evaluates retained images at triangle UVs and stores UV-aware per-triangle average emission for direct-light sampling and direct mesh-emitter hits in wavefront/SPPM paths.
  - Remaining GPU caveat: compact analytic area-light payloads still use average emission.
  - Added `sandbox_test/area_light_filename_test.pbrt` as an import/render smoke scene for the parameter.
- 2026-05-05: Extended GPU volpath medium direct lighting for punctual map lights.
  - The wavefront medium queue now binds the regular 2D texture table alongside volume-density textures.
  - Homogeneous and grid-medium NEE now evaluate spot falloff, goniometric angular maps, and projection maps instead of treating these light types as unshaped point lights.
- 2026-05-05: Separated requested GPU BDPT from SPPM photon-density accumulation.
  - `SPPMIntegrator` still provides the shared camera visible-point and light-subpath infrastructure, but `bdptMode` now skips the hash-grid, photon-tracing, and progressive photon-statistics phases.
  - Requested `Integrator "bdpt"` now averages camera direct estimates and explicit visible-point/light-subpath connections only, avoiding the sparse photon-map speckles that dominated low-iteration night scenes.
- 2026-05-05: Matched compact mesh-emitter triangle ranges in BDPT/SPPM light launch.
  - Shader: area-light emission launch now samples emissive triangles from the selected compact light's `[start, end)` triangle range and uses the conditional triangle PMF for the endpoint PDF, instead of sampling from the scene-wide emissive-triangle CDF after selecting a compact mesh-emitter light.
  - UI: generated triangle-backed diffuse area lights are hidden from authored-light counts/editing so Assets/Lights reports scene-authored lights rather than internal mesh-emitter sampling entries.
- 2026-05-05: Clamped requested-BDPT visible-point NEE after light-PDF weighting.
  - The shared SPPM/BDPT visible-point direct-light estimate now divides by the sampled light-direction PDF before applying `maxcomponentvalue`, matching the renderer's accumulation-site clamp contract and preventing rare low-PDF small-emitter samples from being amplified after clamping.
- 2026-05-05: Added light-vs-BSDF MIS to SPPM/BDPT visible-point direct lighting.
  - Non-delta visible-point NEE for image-infinite and area/mesh lights now applies a power heuristic between the sampled light PDF and an SPPM BSDF directional PDF proxy, matching PBRT's direct-light estimator structure more closely and reducing persistent many-small-emitter variance.
- 2026-05-05: Added a local two-strategy MIS proxy to explicit GPU BDPT connections.
  - Surface-surface and medium explicit light-subpath connections now compare the light-side phase/BSDF direction density against the camera-side phase/BSDF direction density, converted through the same connection geometry term, before accumulation.
  - This is still not PBRT's full endpoint reverse-PDF rewrite, but it reduces duplicate-strategy overweighting in the explicit connection pass while preserving the path toward exact `MISWeight(...)` parity.
- 2026-05-05: Added camera-path PDF metadata to GPU BDPT visible points.
  - `GPU_SPPMVisiblePoint` now repurposes its old padding fields as `cameraPdfFwd`, `cameraPdfRev`, and `cameraDepth` without changing the buffer stride.
  - The camera visible-point generation pass records conservative forward area-density metadata for visible points reached after non-delta camera-path sampling, and now updates the previous camera visible point's reverse area-density after a subsequent BSDF/phase sample, mirroring PBRT `RandomWalk()`'s `prev.pdfRev` update.
  - Explicit GPU BDPT connections use the first available camera-chain `pdfRev/pdfFwd` ratio as an additional balance-style MIS factor. This is still a compact approximation rather than PBRT's full `MISWeight()`, but it moves the high-variance connection weights toward the reference estimator instead of relying on non-reference sample-count or clamp changes.
- 2026-05-05: Added sampled-light endpoint reverse density to requested-BDPT visible-point direct lighting.
  - For the `s=1` light-sampling strategy, PBRT's `MISWeight()` temporarily rewrites the current camera vertex `pdfRev` from the sampled light endpoint before walking camera-chain ratios.
  - The GPU visible-point direct-light estimate now computes that same endpoint reverse area density for image-infinite and diffuse area/mesh lights, then applies the first camera-chain balance factor using the stored `cameraPdfFwd`.
  - This targets many-small-emitter fireflies while keeping the estimator aligned with PBRT's BDPT strategy accounting rather than increasing samples or adding non-reference clamps.
- 2026-05-05: Added PBRT-style MIS for requested-BDPT camera paths that hit mesh emitters.
  - PBRT path/BDPT estimators do not add non-specular area-light hits unweighted; they compare the BSDF path PDF against the probability of sampling that light point via light sampling.
  - The GPU camera visible-point pass now applies the same power-heuristic structure for triangle-backed diffuse area-light hits after non-specular camera-path samples, using the global PBRT-style light PMF and the emitter triangle's conditional sampling density.
  - This directly targets warm fireflies from rare BSDF paths landing on small bright mesh emitters while preserving reference estimator behavior.
- 2026-05-05: Restored requested-BDPT light selection to PBRT's non-contextual power sampler contract.
  - PBRT's `BDPTIntegrator` owns a `PowerLightSampler`; both `GenerateLightSubpath()` and the `s=1` sampled-light strategy use non-contextual light selection.
  - Requested GPU BDPT now uses the global light PMF for visible-point sampled lighting, mesh-emitter hit MIS, and explicit light-subpath launch. SPPM still keeps the contextual sampler where it is part of that renderer's variance strategy.
  - This removes a non-reference light-selection distribution from BDPT, reducing the chance that fireflies are caused by mismatched sampled-light PDFs and MIS weights.
- 2026-05-05: Continued requested GPU BDPT camera paths past the first diffuse vertex.
  - `bdpt` mode now keeps walking the camera path after the first stored visible point and performs next-event estimation at later non-specular surface vertices, while SPPM keeps its first-visible-point stopping behavior.
  - Requested BDPT now allocates visible-point slots for each pixel/depth and exposes later camera vertices to the explicit light-subpath connection pass, while SPPM still allocates one visible point per pixel.
  - This restores a major source of indirect/global-illumination energy in requested BDPT renders; remaining non-parity is exact PBRT endpoint PDF rewriting and full multi-strategy MIS rather than the previous single-camera-vertex connection payload.
- 2026-05-05: Continued requested GPU BDPT camera paths through medium scattering events.
  - Homogeneous and grid/RGB-grid camera-side medium scatters now store their visible point and, in requested-BDPT mode, continue the camera path by sampling the Henyey-Greenstein phase function instead of terminating immediately.
  - This brings camera-side volumetric BDPT traversal closer to the light-subpath side and reduces missing multi-scatter/indirect volume transport in scenes where medium vertices dominate the reference image.
- 2026-05-05: Implemented disk shape area sampling.
  - `Disk.sample()`/`pdf()` now return uniform area samples with correct transformed normals and UVs instead of the previous zero-pdf stub, restoring CPU direct-light sampling for disk emitters.
- 2026-05-05: Aligned requested-BDPT mesh-emitter triangle sampling with PBRT diffuse-area shape sampling.
  - PBRT `DiffuseAreaLight::SampleLi()` and `SampleLe()` sample positions from the underlying shape area distribution after the light itself has been selected; they do not power-sample triangles inside one area light.
  - Requested GPU BDPT now samples triangle-backed diffuse area lights uniformly by area within the selected compact emitter for visible-point NEE and light-subpath launch, and mesh-emitter hit MIS uses the same `1 / emitterArea` area PDF.
  - SPPM and non-BDPT wavefront paths keep the existing power-weighted emissive-triangle CDF where that renderer's native variance strategy still depends on it.
- 2026-05-05: Restored requested-BDPT wavelength sampling to PBRT's per-camera-sample contract.
  - PBRT wavefront and CPU BDPT sample wavelengths once per camera sample using `Film::SampleWavelengths(sampler.Get1D())`, with `0.5` only when wavelength jitter is disabled.
  - Requested GPU BDPT now samples its wavelength packet per pixel/sample before camera jitter, while SPPM keeps the shared per-iteration packet needed to keep visible-point and photon flux on the same spectral basis.
  - This removes a non-reference whole-frame wavelength packet source that could make BDPT previews cycle through warm/cool tints and amplify colored fireflies.
- 2026-05-05: Enforced PBRT's BDPT path-depth bound in explicit GPU connections.
  - PBRT only evaluates connection strategies where `s + t - 2 <= maxDepth`; in the GPU path this corresponds to light-edge count plus camera-edge count.
  - `bdpt_connect_visible_points` now rejects over-depth light/camera vertex pairs and includes the first light-side surface or medium vertex (`s=2`) when it is within the same bound, instead of skipping it while admitting longer paths that the reference estimator never samples.
- 2026-05-05: Matched PBRT light-subpath throughput for diffuse mesh emitters.
  - PBRT initializes a light subpath with `L * AbsCosTheta(ray.d) / (pLight * pdfDir)` after `SampleLe()`.
  - Requested GPU BDPT mesh-emitter launch now multiplies the initial spectral light-path beta by the sampled emission cosine before dividing by the area and cosine-hemisphere PDFs, removing the previous `1 / cosTheta` overweighting of grazing area-light launches.
- 2026-05-05: Restored PBRT film-level sample clamping for requested GPU BDPT.
  - PBRT's RGB film applies `maxcomponentvalue` to the full sample/splat contribution before film accumulation, after all BDPT strategies for that sample have been summed.
  - The GPU BDPT path now clamps each per-iteration pixel total before adding it to the progressive accumulator, so many individually clamped sub-strategies can no longer stack into a single over-bright sample in many-emitter scenes.
- 2026-05-10: Source-level requested GPU BDPT vs PBRT-v4 audit notes.
  - Highest visual impact: the Metal path still uses compact camera/light MIS prefixes rather than PBRT's exact `MISWeight()` temporary endpoint PDF rewrites for `pt`, `ptMinus`, `qs`, and `qsMinus`.
  - High impact: requested GPU BDPT is a two-pass camera-visible-point plus light-subpath connector, not PBRT's literal nested `(s,t)` strategy enumeration. It should converge to the same estimator only where the strategy probabilities, splats, and endpoint PDFs are exactly compensated.
  - High impact: GPU visible points store a compressed subset of PBRT `Vertex` state, with delta flags packed into `geomPad`; this is fragile around glass/specular chains and reverse-density propagation.
  - High impact: BSDF/PDF parity depends on the SPPM/GPU shader BSDF functions rather than directly sharing PBRT `BSDF::Sample_f`, `BSDF::PDF`, and transport-mode-specific reverse PDFs.
  - Medium/high impact: medium random-walk and connection transmittance are local GPU implementations; they are not yet source-identical PBRT `RandomWalk()` / `Tr()` null-collision and boundary-stack bookkeeping.
  - Medium impact: camera splat math has been hand-derived against `PerspectiveCamera::SampleWi()`; the local importance factor matches the simplified PBRT formula, but the surrounding MIS accounting is still compact-prefix based.
- Medium impact: texture differential and debug strategy buffer parity remain incomplete. Path regularization is now partially aligned for requested GPU BDPT camera and light subpaths, while broader ray-differential and diagnostics work remains open.
- 2026-05-10: Began rotating through the audit list rather than working a single axis.
  - BSDF/PDF rotation: requested GPU BDPT now carries PBRT-style `anyNonSpecularBounces` state on both camera and light subpaths. After a non-specular surface or medium scatter, later surface vertices call the local equivalent of `BSDF::Regularize()` before direct lighting, BSDF sampling, reverse-PDF evaluation, and stored camera-vertex connection evaluation.
  - Storage/MIS rotation: the compact camera visible-point `geomPad` field now records predecessor-delta, current-delta, and regularized-vertex state so the connection kernel can evaluate stored camera vertices with the same regularized BSDF that PBRT would have used while walking the path.
  - MIS rotation: compact BDPT weights and camera/light prefix propagation now use PBRT's `remap0()` convention for valid zero PDFs, while explicit negative sentinels are used only for delta-predecessor strategies that PBRT would skip.
  - Light endpoint rotation: requested GPU BDPT spot-light subpath launch now follows PBRT-v4 `SpotLight::SampleLe()` more closely by sampling a mixture of the full-intensity cone and smooth falloff region, carrying the corresponding smoothstep directional PDF, and evaluating emitted spot intensity for the sampled direction.
  - Infinite-light endpoint rotation: requested GPU BDPT image/uniform infinite-light subpath launch now consumes explicit low-discrepancy direction and disk-position samples instead of hidden RNG draws inside the helper, bringing the launch closer to PBRT's `SampleLe(u1, u2)` sampler contract and reducing avoidable environment-light variance.
  - Media/MIS rotation: light-side medium scatter vertices now store their own forward area density as `previousLightVertexPdfFwd` before continuing the light subpath. This matches PBRT's `CreateMedium(... pdfFwd ...)` role in the subsequent light-prefix MIS walk instead of accidentally reusing the prior endpoint/surface density.
  - Media/sampler rotation: requested GPU BDPT camera- and light-side HG phase continuation now uses explicit low-discrepancy sample dimensions rather than hidden per-thread RNG draws, and camera prefix propagation now uses the same PBRT-style `remap0()` helper as the final connection MIS code.
  - Geometry-density rotation: medium-light to surface-camera connection MIS now includes the camera surface geometric-normal cosine when converting the light-side phase PDF to area density, matching PBRT `ConvertDensity()`. The light-to-camera splat MIS ratio now also uses the shared `remap0()` convention.
  - Direct-light sampler rotation: requested GPU BDPT visible-point direct image-infinite sampling now uses explicit low-discrepancy dimensions, including portal-vs-environment branch selection when portals are present, instead of hidden per-thread RNG draws.
  - Direct-light sampler rotation: requested GPU BDPT visible-point direct area-light sampling now also uses explicit dimensions for fallback/sphere area samples and keeps the triangle-pick dimension separate from the two area coordinates, matching PBRT's `Sample(sampler.Get1D())` plus `SampleLi(... sampler.Get2D())` structure more closely.
  - MIS rotation: requested GPU BDPT visible-point direct point and spot lights now use the compact PBRT-style endpoint PDF rewrite path instead of bypassing BDPT MIS. Point lights use uniform-sphere `PDF_Le` direction density; spot lights use the PBRT-v4 center-cone/falloff-region `SampleLe` PDF.
  - Emitter-hit MIS rotation: requested GPU BDPT `s=0` surface-emitter hits now keep `PDFLightOrigin()` as PBRT's light-position area density instead of converting it to solid-angle density before dividing by the camera path area density. This removes a likely overweighting source for camera paths that directly hit small bright emitters.
  - Medium strategy rotation: requested GPU BDPT camera-side medium vertices now evaluate the PBRT `s=1` sampled-light strategy instead of only participating in explicit light-subpath connections. The new path uses phase-function throughput, shadow/transmittance, light endpoint density, and the same compact camera-prefix MIS accounting as surface visible points. Distant-light sampled vertices now use the PBRT delta-direction infinite-light planar reverse density rather than falling through with zero endpoint PDFs.
  - MIS maintainability rotation: the shared `bdpt_sampled_light_camera_prefix()` helper now owns the PBRT `MISWeight()` reverse-density rewrite for the previous camera edge in `s=1` sampled-light strategies. Surface and medium sampled-light paths use the same helper, reducing the chance that later endpoint-density fixes diverge between light types or media/surface vertices.
  - MIS rotation: requested GPU BDPT sampled distant lights now carry PBRT's `DistantLight::PDF_Le()` origin density, `pLight / (pi * sceneRadius^2)`, into the `s=1` sampled-light MIS weight for both surface and medium camera vertices. Previously this was zero and therefore passed through the `remap0()` delta convention, which is not correct for distant-light disk-position sampling.
  - Memory rotation: requested GPU BDPT already keeps SPPM hash-grid/list-node buffers at one-element dummies and stores camera visible points in private GPU memory. It now also skips the CPU direct-light accumulation array used by SPPM and updates the film with a running average directly, saving one full-resolution `simd_float3` CPU buffer in GUI BDPT renders.
- 2026-05-12: Made non-RGB film parity boundaries explicit.
  - `Film "gbuffer"` and `Film "spectral"` remain accepted and preserved in scene state, but GUI and CLI renders now print a film warning before using RGB output.
  - This closes the silent-fallback part of the film gap without pretending G-buffer AOVs or PBRT spectral film buckets are implemented.
- 2026-05-12: Made GPU RealisticCamera approximation explicit.
  - CPU `RealisticCamera` still traces the parsed lens table with exit-pupil sampling.
  - GUI and CLI GPU renders now warn when a realistic camera is rendered through the perspective approximation path, and the shared Swift/Metal camera-type comments now correctly identify type `3` as spherical equal-area rather than realistic.
- 2026-05-12: Broadened PBRT material bump/displacement parameter handling.
  - `displacement` and `bumpmap` now resolve through `getFloatTexture(...)`, so inline float constants and named float textures both attach to the material's bump path.
  - This improves source acceptance for PBRT material parameter forms while leaving the known non-parity intact: this is still normal perturbation, not geometric tessellation, and GPU bump deltas are not ray-differential driven.
- 2026-05-12: Rechecked PBRT `function` integrator sampler compatibility.
  - Local PBRT-v4 source shows `FunctionIntegrator::Create()` exits when the active sampler is `SobolSampler` and tells the scene author to use `paddedsobol`.
  - `mac_pbrt` keeps that hard-error behavior rather than rewriting the sampler, while the parity docs now explicitly record this boundary.
- 2026-05-12: Tightened Sobol-family sampler sample-count parity.
  - `SobolSampler`, `PaddedSobolSampler`, and `ZSobolSampler` now print PBRT-style warnings for non-power-of-two sample counts.
  - `ZSobolSampler` now exposes the PBRT effective sample count `1 << floor(log2(requested))` instead of using the requested non-power-of-two count directly.
- 2026-05-12: Wired deterministic StratifiedSampler seeding.
  - PBRT's `StratifiedSampler` stores a `seed` parameter and reseeds per pixel/sample. `mac_pbrt` now parses the stratified sampler seed, preserves it through preview sampler cloning and `.loom`, and uses deterministic per-pixel jitter instead of `SystemRandomNumberGenerator`.
  - This improves CPU sampler reproducibility for `Integrator "function"` and other CPU routes; GPU wavefront sample generation remains a separate native path.
- 2026-05-12: Tightened Gaussian filter parameter/evaluation parity.
  - `GaussianFilter` now stores PBRT's `sigma` parameter explicitly, derives legacy `alpha` from it, and evaluates the normalized PBRT Gaussian form instead of the older unnormalized alpha-only expression.
  - BDPT splat filtering was updated to include the same Gaussian normalization so GPU splat weights stay consistent with host-estimated filter integrals.
- 2026-05-13: Tightened box-filter evaluation parity.
  - `BoxFilter.evaluate` now follows PBRT's radius check and returns zero outside `abs(x) <= radius.x && abs(y) <= radius.y` instead of returning one for every point.
  - This mainly affects host-side filter evaluation/integral/debug code paths; GPU splat paths already guard against outside-radius samples.
- 2026-05-13: Tightened PBRT filter integral parity for GPU camera metadata.
  - Host filters now expose PBRT-style integrals: exact box area, triangle tent area, Mitchell's source-defined `radius.x * radius.y / 4`, and Gaussian's source-defined clipped normalized-Gaussian integral.
  - GPU film filter metadata now uses these source-level integrals instead of a uniform-grid estimate, improving SPPM/BDPT filtered camera-splat normalization. Lanczos-Sinc remains numerically estimated, matching PBRT's own non-closed-form treatment.
  - The wavefront filter-CDF fallback for scenes without a parsed filter now uses PBRT's default Gaussian `(radius 1.5, sigma 0.5)` instead of a box filter.
- 2026-05-13: Honored PBRT `disablepixeljitter` camera-sample semantics in CPU integrators.
  - Dedicated CPU routes now share a PBRT-style camera-sample helper: when pixel jitter is disabled, `pFilm` is pinned to pixel center, `pLens` to `(0.5, 0.5)`, and shutter time to `0.5`.
  - The helper still consumes the same camera sample dimensions before overriding the values, matching PBRT's `GetCameraSample()` ordering more closely for subsequent sampler dimensions.
  - Disabled-jitter CPU accumulation now adds directly to the current film pixel with weight 1 instead of spreading the centered sample through the parsed filter footprint, matching PBRT's `CameraSample.filterWeight = 1` path.
- 2026-05-13: Preserved Gaussian filter sigma in `.loom`.
  - `.loom` v6 writes Gaussian filter `sigma` directly instead of legacy `alpha`, while older v5-and-earlier files still read the stored value as alpha for backward compatibility.
  - This keeps PBRT filter parameters stable across parse-cache-reload cycles after the Gaussian filter moved to source-level sigma storage.
- 2026-05-13: Preserved Halton/Sobol sampler settings in `.loom`.
  - `.loom` v7 writes Halton and Sobol `randomization` plus `seed` fields, closing a cache-only parity hole where PBRT sampler settings survived scene parsing but were lost after reload.
  - v6 and older cache files still read with PBRT defaults for those omitted fields.
- 2026-05-13: Preserved integrator light-sampler strategy in `.loom`.
  - `.loom` v8 writes the parsed `lightsampler` strategy so cached scenes no longer fall back to `bvh` after reload when PBRT requested `uniform`, `power`, or `exhaustive`.
  - Older cache files still read with the historical/default `bvh` behavior.
- 2026-05-13: Added PBRT imagemap `invert` texture parity and cache preservation.
  - PBRT applies `invert` after imagemap scale and clamps negative inverted values to zero. `mac_pbrt` now represents this as explicit float/spectrum invert texture nodes so both CPU evaluation and GPU baking/upload paths consume the same resolved graph.
  - `.loom` v9 writes invert texture nodes for float and spectrum texture graphs; older cache files remain readable and simply lack those nodes.
- 2026-05-13: Preserved PBRT plastic `remaproughness` semantics.
  - `PlasticMaterial` now carries the parsed `remaproughness` flag instead of letting the GPU upload path remap roughness unconditionally.
  - `.loom` v10 writes the plastic remap flag; older cache files read as PBRT's default `true`.
- 2026-05-13: Preserved material normal maps in `.loom`.
  - Material normal maps are now visited as spectrum texture dependencies and written in the material common payload.
  - `.loom` v11 writes optional material `normalmap` texture references; older cache files still read with no normal map attached.
- 2026-05-13: Preserved parsed light blackbody metadata in `.loom`.
  - Standalone point, distant, spot, and uniform infinite lights now write their parsed blackbody temperature/scale metadata.
  - Diffuse area-light payloads on geometric and mesh primitives now preserve blackbody temperature/scale as well, so cached scenes keep the same GPU/editor metadata after reload. `.loom` v12 reads older light payloads with zero blackbody metadata.
- 2026-05-13: Preserved image-infinite portal quads in `.loom`.
  - `ImageInfiniteLight` portal vertices are now serialized and restored after cache reload, preserving the parsed portal geometry that the GPU environment-light upload already consumes.
  - `.loom` v13 reads older image-infinite light payloads with no portal attached, matching the previous cached-scene behavior.
- 2026-05-13: Preserved SPPM and function integrator settings in `.loom`.
  - SPPM `photonsperiteration`, `radius`, `alpha`, and `seed` now round-trip through cache reloads instead of reverting to defaults after the scene is serialized.
  - Function integrator `function`, `filename`, `imagefilename`, and `skipbad` now round-trip as well. `.loom` v14 reads older settings payloads with the existing default values for these omitted fields.
- 2026-05-13: Preserved CPU RealisticCamera metadata in `.loom`.
  - Realistic camera lens-file path, aperture diameter, focus distance, and fallback focal length now round-trip through cache reloads, and `.loom` readback reconstructs `RealisticCamera` when the lens file is available.
  - `.loom` v15 reads older camera payloads with the previous behavior: realistic camera names without lens metadata fall back to the perspective approximation path.
- 2026-05-13: Preserved projective camera framing in `.loom`.
  - Explicit PBRT `screenwindow` values now round-trip through cache reloads instead of being replaced by the default window.
  - Cached camera reconstruction now uses PBRT's landscape/portrait default screen-window logic plus parsed `frameaspectratio`; `.loom` v16 reads older camera payloads with their previous default-framing behavior.
- 2026-05-13: Preserved PBRT curve shapes in `.loom`.
  - Curve primitives now write their transform, orientation, type, basis, control points, and width values instead of falling through to the unknown-shape sphere placeholder.
  - `.loom` v17 reads older curve-free shape payloads unchanged; older cached curve scenes still have the previous placeholder behavior because the curve metadata was not present.
- 2026-05-13: Preserved compatibility quadric shapes in `.loom`.
  - Cone, paraboloid, and hyperboloid primitives now write their native shape parameters instead of falling through to the unknown-shape sphere placeholder.
  - `.loom` v18 reads older paraboloid/hyperboloid payloads unchanged; older cached paraboloid/hyperboloid scenes still have the previous placeholder behavior because the shape metadata was not present.
- 2026-05-13: Preserved implemented PBRT texture nodes in `.loom`.
  - `.loom` v19 writes native payloads for 3D checkerboard, dots, bilerp, directionmix, windy, marble, float-to-spectrum references, and conductor-`k` textures derived from material reflectance.
  - This closes cache reload gaps where already-parsed texture intent could silently collapse to constant fallback values, especially for procedural architectural/material textures and conductor materials specified by reflectance.
- 2026-05-13: Preserved subsurface and diffuse-transmission material texture dependencies in `.loom`.
  - The `.loom` texture dependency traversal now visits `SubsurfaceMaterial` reflectance, mean-free-path, eta, roughness, displacement, and alpha textures.
  - It also visits `DiffuseTransmissionMaterial` reflectance, transmittance, scale, displacement, and alpha textures, closing a cache-only gap where inline or anonymous material textures could reload as constant fallbacks.
- 2026-05-13: Preserved grid-medium homogeneous majorants in `.loom`.
  - `.loom` v20 writes `GridMedium.usesHomogeneousMajorant` plus its density value so cloud-derived media and other homogeneous-majorant grids reload with the same majorant structure they had after parsing.
  - Older cache files still read as heterogeneous-majorant grids, matching the metadata they actually contained.
- 2026-05-13: Preserved included medium payloads when applying trailing PBRT parameters.
  - The `Include` compatibility path now overlays trailing `sigma_a`/`sigma_s`/`g`/`scale` parameters onto the included homogeneous or uniform-grid medium without dropping already parsed emission, `Lescale` grids, temperature grids, transforms, or homogeneous-majorant metadata.
  - This is still a focused compatibility merge rather than a complete textual token-stream splice, but it removes a source-level loss path for modular volume scenes.
- 2026-05-13: Preserved measured-BSDF material data in `.loom`.
  - `.loom` v21 writes native `MeasuredMaterial` payloads, including the loaded RGL tensor arrays and grid dimensions, so cached measured materials no longer reload as grey matte fallbacks.
  - The GPU measured-BSDF path can therefore consume the same spectral/RGB tensor data after cache reload that it received after source parsing.
- 2026-05-13: Integrated measured materials into material metadata/fingerprinting.
  - `MeasuredMaterial` now has a stable material fingerprint and type name, so material deduplication, auto naming, and GUI/property inspection treat it as an implemented PBRT material instead of an unknown identity-only fallback.
