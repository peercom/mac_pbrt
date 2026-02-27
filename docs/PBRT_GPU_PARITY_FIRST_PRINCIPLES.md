# PBRT-v4 GPU Parity Audit (First Principles)

Last updated: February 27, 2026
Scope: Lighting/material transport parity of Swift/Metal GPU renderer vs PBRT-v4 C++ wavefront path integrator.
Method: Fresh source comparison (no assumptions from prior change lists).

## Reference Sources
- Swift/Metal:
  - `Sources/mac_pbrt/Shaders/Kernels.metal`
  - `Sources/mac_pbrt/Shaders/ShaderTypes.h`
  - `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`
  - `Sources/mac_pbrt/Core/Film.swift`
- PBRT C++:
  - `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp`
  - `pbrt-v4/src/pbrt/wavefront/integrator.cpp`
  - `pbrt-v4/src/pbrt/wavefront/film.cpp`
  - `pbrt-v4/src/pbrt/film.h`
  - `pbrt-v4/src/pbrt/util/spectrum.h`
  - `pbrt-v4/src/pbrt/util/spectrum.cpp`
  - `pbrt-v4/src/pbrt/util/color.h`
  - `pbrt-v4/src/pbrt/util/color.cpp`

## Executive Summary
Parity has improved significantly in spectral handling and dielectric/coated bounce correctness, and the recent LightSampler PMF migration is in place for matte + rough dielectric + escaped MIS.
However, the renderer is still not PBRT-wavefront-equivalent in several high-impact architecture points.

Largest remaining image-impact gaps are now:
1. Sensor/film path is still a shader-side approximation, not PBRT `PixelSensor` + film output transform pipeline.
2. `coateddiffuse` on GPU is now type-separated, but shading is still a simplified approximation rather than PBRT layered random-walk coating.
3. Hair direct-light path now includes MIS BSDF-PDF coupling, but currently via an approximation rather than PBRT's exact hair PDF path.
4. Light PMF construction remains heuristic and not PBRT LightSampler strategy-equivalent.
5. Spectral transport is improved but still hybrid in multiple stages.
6. Media handling remains Beer attenuation-only and does not match PBRT wavefront volumetric scattering.

## Detailed Deviations (Ordered by Visual Impact)

### P0-1. Sensor/Film Pipeline Not Yet PBRT-Equivalent
- PBRT behavior:
  - Converts spectral radiance using `PixelSensor::ToSensorRGB()` (divides by wavelength PDF, applies sensor curves and imaging ratio) and then film output transform.
  - Evidence: `pbrt-v4/src/pbrt/film.h:95-100`, `pbrt-v4/src/pbrt/wavefront/film.cpp:22-38`.
- Current Swift/Metal behavior:
  - Converts spectral packet to RGB in shader via PBRT CIE 1931 tabulated curves (ported tables, 1nm linear interpolation), then XYZ->linear sRGB.
  - Uses runtime sensor parameters (imaging ratio + output matrix + max-component clamp) and now keeps raw accumulated radiance in Film storage with sample-count weight, rather than writing pre-averaged RGB.
  - Film-driven sensor params (`iso`, `whitebalance`, `sensor`, `maxcomponentvalue`) now flow from scene parsing into GPU sensor setup; imaging ratio follows PBRT default `exposureTime * ISO / 100` when no env override is set.
  - CIE1931 white-balance adaptation is now applied in output-matrix setup (D-temperature -> D65 adaptation path), but non-`cie1931` named sensor spectra are still not fully implemented in GPU runtime.
  - Still bypasses full PBRT `PixelSensor` object behavior for arbitrary named sensor spectra and full wavefront film accumulation/output semantics.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal`, `Sources/mac_pbrt/Shaders/CIETables.metalh`.
  - Camera shutter and film sensor parameters are parsed and plumbed into camera exposure-time based imaging ratio setup.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`, `Sources/mac_pbrt/Core/Parser.swift`, `Sources/mac_pbrt/Core/ParserState.swift`, `Sources/mac_pbrt/Core/PerspectiveCamera.swift`, `Sources/mac_pbrt/Core/Scene.swift`.
- Impact:
  - Major approximation error from analytic CIE fits reduced.
  - Remaining mismatch is from missing full PBRT sensor object semantics and film-side output transform handling.

### P0-2. CoatedDiffuse Is Not PBRT Layered Model
- PBRT behavior:
  - `coateddiffuse` evaluates a layered BSDF (`CoatedDiffuseBxDF`) with thickness, albedo, asymmetry `g`, max depth and samples.
  - Evidence: `pbrt-v4/src/pbrt/materials.cpp` (`CoatedDiffuseMaterial::GetBxDF`), `pbrt-v4/src/pbrt/materials.h`.
- Current Swift/Metal behavior:
  - `CoatedDiffuseMaterial` is now packed as dedicated `type == 7` on GPU with coated parameters (thickness/albedo/g/maxDepth/nSamples) uploaded in payload fields.
  - Shader path for `mat.type == 7` still uses a simplified diffuse + microfacet-coat approximation; it does not implement PBRT layered random-walk transport.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift` (`CoatedDiffuseMaterial` packing), `Sources/mac_pbrt/Shaders/Kernels.metal` (`mat.type == 4 || mat.type == 7` branch with coated-only guards).
- Impact:
  - Biggest remaining material-appearance gap for scenes like BMW floor/body reflection behavior and coated dielectrics.

### P0-3. Direct-Light Estimator: Major Contract Mismatches Closed; SpawnRayTo Parity Improved but Not Full
- PBRT behavior:
  - `LightLiSample::L` is emitted radiance `Le`, not `Le / p_light`; PDFs are carried separately and only enter via MIS denominator state (`r_u/r_l`).
  - `LightSampleContext` offset is used for light selection/sample PDFs, while visibility ray origin is spawned independently via `SpawnRayTo(w.pi, w.n, ..., ls->pLight.pi, ls->pLight.n)`.
  - Evidence: `pbrt-v4/src/pbrt/lights.h:581-604`, `pbrt-v4/src/pbrt/lights.cpp:739-761`, `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp:266-310`.
- Current Swift/Metal behavior:
  - This revision realigns helper contracts to PBRT-style `Li == Le` for sampled infinite/area/emissive lights and keeps light PDF exclusively in MIS denominator state (`r_l`).
  - Visibility rays now use explicit shadow segment setup with source-side offset and finite-light endpoint offseting in active one-light paths, including point-like finite lights.
  - Remaining gap: this is PBRT-structure-aligned but still not a full semantic port of `SpawnRayTo(...)` across all light/geometry contexts.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`setup_shadow_segment(...)` and direct-light branches), PBRT reference in `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp:309`.
- Impact:
  - Major direct-light weighting mismatch is resolved; residual differences are now mostly edge-case self-intersection/precision behavior.

### P0-4. Hair Direct Lighting Partially Parity-Aligned
- PBRT behavior:
  - Hair is `GlossyReflection` and still participates in the generic non-specular direct-light sampling path.
  - Evidence: `pbrt-v4/src/pbrt/bxdfs.h:946`, `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp:263-315`.
- Current Swift/Metal behavior:
  - Hair branch includes one-light PMF NEE, queues shadow rays, and accumulates direct lighting.
  - MIS now includes a BSDF-PDF term with PBRT-style tilt/longitudinal parameterization (`v`, `s`, `sin2kAlpha/cos2kAlpha`) and improved hair bounce PDF usage.
  - Remaining gap: implementation is still marked approximate and not yet a full one-to-one port of PBRT hair `Sample_f/PDF` end-to-end behavior.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` hair branch direct-light section (`mat.type == 6`), `hair_bsdf_pdf_approx(...)`, and hair helper functions.
- Impact:
  - Major under-lighting gap reduced; residual variance mismatch remains due to incomplete hair MIS coupling.

### P0-5. Light PMF Construction Is Heuristic, Not PBRT LightSampler Strategy
- PBRT behavior:
  - Uses selectable LightSampler strategies (uniform/power/BVH/exhaustive) with scene/context-aware PMF queries.
  - Evidence: `pbrt-v4/src/pbrt/lightsamplers.h`, `lightsamplers.cpp`, `wavefront/surfscatter.cpp`.
- Current Swift/Metal behavior:
  - Builds a single PMF from PBRT-`Phi`-inspired per-type power proxies (point/distant/infinite/spot/area formulas, with approximations for goniometric/projection).
  - Active direct/escaped/emissive shader paths now apply contextual light-choice PMFs with explicit infinite-vs-bounded bucket probability splitting before per-light selection.
  - Uses that PMF in selected shader paths but still not full PBRT strategy behavior (no full LightBVH/ExhaustiveLightSampler structures).
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`.
- Impact:
  - Sampling distribution mismatch can drive residual fireflies/noise differences.

### P1-1. Spectral Transport Is Still Hybrid (RGB-First in Multiple Stages)
- PBRT behavior:
  - Maintains `SampledSpectrum` through BSDF/light/media and applies MIS weights in spectral throughput terms.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp`, `pbrt-v4/src/pbrt/wavefront/integrator.cpp`.
- Current Swift/Metal behavior:
  - Direct-light estimator improved: `Li` and `fCosWeighted` are now lifted separately to spectral and multiplied per-wavelength.
  - However, many BSDF/light computations, MIS terms, and queue payloads still originate in RGB/scalar forms before spectral projection.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal`.
- Impact:
  - Residual color/energy mismatch remains in difficult glossy/emissive interactions.

### P1-2. RGB->Spectrum Semantics Are Partially Split, Still Missing Illuminant-Parity
- PBRT behavior:
  - Distinguishes `RGBAlbedoSpectrum`, `RGBUnboundedSpectrum`, `RGBIlluminantSpectrum` semantics.
  - Evidence: `pbrt-v4/src/pbrt/util/spectrum.cpp`.
- Current Swift/Metal behavior:
  - Uses bounded/albedo and unbounded modes in shader runtime conversion.
  - Does not fully model PBRT illuminant-spectrum semantics end-to-end.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`sample_rgb_albedo_spectrum_runtime`, `sample_rgb_unbounded_spectrum_runtime`).
- Impact:
  - Remaining illuminant-specific mismatch (lower than earlier, still present).

### P1-3. Wavelength Secondary Termination Is Partial
- PBRT behavior:
  - `SampledWavelengths::TerminateSecondary()` can collapse secondary wavelengths for efficiency/variance control.
  - Evidence: `pbrt-v4/src/pbrt/util/spectrum.h`.
- Current Swift/Metal behavior:
  - Secondary termination helper exists and is used in dielectric/thin dielectric spectral-eta paths.
  - Not consistently applied across all materials/transport stages.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal`, `Sources/mac_pbrt/Shaders/ShaderTypes.h`.
- Impact:
  - Potential variance/performance gap and mismatch in some spectral edge cases.

### P1-4. Media Transport Is Simplified
- PBRT behavior:
  - Wavefront media path tracks majorant/sigma terms and updates `r_u/r_l` with volumetric scattering logic.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/intersect.h`.
- Current Swift/Metal behavior:
  - Medium queue currently applies Beer attenuation (`exp(-sigma_t * distance)`) only.
  - No volumetric scattering/majorant tracking parity.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`process_medium_rays_queued`).
- Impact:
  - Significant mismatch for scenes with participating media.

### P1-5. Emissive Triangle Sampling Distribution Differs
- PBRT behavior:
  - Light sampling integrates with scene light sampler PMFs and light PDFs.
- Current Swift/Metal behavior:
  - Emissive triangle CDF built from `area * max(emissionRGB)`.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift`.
- Impact:
  - Can increase variance or skew contribution weights for strongly colored emitters.

## Areas With Good/Improving Parity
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
- Film sensor params (`iso`, `whitebalance`, `sensor`, `maxcomponentvalue`) are parsed and consumed by GPU sensor setup; CIE1931 white-balance adaptation and sensor max-component clamp are now runtime-configurable.
  - Swift/Metal: `Parser.swift`, `ParserState.swift`, `Scene.swift`, `WavefrontIntegrator.swift`, `Kernels.metal`.
- CoatedDiffuse stability and branch-PMF parity improved:
  - Shading frame bug fixed and non-reference `0.25..0.75` branch clamp removed.
- Escaped/emissive depth-condition parity for MIS weighting now matches PBRT logic (`depth==0 || specular`).
- Ray-state `prevRU/prevRL` is spectral (`float4`) on GPU and Swift mirror.
- Rough dielectric and matte now use PMF-based one-light sampling.
- Escaped infinite-light MIS now includes light PMF factor in the directional PDF term.

## Updated Priority List
1. Implement PBRT-equivalent sensor/film conversion path on GPU (PixelSensor semantics + output transform parity).
2. Port PBRT layered `coateddiffuse` model on GPU (thickness/albedo/g/maxDepth/nsamples behavior), replacing simplified type-4 approximation.
3. Align PMF construction and strategy with PBRT LightSampler behavior.
4. Continue removing hybrid RGB/scalar shortcuts in direct/indirect transport stages.
5. Complete rgb2spec semantic parity (especially illuminant semantics).
6. Expand wavelength secondary-termination parity across remaining transport paths.
7. Close medium transport parity gap beyond Beer attenuation.
8. Complete full PBRT `SpawnRayTo` semantic parity across all light/geometry contexts (after current finite-light endpoint offset improvements).
9. Finalize hair BSDF sampling/PDF one-to-one parity with PBRT implementation.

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
