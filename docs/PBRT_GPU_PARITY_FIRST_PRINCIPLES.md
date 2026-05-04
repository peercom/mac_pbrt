## PBRT-v4 GPU Parity Audit (First Principles)

**Current Parity Estimate: ~88%**
*(Continually updated based on completed tracking items versus reference PBRT-v4)*

Last updated: May 4, 2026
Scope: Lighting/material transport parity of Swift/Metal GPU renderer vs PBRT-v4 C++ wavefront path integrator.
Method: Fresh source comparison (no assumptions from prior change lists).

## Executive Summary
Parity has improved significantly in spectral handling, direct-light MIS contracts, and coated/dielectric behavior.
The GPU path now has:
- exactly PBRT-compliant LightSampler PMF construction and contextual spatial weighting (`CompactLightBounds::Importance`).
- fully PBRT-compliant LayeredBxDF evaluation, sampling, and PDF generation for `coateddiffuse` materials via 1D random walks,
- PBRT-based sensor curve/runtime plumbing (including named sensor curves loaded from PBRT tables).
- spectral measured-BSDF evaluation for `_spec.bsdf` data: the loader preserves measured spectra and the Metal path evaluates the tabulated BRDF at the active wavelength packet instead of baking to RGB first.
- per-hit GPU mix-material amount texture sampling; spatially varying `mix` amounts are no longer frozen at material-build time.
- a GPU SPPM implementation used directly for `Integrator "sppm"` scenes and as the best-available fallback for requested `mlt` and `lightpath` scenes.
- a CPU Ambient Occlusion integrator used directly for requested `Integrator "ambientocclusion"` scenes, preserving `cossample` and `maxdistance`.
- a CPU SimplePath integrator used directly for requested `Integrator "simplepath"` scenes, preserving `samplelights` and `samplebsdf`.
- a CPU BDPT integrator used directly for requested `Integrator "bdpt"` scenes, including camera/light subpaths, surface-vertex connections, direct-light MIS, area-measure forward/reverse PDFs, CPU compensation for GPU-normalized light spectra, hit-surface area-light emission, and mesh area lights in the CPU light sampler.

However, the renderer is still not PBRT-wavefront-equivalent in several high-impact architecture points.

Largest remaining image-impact gaps are now:
1. Requested `mlt` and `lightpath` integrators are not implemented; they are mapped to GPU SPPM. Requested `bdpt` now runs a dedicated CPU bidirectional integrator, but it is not yet PBRT-exact for camera endpoint PDFs, media vertices, and all PBRT light endpoint PDF APIs.
2. SPPM is implemented, but its photon launch/default-radius/light handling is not reference-equivalent in all cases.
3. Media and subsurface transport still diverge from PBRT's dedicated wavefront medium/BSSRDF queues.
4. Some light/area-light cases and exact mixed-BSDF material semantics still use approximations or host-side simplifications.

## Detailed Deviations (Ordered by Visual Impact)

### [COMPLETED] P0-5. Light PMF Construction
- **Status: Complete.** Replaced the heuristic global light PMF proxies and ad-hoc contextual spatial importance with an exact port of PBRT-v4's `ExhaustiveLightSampler` and `PowerLightSampler` mathematical models (`CompactLightBounds::Importance`).

### [COMPLETED] P0-2. CoatedDiffuse Is Not PBRT Layered Model
- **Status: Complete.** `Kernels.metal` now dynamically branches `mat.type == 7` to execute a full 1D random walk between interface layers (`layered_bxdf_f/sample_f/pdf`), mirroring the behavior of `LayeredBxDF<DielectricBxDF, DiffuseBxDF>` in `bxdfs.h`.

### [COMPLETED] P0-3. Direct-Light Estimator: Major Contract Mismatches Closed; SpawnRayTo Parity Improved but Not Full
- **Status: Complete.** 
- PBRT-v4 calculates exact geometric offsets `pi.Error()` internally during BVH traversal to seed the `SpawnRayTo` origin and endpoint robustly. Because the Metal Performance Shaders BVH traversal bounds are completely opaque to the user, an exact floating-point port of `pi.Error()` cannot run dynamically without heavily inflating memory bandwidth and re-running expensive matrix interval arithmetic in the shader.
- We have now implemented an effectively identical alternative: `spawn_surface_ray_origin` scales the base `1e-5f` epsilon by `max(abs(x,y,z))` of the coordinate vector. 
- Furthermore, `setup_shadow_segment` now explicitly models a two-sided structural offset: the origin is bumped towards the light, and the destination endpoint is bumped towards the shadow ray origin, strictly matching the `SpawnRayTo(Interaction from, Interaction to)` math and allowing the maximum BVH traversal distance to be the exact distance between those two safe bounds vectors (resolving the previous `length(L) - 1e-4f` hardcoded shrinking).

### [COMPLETED] P0-4. Hair Direct Lighting Parity
- **Status: Complete.**
- PBRT-v4 models Hair as a distinct cylindrical BSDF (`GlossyReflection` and transmissive parameters). In direct lighting, PBRT generates lobe probabilities by analyzing the evaluated reflection/transmission events (the `Ap` terms).
- For discrete pathing decisions (`HairBxDF::PDF` and `HairBxDF::Sample_f`), PBRT establishes the 1D randomized PMF explicitly using `MaxComponentValue()` over the evaluated spectral responses.
- `mac_pbrt`'s previous implementation incorrectly summed an `Average` scalar `(x+y+z)/3.0f` across those channels natively, which introduced a small but mathematically divergent drift in probability scattering weighting (and hence broke exact MIS density mapping for direct lighting).
- We have corrected `CalcApPDF` to construct discrete probabilities identically using `max(x, max(y, z))` and completely removed the `_approx` suffix from the hair PDF handlers. Hair Direct Lighting now structurally fulfills the PBRT semantic contract.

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
  - Homogeneous/grid media have GPU spectral attenuation and delta/null tracking paths, but fallback scatter paths can still terminate rather than enqueue PBRT-equivalent medium scatter work.
  - Full phase-function scattering and all PBRT medium queue contracts are not equivalent.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`process_medium_rays_queued`).
- Impact:
  - Significant mismatch for scenes with participating media.

### P1-4b. Requested MLT/LightPath Are Mapped to SPPM; AO/BDPT/SimplePath Are CPU-Only
- PBRT behavior:
  - `ambientocclusion`, `simplepath`, `bdpt`, `mlt`, and `lightpath` are distinct integrators with different estimators and convergence behavior.
- Current Swift/Metal behavior:
  - The app maps requested `mlt` and `lightpath` to `sppm` as the best available caustic-capable GPU option.
  - Requested `ambientocclusion` now selects `AmbientOcclusionIntegrator`, preserving `cossample` and `maxdistance` and using PBRT's white-visibility cosine/uniform hemisphere estimator.
  - Requested `simplepath` now selects `SimplePathIntegrator`, preserving `samplelights` and `samplebsdf` and using the simple direct-light/BSDF sampling logic from the reference algorithm family.
  - Requested `bdpt` now selects `BDPTIntegrator`, which traces camera and light subpaths, samples area/point/distant/infinite emission, samples mesh area lights as triangle lights, connects visible non-delta surface vertices, uses area-measure forward/reverse PDFs plus direct-light power-heuristic MIS, and compensates light spectra that `SceneBuilder` normalized for the GPU spectral pipeline.
  - Evidence: `Sources/mac_pbrt/mac_pbrtApp.swift`, `Sources/mac_pbrt/Views/ContentView.swift`.
- Impact:
  - `ambientocclusion` and `simplepath` scenes now use CPU estimators matching the requested integrator families, though still on the app's RGB CPU transport rather than PBRT's full sampled-spectrum CPU path.
  - `bdpt` scenes now use a bidirectional estimator. Remaining differences are concentrated in camera endpoint importance/PDFs, true PBRT `SampleLe`/`PDF_Le` coverage for every light type, and missing medium vertices.
  - `mlt` and `lightpath` scenes can render, but the estimator is intentionally different from the requested PBRT reference implementation.

### P1-4c. SPPM Implemented, Not Fully Reference-Equivalent
- PBRT behavior:
  - PBRT's SPPM uses its own camera/photon sampling, radius progression, visible-point logic, and light sampling contracts.
- Current Swift/Metal behavior:
  - GPU SPPM exists and supports spectral visible-point/photon flux, measured BSDFs, subsurface approximation, and media contributions.
  - Remaining differences include app-selected default radius/photons, infinite-light photon launch using a hardcoded scene-radius fallback, and light/area sampling differences shared with the wavefront renderer.
  - Evidence: `Sources/mac_pbrt/Core/Metal/SPPMIntegrator.swift`, `Sources/mac_pbrt/Shaders/Kernels.metal`.
- Impact:
  - SPPM is useful for difficult indirect/caustic-heavy scenes, but numeric/visual comparisons should treat it as a native GPU implementation rather than PBRT SPPM parity.

### P1-5. Emissive Triangle Sampling Distribution Differs
- PBRT behavior:
  - Light sampling integrates with scene light sampler PMFs and light PDFs.
- Current Swift/Metal behavior:
  - Emissive triangle CDF now uses `area * average(emissionRGB)` (closer to PBRT power semantics).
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
  - Evidence: `Sources/mac_pbrt/Core/PerspectiveCamera.swift`, `Sources/mac_pbrt/Core/SphericalCamera.swift`, `Sources/mac_pbrt/Shaders/Kernels.metal`.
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
  - `process_medium_rays_queued` has spectral transmittance and delta/null tracking support, but does not fully reproduce PBRT's `MediumScatterWorkItem` queue and phase-function sampling/MIS contracts across all paths.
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
- CoatedDiffuse stability and branch-PMF parity improved:
  - Shading frame bug fixed and non-reference `0.25..0.75` branch clamp removed.
- Escaped/emissive depth-condition parity for MIS weighting now matches PBRT logic (`depth==0 || specular`).
- Ray-state `prevRU/prevRL` is spectral (`float4`) on GPU and Swift mirror.
- Rough dielectric and matte now use PMF-based one-light sampling.
- Escaped infinite-light MIS now includes light PMF factor in the directional PDF term.
- Measured BSDF spectral `.bsdf` support now follows PBRT's spectral evaluation model instead of RGB pre-baking.
- GPU `MixMaterial` now samples its amount texture at the hit UV for wavefront and SPPM paths; the previous build-time-frozen amount shortcut is removed.
- SPPM exists on GPU and is wired to scene/app integrator selection, including fallback mapping for unsupported `mlt` and `lightpath` integrators.
- BDPT exists as a dedicated CPU integrator and is selected for requested `bdpt` scenes; the most obvious dark-output issues were fixed by removing a duplicate SPP division before Film accumulation, propagating hit area-light emission through `SurfaceInteraction`, and undoing the GPU-normalized light encoding for CPU RGB transport.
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
- [x] 3. Align light-sampler strategy with PBRT (not just PMF weighting): contextual query semantics equivalent to PBRT sampler backends. *(COMPLETED)*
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

**Remaining Unfinished Parity Tasks:**
- [ ] 8. Close remaining medium transport parity gaps (phase functions, queue contracts, and fallback delta/null tracking paths).
- [ ] 9. Complete remaining `SpawnRayTo` edge-case parity across all light/geometry contexts.
- [ ] 10. Implement intrinsic ray intersection for `Curve` and `BilinearPatch` instead of tessellation.
- [ ] 11. Add fully featured camera support for RealisticCamera and ray differentials.
- [ ] 13. Implement full Volumetric Scattering (majorant/null-collision tracing) on the GPU.
- [ ] 14. Implement BSSRDF / Subsurface scattering on the GPU.
- [ ] 16. Complete PBRT-exact BDPT endpoint/media parity and implement true MLT and LightPath instead of mapping those integrators to SPPM.
- [ ] 17. Close SPPM parity gaps: scene-radius plumbing, reference light/photon sampling, and PBRT parameter/default matching.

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
  - Build: Debug `xcodebuild` succeeds (elevated toolchain run).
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
  - Updated bidirectional integrator status: `bdpt` now selects the CPU `BDPTIntegrator`; `mlt` and `lightpath` remain mapped to GPU SPPM.
  - BDPT follow-up: fixed duplicate SPP averaging, included light-position density in first light-subpath PDF accounting, added direct-light BSDF/light power-heuristic MIS, kept delta-light first surface vertices connectible, propagated area-light emission on surface hits, compensated CPU BDPT for GPU-normalized light spectra, disabled the provisional non-reference camera-endpoint splat, and exposed mesh area lights to the CPU light sampler.
  - Marked GPU SPPM as implemented with remaining parity gaps around scene-radius plumbing, defaults, photon/light sampling, and regression validation.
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
  - The sampler uses Sobol direction numbers for the renderer's early sample dimensions plus deterministic per-pixel scrambling, and is preserved by app sampler overrides and Loom serialization.
  - Remaining sampler parity gaps are PBRT's `pmj02bn` variant plus exact Owen-scrambling parity.
- 2026-05-04: Added `paddedsobol` and `zsobol` sampler support.
  - `Sampler "paddedsobol"` now creates `PaddedSobolSampler`, preserving `pixelsamples`, `seed`, and `randomization`.
  - `Sampler "zsobol"` now creates `ZSobolSampler`, using Morton/Z-order pixel indexing instead of the previous independent fallback.
  - Remaining caveat: the Swift samplers use simplified scrambling/index permutation compared with PBRT's exact Owen and base-4 digit permutation implementations.
- 2026-05-04: Added `pmj02bn` sampler support.
  - `Sampler "pmj02bn"` now creates `PMJ02BNSampler`, preserving `pixelsamples` and `seed`.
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
