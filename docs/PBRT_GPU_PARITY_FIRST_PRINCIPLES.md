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
Parity improved in one key area: RGB->spectrum now follows PBRT rgb2spec table math (sRGB table, sigmoid polynomial, trilinear interpolation).

Largest remaining image-impact gaps are now:
1. Sensor/film conversion path is still approximate and performed in shader (not PBRT PixelSensor + film path).
2. Direct-light transport stays RGB-domain for many operations before spectral conversion.
3. Light sampling architecture differs: GPU loops over all lights per hit instead of PBRT light sampler PMF strategy.
4. Emissive/infinite light MIS and spectral illuminant handling are still partially approximate.

## Detailed Deviations (Ordered by Visual Impact)

### P0-1. Sensor/Film Pipeline Not Yet PBRT-Equivalent
- PBRT behavior:
  - Converts spectral radiance using `PixelSensor::ToSensorRGB()` (divides by wavelength PDF, applies sensor curves and imaging ratio) and then film output transform.
  - Evidence: `pbrt-v4/src/pbrt/film.h:95-100`, `pbrt-v4/src/pbrt/wavefront/film.cpp:22-38`.
- Current Swift/Metal behavior:
  - Converts spectral packet to RGB in shader via PBRT CIE 1931 tabulated curves (ported tables, 1nm linear interpolation), then XYZ->linear sRGB.
  - Still bypasses PBRT `PixelSensor` object path (`ToSensorRGB`, `XYZFromSensorRGB`, configurable sensor model / white-balance matrix) and writes directly to film buffer.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal`, `Sources/mac_pbrt/Shaders/CIETables.metalh`.
  - Host readback averages and writes directly to film pixels, bypassing PBRT-style sensor model and camera ray weighting path.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:1160-1198`.
- Impact:
  - Major approximation error from analytic CIE fits reduced.
  - Remaining mismatch is from missing full PBRT sensor object semantics and film-side output transform handling.

### P0-2. Spectral Transport Is Still Hybrid (RGB-First in Many Terms)
- PBRT behavior:
  - Maintains `SampledSpectrum` through BSDF/light/media and applies MIS weights in spectral throughput terms.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp:287-316`, `pbrt-v4/src/pbrt/wavefront/integrator.cpp:515-564`.
- Current Swift/Metal behavior:
  - Many terms are formed as RGB (`Li`, `fCosWeighted`) and converted to spectral only at `spectral_direct_estimate()`.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal:162-173`, `:1511-1527`, `:1590-1593`.
  - Revision update (2026-02-27 rev+6): direct-light estimator now lifts `Li` and `fCosWeighted` separately to spectral and multiplies in spectral space (replacing single-lift of RGB product). This reduces one major hybrid shortcut but does not yet make the whole path PBRT-equivalent.
- Impact:
  - Material-light spectral interactions can deviate (especially glossy/metals/emissive-heavy scenes).

### P0-3. Light Sampling Strategy Diverges from PBRT LightSampler PMF
- PBRT behavior:
  - Samples one light by PMF (`lightSampler.Sample(...)`), carries PMF into MIS (`lightPDF = ls->pdf * sampledLight->p`).
  - Evidence: `pbrt-v4/src/pbrt/wavefront/surfscatter.cpp:265-305`.
- Current Swift/Metal behavior:
  - Iterates all lights each shading event, with local per-light MIS handling.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal:1420-1523`.
- Impact:
  - Different variance profile and potentially different bias/weighting behavior as light counts and distributions grow.

### P0-4. Emissive/Infinite Light Weighting Not Fully Matched to PBRT Path-PDF Bookkeeping
- PBRT behavior:
  - Uses `r_u`/`r_l` spectral bookkeeping consistently for escaped and emissive contributions.
  - Evidence: `pbrt-v4/src/pbrt/wavefront/integrator.cpp:495-564`.
- Current Swift/Metal behavior:
  - Uses scalar `prevRU/prevRL` and branch-specific denominators; includes RGB fallback path when spectral conversion yields zero.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal:1019-1059`, `:1098-1133`.
- Impact:
  - Can shift highlight/edge behavior and MIS balance around emissive geometry and environment maps.

### P1-1. RGB->Spectrum Semantics Are Partially Split, Still Missing Illuminant-Parity
- PBRT behavior:
  - Distinguishes `RGBAlbedoSpectrum`, `RGBUnboundedSpectrum`, `RGBIlluminantSpectrum` semantics.
  - Evidence: `pbrt-v4/src/pbrt/util/spectrum.cpp:230-247`.
- Current Swift/Metal behavior:
  - Now distinguishes bounded/albedo and unbounded usage in shader runtime conversion, and uses unbounded conversion for transport/light accumulation paths.
  - Still does not implement PBRT illuminant-specific spectrum composition semantics.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal` (`sample_rgb_albedo_spectrum_runtime`, `sample_rgb_unbounded_spectrum_runtime`).
- Impact:
  - Large prior transport bias reduced; residual mismatch remains for illuminant-specific spectral behavior.

### P1-2. Wavelength Secondary Termination Not Implemented
- PBRT behavior:
  - `SampledWavelengths::TerminateSecondary()` can collapse secondary wavelengths for efficiency/variance control.
  - Evidence: `pbrt-v4/src/pbrt/util/spectrum.h:313-328`.
- Current Swift/Metal behavior:
  - Always tracks 4 active wavelengths with nonzero PDFs.
  - Evidence: `Sources/mac_pbrt/Shaders/Kernels.metal:517-533`, `Sources/mac_pbrt/Shaders/ShaderTypes.h:16-18`.
- Impact:
  - Potential variance/performance gap and mismatch in some spectral edge cases.

### P1-3. Emissive Triangle Sampling Distribution Differs
- PBRT behavior:
  - Light sampling integrates with scene light sampler PMFs and light PDFs.
- Current Swift/Metal behavior:
  - Emissive triangle CDF built from `area * max(emissionRGB)`.
  - Evidence: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:621-633`.
- Impact:
  - Can increase variance or skew contribution weights for strongly colored emitters.

## Areas With Good/Improving Parity
- Visible wavelength sampling function and PDF match PBRT formulas.
  - Swift/Metal: `Kernels.metal:116-126`, `:517-533`
  - PBRT: `util/sampling.h:163-170`, `util/spectrum.h:331-341`
- RGB->spectrum conversion now uses PBRT rgb2spec table evaluator math.
  - Swift/Metal: `Kernels.metal:24-95`, generated table include.
  - PBRT: `util/color.cpp:31-68`, `util/color.h:331-395`.
- Escaped/emissive handling is queue-separated similarly to PBRT wavefront phase structure.
  - Swift/Metal: `Kernels.metal:991-1140`, `WavefrontIntegrator.swift` queue dispatch blocks.

## Updated Priority List
1. Implement PBRT-equivalent sensor/film conversion path on GPU (PixelSensor semantics + output transform parity).
2. Move direct-light and BSDF-light combination deeper into spectral domain (reduce RGB-first hybrid math).
3. Align light selection architecture with PBRT LightSampler PMF logic (single-light sampling path + consistent MIS factors).
4. Align emissive/infinite weighting with PBRT `r_u/r_l` semantics end-to-end (remove ad hoc RGB fallbacks).
5. Add rgb2spec semantic modes (albedo vs unbounded vs illuminant) instead of one generic evaluator.
6. Add wavelength secondary termination parity.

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
