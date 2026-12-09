# mac_pbrt Code Quality Audit

Date: 2026-05-13

Reviewer stance: grumpy senior developer. The renderer is ambitious and has a lot of good technical work in it, but the codebase is carrying too much prototype-grade scaffolding in production paths. The main concerns are not one isolated subsystem; they repeat across Swift, Metal, UI, importers, and tests.

## Full Assessment - 2026-05-14

Added a fresh production-readiness assessment at `docs/SOURCE_CODE_QUALITY_ASSESSMENT_2026-05-14.md`.

Headline: the package compile blocker found in the assessment has been fixed, and the declared SwiftPM package is now locally green under `tools/maintenance/preflight.sh --strict-hygiene`. The codebase is still not production-ready because dependency policy, remaining monoliths, `WavefrontRenderLoop` debt, unsafe global caches, force-crash paths, and Swift/Metal binding-contract risk still need hardening.

Current production-readiness read: improving, but not production-ready. The local build/test/preflight story is much stronger and the worst crash/logging/resource-lifetime issues are being paid down, but production quality still requires representative renderer-correctness fixtures, Wavefront scheduler/utilization work, a CI-ready dependency/release policy, and stronger Swift/Metal binding contracts.

2026-05-26 glass-of-water note: the PBRT `Integrator "bdpt"` scene exposed a product-quality regression in the experimental GPU BDPT/SPPM hybrid path. At 320x180, 16 spp, PBRT v4 produced dense bright glass/ice coverage, RayLoom's stable GPU wavefront path produced visible glass/ice content, but the GPU BDPT hybrid remained mostly black even at 256 spp. Until the BDPT vertex/PDF/MIS path is audited against PBRT v4 end to end, RayLoom now routes scene-requested `bdpt` through the stable GPU wavefront renderer by default and leaves the hybrid available only as explicit `gpubdpt` / "GPU BDPT (Experimental)".

## Current Reassessment - 2026-05-15

First-principles read: RayLoom is now a healthier engineering project, but it is not yet a trustworthy production renderer. The app is less crash-prone, the diagnostics gates are no longer optional vibes, GUI/CLI render policy is much less duplicated, and the render-session UI code has been split into small tested helpers. That is real progress. The remaining risk is not "we need smaller files"; it is "we need to know representative renders are correct, responsive, and using the GPU sanely."

Current gate note: `tools/maintenance/preflight.sh --strict-hygiene` passed on 2026-05-21 after the maintenance-mode, shell-syntax, shell-contract, docs-discoverability, docs personal-path, and legacy-`tmp` policy checks were added. The gate now covers the lightweight repository policy checks, `swift build`, full `swift test`, and repository hygiene.

What is now in decent shape:

- Audited Swift trap patterns under `Sources/mac_pbrt` are currently clean for `as!`, `try!`, `fatalError`, `preconditionFailure`, forced Metal command-buffer/encoder creation, and the previous forced texture URL construction pattern.
- Core/app direct `print(` calls are guarded by `tools/maintenance/check_no_core_prints.sh`.
- Metal shader compilation passes through `tools/maintenance/check_metal_shaders.sh`.
- `ContentViewRendering.swift` is down to a 288-line coordinator with focused helpers for session state, scene preparation, setup, execution, failure presentation, and finalization. Further UI splitting is lower value unless it removes real task-lifetime or presentation risk.
- Render fixtures now cover smoke AO, direct diffuse lighting, white hair mesh, emissive triangle output, uniform infinite light, image environment maps, CPU native curve geometry, GPU emissive analytic-curve visibility, direct-lit GPU analytic curves, homogeneous medium emission, uniform/RGB-grid medium emission, homogeneous/uniform-grid/RGB-grid/cloud medium attenuation from camera rays, missing albedo/bump/normal texture warnings, and unsupported-film fallback warnings.

What is still not production quality:

- Direct-lit GPU native analytic curve coverage now exists. Tiny GPU analytic-curve fixtures prove both AS/intersection visibility and direct-lit diffuse visibility after consulting PBRT v4's ray-space curve intersection design. Do not over-read that as full bunny-fur production readiness; convergence and utilization on representative fur scenes are still open.
- GUI early-preview correctness now has a first headless contract. The bunny-fur black-preview incident proved that final image correctness and live render trust are different contracts; `RenderExecutionTests` now require first positive progress to carry a preview image before throttling resumes.
- Bunny-fur GPU utilization was observed as minimal and remains a tracked performance-readiness issue. The Wavefront loop still waits on GPU work and reads queue counters from the CPU in the bounce loop.
- Media and advanced material/light paths remain under-fixtured. Homogeneous medium emission, uniform/RGB-grid medium emission, plus homogeneous, uniform-grid, RGB-grid, and cloud camera-medium attenuation now have checked-in render-metric guards, and measured BSDF has generated minimal, multi-angle, and larger angular GPU render checks. `tools/maintenance/compare_cloud_pbrt_v4.sh` now adds a manual PBRT-v4/RayLoom side-by-side cloud parity run for the full `clouds.pbrt` scene at tiny resolution, but this is still a spot check rather than representative volumetric confidence.
- Release packaging/dependency policy is still not boring enough for production.

Actionable next order:

1. Capture a Wavefront trace for bunny fur and move scheduling away from per-bounce CPU waits/readbacks.
2. Add production-scale measured-BSDF fixtures, richer volumetric scattering/emission parity cases, and texture-fallback fixtures.
3. Continue Swift/Metal binding-contract hardening toward a shared/generated manifest.
4. Treat release packaging, signing, dependency bootstrap, and product boundaries as release blockers, not polish.

## Progress Update - 2026-05-15

- Split medium upload/resource setup out of `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` into `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`.
- Split light buffer, PMF/CDF, and LightBVH upload out of `WavefrontRenderLoop.swift` into `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`.
- Moved analytic/environment light conversion and environment/goniometric/projection texture side effects into `WavefrontLightUpload.swift`.
- Moved emissive triangle extraction, emissive triangle buffer upload, emissive CDF upload, primitive-to-emissive map upload, and synthetic emissive-area-light creation into `WavefrontLightUpload.swift`.
- Moved collected scene buffer upload for vertices, normals, indices, UVs, materials, spectral conductor data, measured-BRDF data, instance data, and analytic shapes into `WavefrontSceneResources.swift`.
- Moved top-level instance acceleration-structure assembly and instance mask policy into `WavefrontSceneResources.swift`; IAS build failure now emits an explicit render-guard diagnostic.
- Added `WavefrontBindingIndices.swift` with named Swift-side binding constants for the shared surface-shading layout, ray generation, active-ray compaction, queued intersection, null-boundary continuation, escaped-ray handling, emissive-hit handling, surface-hit compaction, medium-ray compaction, medium processing, shadow tracing, shadow accumulation, primary AOV capture, denoiser input/output, and material/medium/environment texture slots.
- Replaced the direct numeric buffer/texture binding indices in `WavefrontRenderLoop.swift` with those constants; `rg` no longer finds direct numeric `setBuffer` / `setBytes` / `setTexture` / `setAccelerationStructure` indices in that file.
- Extended the same binding-constant cleanup into `SPPMIntegrator.swift`; SPPM visible-point generation, BDPT visible-point connection, hash-grid build, photon tracing, statistics update, and SPPM texture slots now use named constants instead of direct numeric indices.
- Centralized Wavefront/SPPM Metal kernel entry-point names in `WavefrontBindingIndices.swift` and replaced direct `makeComputePipelineState(functionName: "...")` literals in the Metal integrators/material upload path.
- Added `WavefrontBindingIndicesTests` to pin the Swift constants to the current Metal surface-shading, wavefront scheduling, null-boundary, escaped/emissive, surface-hit compaction, shadow, denoiser/AOV, medium-processing, SPPM, shared texture-slot signature values, and kernel entry-point names.
- Strengthened `WavefrontBindingIndicesTests` with table-driven parser-backed checks that read representative Metal kernel signatures and compare actual `[[buffer(n)]]` / `[[texture(n)]]` annotations against the Swift constants.
- Moved the Metal shader source parser into `Tests/mac_pbrtTests/ShaderSourceTestSupport.swift` so future shader-contract tests can reuse it without bloating `WavefrontBindingIndicesTests`.
- Added `tools/maintenance/check_shader_contracts.sh` and a dedicated GitHub Actions job so Swift/Metal binding drift has a fast named gate in addition to the full SwiftPM preflight suite.
- Started replacing silent Wavefront setup returns with typed state: `WavefrontIntegrator.RenderSetupFailure` and `lastRenderSetupFailure` now capture top-level medium setup, scene buffer upload, IAS build, required GPU resource, allocation, command-buffer, blit-encoder, and compute-encoder failures while preserving render-guard diagnostics. The GUI and CLI Wavefront paths now stop on that failure state instead of continuing to save or display a misleading black/empty image.
- Extended the typed render failure cleanup into `SPPMIntegrator`: Wavefront build-only failures, missing shared Wavefront GPU resources, SPPM buffer/texture allocation failures, command-buffer failures, and encoder failures now populate `lastRenderFailure`. The SPPM render loop also stops the outer iteration after an `autoreleasepool`-local failure instead of falling through to readback/film update.
- Added `WavefrontIntegrator.TextureUploadIssue` and a texture upload issue accumulator for material texture slot exhaustion, image decode/load failures, GPU texture allocation failures, skipped texture optimization, and skipped mipmap generation. GUI renders now finish with an explicit texture-warning count, and the CLI prints individual texture upload warnings after Wavefront/SPPM renders.
- Added persistent render warnings to the RayLoom status bar. Texture upload warnings are no longer only encoded in `currentStep`; the status bar shows a warning indicator with the full warning list in its help text after a completed render.
- Added `Tests/Fixtures/render/missing_texture_warning.pbrt`, `Tests/Fixtures/render/missing_bump_texture_warning.pbrt`, `Tests/Fixtures/render/missing_normal_texture_warning.pbrt`, a hidden CLI `--build-only` mode for Wavefront GPU resource setup, `tools/maintenance/check_render_warnings.sh`, and a CI job that verifies missing albedo, bump, and normal image textures produce user-facing render warnings naming the missing files. The same warning script now also covers `Tests/Fixtures/render/film_fallback_warning.pbrt`, verifying unsupported film output reaches the shared completion-warning path.
- Fixed a Wavefront command-encoder ordering bug in the ray-generation pass: the sample-clear blit encoder is now ended before creating the ray-generation compute encoder. The release CLI missing-texture fixture now completes a full Wavefront render, emits the texture warning, and writes a PNG.
- Investigated the bunny-fur Release-app crash report from 2026-05-15. The fatal thread matches the same Metal encoder-ordering bug in the previously launched app bundle; the current source has the encoder-order fix and needs a fresh Release rebuild before re-testing.
- Reduced fur-scene render-start pressure from UI background work: starting a render now cancels the scene-graph build task, and the scene graph no longer tessellates `Curve` shapes just to display area metadata. Curve area in the inspector is now a cheap approximation instead of allocating a temporary triangle mesh for every strand.
- Improved Wavefront render utilization for fur/heavy scenes: the GPU film buffer now accumulates across samples, CPU film readback folds deltas instead of re-adding full cumulative radiance, GUI readbacks are throttled when the denoiser is off, and ray generation no longer performs an avoidable CPU wait before the bounce loop.
- `WavefrontRenderLoop.swift` is now 1,113 lines after the latest crash/preview/utilization cleanup. This is a useful reduction from the original file, but the file is still too large and still owns too much render orchestration.
- `WavefrontMediumUpload.swift` now owns GPU medium slot mapping, `GPU_Medium` construction, density/temperature/RGB grid texture upload, dummy density texture allocation, initial camera medium lookup, and medium spectral table packing.
- `WavefrontLightUpload.swift` now owns scene-light conversion, environment texture upload, environment CDF upload, goniometric/projection light-map upload, emissive triangle extraction/upload, GPU light power normalization, light PMF/CDF buffer upload, dummy light buffers, and LightBVH buffer upload.
- `WavefrontSceneResources.swift` now owns primitive collection helpers, collected scene buffer upload, and top-level acceleration-structure assembly.
- Fixed a light-texture lifetime/order smell: goniometric/projection light map textures can be appended during light setup, so `self.textures` is now assigned after light setup has had a chance to append them.
- Regenerated `mac_pbrt.xcodeproj` from `project.yml` so the new source file is included in the Xcode target.
- Verified `swift build`, `tools/maintenance/check_smoke_render.sh`, `git diff --check`, targeted medium serialization tests, and targeted binding-index tests pass.

## Progress Update - 2026-05-14

- Fixed the `RayLoom_Architect` SwiftUI compile failure in `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406`.
- Verified `swift build` passes.
- Verified `swift test` passes: 148 XCTest tests with 2 skipped and 0 failures; 134 Swift Testing tests with 0 failures.
- Verified `tools/maintenance/preflight.sh --strict-hygiene` passes, covering Git submodule configuration, Draco dependency validation, whitespace checks, build, tests, and repository hygiene.
- Continued diagnostics cleanup in `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`; direct status/debug `print` calls are now routed through `DiagnosticsLogger`, and `rg -n "print\\(" Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` returns no matches.
- Replaced the dummy density texture force unwrap in `WavefrontRenderLoop` with a guarded allocation failure path.
- Fixed weather-backed sun-study sample behavior so positive EPW DNI supplies sun illuminance even when the synthetic sample time falls below the clear-sky sun threshold.
- Added `tools/maintenance/check_repo_hygiene.sh` and expanded `.gitignore` for generic logs and root `tmp/`. Removed the local/generated artifact set from the workspace; the hygiene check now passes and is part of the strict preflight gate.
- Added `tools/maintenance/check_draco_dependency.sh` to validate the local Draco install before build/release work, and ignored `ThirdParty/draco-build`.
- Added `tools/maintenance/check_draco_bootstrap_policy.sh` so the current local Draco policy is checked across `Package.swift`, `.gitmodules`, dependency docs, maintenance scripts, and CI bootstrap steps.
- Added `tools/maintenance/bootstrap_draco.sh` plus `docs/DEPENDENCIES.md` so the current local Draco install can be rebuilt from vendored source.
- Added root `.gitmodules` entries for `ThirdParty/draco-src`, `pbrt-v4`, and `tungsten_clone`, plus `tools/maintenance/check_git_submodules.sh` to catch missing/stale gitlink mappings.
- Added `tools/maintenance/preflight.sh` to run Git submodule validation, dependency validation, whitespace checks, `swift build`, and `swift test` from one command; `--strict-hygiene` enables the release hygiene gate.
- Added `.github/workflows/preflight.yml` so pull requests and pushes to `main` run strict SwiftPM preflight on `macos-26`, with Draco bootstrapped from the checked-out submodule.
- Regenerated `mac_pbrt.xcodeproj` from `project.yml` so the Xcode target includes the new weather/HBJSON ArchitectKit files, then added `tools/maintenance/check_xcode_release.sh` and a CI job for the `RayLoom_Architect` Release app build.
- Added `tools/maintenance/check_metal_shaders.sh` and a CI job that compiles the Metal shader entry point into a metallib.
- Added `tools/maintenance/check_scene_fixtures.sh` and a CI job that imports representative PBRT fixtures through the headless CLI.
- Added `tools/maintenance/check_smoke_render.sh` and a CI job that renders a generated 16x16 CPU scene, validates PNG output, and checks bounded decoded-pixel metrics.
- Added `Tests/Fixtures/render/smoke_ao.pbrt`, `Tests/Fixtures/render/smoke_ao.metrics`, `tools/maintenance/check_render_fixture_metrics.sh`, and a CI job for checked-in render fixture metric comparisons.
- Added `Tests/Fixtures/render/direct_red_sphere.pbrt` and channel-sum bounds to exercise direct lighting and diffuse material color in the render fixture metric gate.
- Updated `tools/maintenance/check_render_fixture_metrics.sh` to compile a temporary `default.metallib`, so checked-in GPU `path` fixtures can run from the SwiftPM CLI path.
- Added `Tests/Fixtures/render/white_hair_mesh.pbrt` and bounded neutral-channel metrics as a tiny GPU Wavefront hair-material render guardrail. Added `Tests/Fixtures/render/native_curve_cpu.pbrt` as a CPU/native-curve geometry guardrail. Added `Tests/Fixtures/render/gpu_curve_emissive.pbrt` and bounded metrics as a tiny GPU native analytic-curve AS/intersection visibility guardrail. Added `Tests/Fixtures/render/gpu_curve_direct.pbrt` and bounded metrics as a tiny direct-lit diffuse GPU analytic-curve guardrail after checking PBRT v4's curve-intersection implementation.
- Hardened measured-BRDF GPU packing after a generated minimal tensor exposed an `Index out of range` crash. PBRT v4's measured path expects real spectral tensor grids; RayLoom's RGB extension now expands undersized/generated grids into GPU-safe 2x2-or-larger tables instead of trapping. Added a unit regression in `MeasuredBRDFDedupTests` and `tools/maintenance/check_measured_bsdf_render.sh`, which now generates minimal, multi-angle, and larger angular temporary measured-BSDF tensors, renders them through the GPU measured-material path, and validates PNG metrics. The larger generated case strengthens offset, slice-stride, and CDF packing coverage; it is still not a representative RGL material-quality test because the tiny render scene is intentionally saturated and synthetic.
- Added `Tests/Fixtures/render/emissive_triangle.pbrt` and bounded neutral-channel metrics as a tiny GPU Wavefront emissive-triangle output guardrail.
- Added `Tests/Fixtures/render/infinite_light_sphere.pbrt` and bounded metrics as a tiny GPU Wavefront uniform infinite-light render guardrail.
- Fixed `tools/maintenance/check_render_fixture_metrics.sh` so `RENDER_FIXTURE_DIR` works with absolute paths as well as repo-relative paths. This came out of a media-fixture probe and keeps temporary renderer-contract checks from accidentally resolving under the repo root.
- Added front-loaded render fixture metadata validation: every render-metric scene must have a matching metrics file, every metrics file must have a matching scene, required metric keys must be non-negative integers, sample/dimension counts must be positive, and min/max bounds must be sane before the expensive build/render path starts. The warning-only fixtures remain intentionally owned by `check_render_warnings.sh`.
- Added `Tests/Fixtures/render/homogeneous_medium_attenuation.pbrt` and bounded metrics. This is intentionally narrow: it proves camera rays can start in a homogeneous absorbing medium and still produce stable attenuated output, not full PBRT medium queue parity.
- Added `Tests/Fixtures/render/uniformgrid_medium_attenuation.pbrt` and `Tests/Fixtures/render/rgbgrid_medium_attenuation.pbrt` with bounded metrics after checking PBRT v4's `GridMedium` / `RGBGridMedium` creation and sampling contracts. These fixtures exercise scalar 3D density texture upload and RGB-grid sigma texture upload, but they are still tiny attenuation guards rather than full volumetric scattering/emission validation.
- Added `Tests/Fixtures/render/homogeneous_medium_emission.pbrt` with bounded metrics after checking PBRT v4's medium-emission estimator shape. The scene uses nonzero absorption plus `Le` and a black receiver so the bounded output must come through the medium path. This is a non-black/energy guard, not a spectral color-fidelity proof.
- Added `Tests/Fixtures/render/uniformgrid_medium_emission.pbrt` and `Tests/Fixtures/render/rgbgrid_medium_emission.pbrt` with bounded metrics after checking PBRT v4's `GridMedium` / `RGBGridMedium` sampling and wavefront medium-emission estimator. The uniform-grid fixture exposed and now guards a Wavefront grid-media bug where `Le` was only accumulated on scattering events, so absorbing emissive grids could render black. The RGB-grid fixture exercises the separate RGB `Le` texture upload/sample path.
- Added `Tests/Fixtures/render/cloud_medium_attenuation.pbrt` with bounded metrics after checking PBRT v4's `CloudMedium` contract. RayLoom currently maps `cloud` into a generated dense grid; this fixture protects that compatibility path, not source-identical procedural PBRT cloud sampling.
- Added `tools/maintenance/compare_cloud_pbrt_v4.sh` as a manual renderer-internals parity harness. It renders a PBRT-v4-compatible tiny `clouds.pbrt` variant through local PBRT v4 and RayLoom, strips alpha from both outputs, writes side-by-side artifacts, and reports RGB statistics/RMSE. The first 32x18, 32 spp run on 2026-05-21 showed close channel means and RGB RMSE about 0.075, so no core cloud shader edit was justified from that comparison alone.
- Extended the same harness to support other full cloud scenes via `CLOUD_SCENE=...`. A tiny Disney cloud run exercises the NanoVDB path rather than procedural `CloudMedium`: at 32x18, 16 spp, PBRT v4 and RayLoom produced similar broad color balance but RGB RMSE was still about 0.129. The traced importer defects were concrete: PBRT/NanoVDB reports 24,063,202 active voxels, while RayLoom's old leaf-mask-only densifier materialized 15,712,994; the missing 8,350,208 voxels exactly matched 16,309 active leaf tiles times 512 voxels. RayLoom now densifies those lower-node active leaf tiles, uses PBRT/NanoVDB's inclusive root active bbox, unpacks leaf voxel coordinates with NanoVDB's x-high/z-low bit order, and bounds-checks source coordinates before downsample division. `NanoVDBReaderTests.testDisneyCloudDensifiesActiveLeafTiles` pins the Disney active-tile import. RayLoom also now carries a per-grid `textureCoordOffset` through `.loom`, Swift GPU upload, `GPU_Medium`, and the Metal medium sampling helpers so NanoVDB-derived dense grids can align PBRT/NanoVDB's integer index samples with Metal's normalized 3D texture centers without changing regular PBRT `GridMedium` sampling. The 32x18, 16 spp Disney comparison remains imperfect after that sampler-alignment pass, with RGB RMSE still 0.128341. Forcing native dense import with `RAYLOOM_NANOVDB_MAX_DENSE_VOXELS=134217728` did not improve the metric, switching colored light normalization to PBRT's direct `SpectrumToPhotometric(L)` rule over-brightened the scene in the current compact RGB/D65 GPU light path, and a PBRT-style fixed 64³ NanoVDB majorant experiment worsened the tiny comparison to RGB RMSE 0.133268 with RayLoom's current dense downsampled representation, so it was not kept. The next parity work should look at medium sampling estimator details, film/sampler differences, explicit spectral light upload, or sparse NanoVDB sampling rather than the now-fixed missing active tiles.
- Corrected the `matchbulb` NanoVDB diagnosis after tracing PBRT v4 end-to-end. PBRT v4 `NanoVDBMedium::Create` reads both `density` and `temperature` grids from the same `.nvdb` path, and verbose PBRT logs confirm that each matchbulb flame file contains a real `temperature` grid with the same active voxel count as `density` and max temperature around 0.97. RayLoom missed it because these files are stored as concatenated NanoVDB streams: the first stream contains `density`, then a second `NanoVDB0` header later in the file contains `temperature`. `NanoVDBReader` now scans concatenated streams like `nanovdb::io::readGrid`, and its binary reads use unaligned loads because later streams need not start at aligned offsets. `SceneBuilder` now takes the real temperature grid path for matchbulb rather than the normalized-density fallback. GPU upload packs scalar density and scalar temperature into the red/green channels of one 3D texture when both grids are present, so matchbulb's six flame media stay within the current medium texture binding budget while still sampling PBRT's real temperature field. A follow-up smoke check found another importer mismatch: PBRT/NanoVDB `getValue()` and `SampleFromVoxels` return stored leaf values even when `mValueMask` says the voxel is inactive, while RayLoom had gated leaf densification by the active mask. The main matchbulb flame has positive inactive leaf values, including density 5.0 samples, so that gate erased real density and could make the smoke look undefined even at high spp. `NanoVDBReader` now copies all positive stored leaf values and keeps active-mask handling only for constant internal tiles. `NanoVDBReaderTests.testMatchbulbNanoVDBStoresDensityAndTemperatureGridStreams`, `testSceneBuilderPreservesNanoVDBTemperatureEmissionParameters`, and the `.loom` grid-medium round-trip test cover this path.
- Follow-up Disney cloud isolation found that infinite-only lighting is comparatively close, while the distant-light-only variant was biased low. After consulting PBRT v4's `HGPhaseFunction::p(wo, wi)`, `Sample_p(wo, ...)`, wavefront medium direct-light code, and `RecordShadowRayResult` / `TraceTransmittance` MIS bookkeeping, RayLoom's Wavefront grid/homogeneous medium path now evaluates and samples Henyey-Greenstein phase functions with `wo` instead of `-wo`, uses PBRT's majorant-channel denominator for grid-medium shadow transmittance, and sets the phase-PDF side of medium direct-light MIS to zero for delta lights (point, distant, spot, goniometric, projection). With a fresh metallib, the Disney distant-only 32x18, 64 spp comparison moved from under-bright RayLoom means (RGB RMSE 0.107788 after the HG fix) to close channel means, though the tiny noisy render's RGB RMSE is 0.116648. The full Disney 32x18, 64 spp comparison now has very close channel means (PBRT mean RGB 0.307612/0.377846/0.542484 vs RayLoom 0.311281/0.374755/0.538297), while RGB RMSE remains 0.115677; remaining work should investigate residual spatial/noise/sampler/spectral-light differences rather than the now-fixed delta-light medium MIS bias. The harness now compiles a fresh temporary metallib, passes it through `RAYLOOM_METALLIB_PATH`, supports controlled sampler/filter/jitter mutations via `PARITY_SAMPLER`, `PARITY_FILTER`, `PARITY_DISABLE_PIXEL_JITTER`, and `PARITY_DISABLE_WAVELENGTH_JITTER`, and can write EXR via `PARITY_OUTPUT_EXT=exr` with PBRT `imgtool` stats. A PBRT-v4-backed sampler audit also fixed stale medium direct-light sample plumbing in the grid/homogeneous medium branch: direct light selection, environment samples, and bounded emissive-triangle samples now go through `bdpt_sampler_1d`, so independent diagnostic runs no longer silently reuse the old low-discrepancy stream. The controlled independent/box/no-jitter Disney 32x18, 64 spp comparison improved from RGB RMSE 0.120375 before that change to 0.108356, but the normal Sobol scene remains at 0.115677, so the production Disney parity gap is still open. An attempted direct switch to PBRT's `6 + 7 * depth` medium sample dimensions was not kept: PBRT uses that dimension contract with its Sobol sampler, but RayLoom's current `bdpt_ld_sample` helper is not PBRT Sobol, and the isolated change worsened the normal 32x18, 64 spp comparison to RGB RMSE 0.122991. The real follow-up is a fuller PBRT-style sampler/dimension port, not a constant-only tweak.
- A PBRT-v4 sampler-family probe sharpened that conclusion: at 16x9, 64 spp, box filter, no pixel/wavelength jitter, PBRT v4 changes materially between `sobol`, `paddedsobol`, and `zsobol`, while RayLoom's current GPU path produces the same image for all non-independent sampler families. This is now surfaced as an explicit setup/completion warning from `RenderConfigurationResolver`: non-independent samplers on GPU Wavefront/SPPM-style paths are approximate, and the user should pick `independent` when exact GPU sampler selection matters until PBRT-style sampler parity is implemented.
- A 2026-05-22 controlled Disney smoke reran the independent/box/no-pixel-jitter/no-wavelength-jitter comparison at 16x9, 16 spp. PBRT mean RGB was roughly 0.2686/0.3954/0.3894 and RayLoom was 0.2644/0.3854/0.3796, with PNG RGB RMSE 0.154901. Treat this as a harness-health datapoint only; it does not reduce the production parity risk.
- Started the PBRT-style sampler-dimension cleanup on the CPU/shared sampler side after checking PBRT v4 `StartPixelSample`, `GetCameraSample`, `PaddedSobolSampler`, `ZSobolSampler`, `SobolSampler`, `PMJ02BNSampler`, PBRT's `SobolIntervalToIndex` tests, and wavefront `GenerateRaySamples`. RayLoom's `Sampler` protocol now has explicit `startPixelSample(p:sampleIndex:dimension:)` and `getPixel2D()` entry points, CPU integrators use them for camera samples, Halton sample setup now goes through its pixel/sample-index path with a PBRT-shaped pixel sample, Sobol pixel samples no longer advance the regular dimension stream, PMJ02BN pixel samples no longer advance the regular dimension stream, Padded Sobol 1D samples use PBRT's base Sobol dimension 0 with the current dimension only driving hash/permutation, and Z-Sobol now hashes after dimension advancement like PBRT. Tests now pin the key PBRT dimension contract: Halton/Sobol/PMJ regular streams clamp to dimension 2 after pixel dimensions, while Padded Sobol/Z-Sobol/Stratified start at the requested dimension. The PMJ parser and sampler constructor now share the PBRT-derived 65,536-sample table limit, so helper paths cannot bypass scene-parser validation and the cap cannot drift between call sites. This is necessary groundwork, not GPU sampler parity; the full `SobolIntervalToIndex` matrix-table port, PBRT's Sobol pixel-cell remap, and PBRT's PMJ tiled pixel-sample table remain open, and the GPU warning remains correct.
- Continued the GPU surface sampler cleanup after checking PBRT v4's wavefront `RaySamples.indirect` and `RaySamples.direct` contracts. The metal/conductor shader now uses the named compact indirect BSDF and Russian-roulette sample slots for both rough conductor and effectively smooth conductor bounces instead of taking Russian roulette from a local RNG stream. The remaining surface-kernel Russian-roulette calls in mirror, coated/plastic, and hair shading now also consume the named compact RR slot. Direct-light selection plus infinite/area light samples for metal, coated/plastic, and hair now consume named compact direct-light slots instead of `rng_dl` draws. The simple coated/plastic branch uses named indirect BSDF select/X/Y slots, layered coated-diffuse/coated-conductor passes those same `uc/u` values into the entrance-interface `LayeredBxDF::Sample_f` equivalent, and hair uses named indirect select/X/Y slots with PBRT-style selected-order `uc` remapping for azimuthal sampling. `GPURenderOptionsTests` pins `Kernels.metal` against falling back to raw `apply_russian_roulette(&...)` and guards those surface direct-light/indirect-sampling call sites.
- Tightened GPU camera sampling after rechecking PBRT v4 wavefront camera generation, `GetCameraSample`, and SPPM visible-point generation. Main wavefront camera wavelength, pixel-filter, and perspective lens samples now all go through the render-option-aware `bdpt_sampler_1d` helper instead of mixing helper calls, direct low-discrepancy calls, and raw RNG. SPPM visible-point filter/lens samples now use the same named camera sample dimensions, while preserving SPPM's PBRT-style pass-wide wavelength packet. This fixes `independent` sampler-policy bypasses in GPU camera paths and gives camera sample dimensions named Metal constants guarded by `GPURenderOptionsTests`. Tiny Disney cloud smoke runs after the main wavefront cleanup stayed in the previous noisy harness band: independent/box/disabled-pixel-jitter with wavelength jitter enabled at 16x9, 16 spp produced close means and PNG RGB RMSE 0.153148; the default scene at 16x9, 16 spp produced close means and RGB RMSE 0.167207. These are harness-health datapoints only. It is still RayLoom's compact GPU sampler stream, not exact PBRT Sobol/Z-Sobol parity.
- Centralized the remaining obvious GPU sample-dimension magic numbers after rechecking PBRT v4 wavefront `RaySamples` generation. This keeps RayLoom's current compact GPU stream unchanged, but wavefront medium NEE, SPPM camera-continuation direct-light/phase samples, SPPM light-subpath medium phase samples, and SPPM camera-lens connection samples now use named Metal helpers rather than raw `8/16/24/26/29 + depth` formulas scattered through `Kernels.metal`. `GPURenderOptionsTests` pin the helpers and call sites; exact PBRT GPU sampler parity remains open.
- The same PBRT-v4 RNG audit found a larger remaining sampler-contract gap in surface material kernels. PBRT wavefront uses one per-depth `RaySamples` packet for BSDF sampling, direct-light selection/light sampling, and Russian roulette; RayLoom's surface kernels still use local RNG streams for many of those decisions. Surface-side cleanup is now underway: `GPU_Ray` carries the render seed, compact surface sample dimensions are named as direct-light select/sample, indirect BSDF select/sample, and Russian-roulette slots, and the matte/DiffuseTransmission plus glass/thin-dielectric surface shader paths use those named samples for their main direct-light, indirect BSDF, and roulette decisions. Added a tiny rough-dielectric `glass_sphere` render metric fixture to catch black-frame or broken dielectric-sampling regressions. The shared GPU sampler warning remains correct because measured materials, secondary/disabled emissive NEE, and helper-internal random walks still need migration or explicit PBRT-backed carve-outs behind the same sample boundary.
- Added `RenderConfigurationResolver` as the shared GUI/CLI owner for camera resolution lookup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth override clamping, GPU-camera approximation policy, render setup warning generation, texture-warning extraction, and post-render completion reporting. Added `ResolvedRenderSetup` so both callers now consume one aggregate render setup object instead of reassembling film/sampler/integrator/max-depth/warning policy locally. Added `RenderOutputWriter` so GUI Save Image, GUI render output, and CLI output share PNG/EXR/HDR/TIFF encoding rules. The old duplicate GUI/CLI film, integrator, sampler, camera-warning, post-render failure/warning, and output-writing decision logic now goes through these shared helpers, with targeted regression tests including aggregate setup coverage, CPU integrator factory coverage, realistic-camera warning policy, completion reporting, crop-window film offsets, and PNG fallback output. Follow-up cleanup fixed the Settings sampler override mismatch: `pmj02bn`, `paddedsobol`, and `zsobol` now construct their intended sampler types through the shared resolver, Halton/Sobol overrides preserve the default scene seed, the PMJ02BN override shares the PBRT-derived sample cap, and `RenderSamplerOverride` is now the single source for Settings picker labels/tags plus resolver override parsing. `RenderIntegratorOverride` does the same for the Settings integrator picker while preserving raw override-name support for non-UI callers.
- Started turning `ContentViewRendering` from a state-reset pasteboard into a render-session coordinator: render failure, cancellation, no-geometry, GPU setup failure, and successful completion paths now go through small `finishRender` helpers instead of repeating `isRendering`/`renderCancellation`/status/warning/memory writes at every branch.
- Added the next render-session lifecycle helpers in `ContentViewRendering`: render startup, toolbar cancellation, and progress/preview updates now go through `beginRenderSession`, `requestRenderCancellation`, and `updateRenderProgress` instead of direct state mutation at each call site.
- Added `RenderSessionController` as the first real render-session owner for GUI render state. `ContentView` no longer owns render progress, rendering status, completion warnings, start time, or the cancellation token as loose `@State` fields; the view still owns app-wide status text and image/film presentation.
- Added `RenderScenePreparation` as the first scene-preparation boundary for GUI renders. Cached-scene reuse, selected-scene parsing/Blender conversion, fallback-scene construction, and import metadata propagation are no longer embedded directly in the render task body; `RenderScenePreparationTests` pin cached-camera reuse and fallback preparation behavior.
- Added `RenderFinalization` for GUI render completion output. Diagnostics summary text, optional debug EXR/stats artifacts, default output writing, and final preview image creation are no longer inline in the render task body; `RenderFinalizationTests` pin the diagnostics summary fields.
- Added `RenderIntegratorSetup` for GUI render setup. Shared setup resolution, mapped-integrator diagnostics, setup-warning diagnostics, integrator construction, and Wavefront denoiser wiring are no longer inline in the render task body; `RenderIntegratorSetupTests` pin CPU integrator setup and resolved film policy.
- Added `RenderExecution` for GUI render execution. Progress-preview throttling, cancellation closure plumbing, and completion-report creation are no longer inline in the render task body; `RenderExecutionTests` pin progress forwarding, cancellation propagation, first-positive-progress preview capture, and throttling of non-initial preview updates.
- Added `RenderTaskFailurePresentation` so parse failure, cancellation, no-geometry abort, GPU setup failure, and render failure status policy no longer appears as ad hoc strings throughout the render task body; `RenderTaskFailurePresentationTests` pin the status text and GPU-incompatibility flag behavior.
- Started richer render-warning reporting: `RenderCompletionReport` now keeps typed warning entries for camera, film, and texture-upload warnings while preserving the existing message list used by CLI surfaces. The finished-render status now summarizes warnings by category, and the GUI status bar stores typed warnings and groups the warning popover by source category instead of flattening everything to strings. Film RGB-output fallback warnings now flow through the same setup-warning/completion-report path instead of being logged or printed as a separate side channel.
- Updated scene fixture and render fixture scripts to build the `mac_pbrt` CLI once and reuse the binary instead of invoking `swift run` for every fixture.
- Reviewed forced unwraps in user-facing/render-adjacent Swift. Removed a render-start camera force unwrap, replaced a forced EXR `UTType`, and hardened mesh simplification against malformed imported mesh indices/attribute arrays; a follow-up removed the remaining optional output-array force unwraps from the simplifier. Added `MeshSimplifierTests`.
- Hardened another glTF import edge: invalid `KHR_lights_punctual` node references, missing texture sampler references, and camera-node lookup now avoid optional force unwraps and report warnings/fallbacks instead. Added `GltfBinaryReaderTests.testImporterReportsInvalidOptionalReferencesWithoutForceUnwraps`.
- Typed and hardened glTF sparse accessors. `accessor.sparse` now decodes into explicit sparse-index/value structs; float and scalar accessors apply sparse overrides with checked byte ranges, checked sparse target indices, and negative-count rejection. Added `GltfBinaryReaderTests` coverage for sparse VEC3 accessors without a base buffer view, out-of-range sparse indices, and negative accessor counts.
- Hardened the ArchitectKit import boundary against oversized files, escaped resource paths, malformed compressed geometry, and hostile buffer metadata. Oversized OBJ/glTF/GLB/MTL inputs are rejected before reads, OBJ/MTL parsing now streams text lines with per-line caps, escaped OBJ material-library and glTF active-buffer paths are treated as missing instead of reading outside the imported scene directory, malformed Draco payloads now fall back to proxy metadata, decoded Draco counts are capped before Swift array allocation, negative/absurd glTF accessor counts are rejected, buffer-view byte ranges use checked arithmetic, bounds-box fallback previews are labeled as proxy fidelity instead of exact geometry, and active external glTF geometry/instancing buffers plus missing OBJ/glTF material textures are surfaced as asset references so missing resources reach the existing warning path. Added `ArchitecturalSceneImportTests` coverage for chunked OBJ streaming, oversized OBJ rejection, escaped OBJ material-library paths, missing OBJ material textures, valid interleaved glTF positions, malformed interleaved glTF stride fallback, malformed Draco bytes, negative accessor counts, negative/overflowing buffer-view ranges, bounds-box proxy fidelity labeling, missing external geometry buffers, missing external instancing buffers, escaped glTF geometry-buffer paths, and missing glTF material textures.
- Cleaned the remaining forced JSON casts out of the ArchitectKit import tests; scanned `Sources/RayLoom_ArchitectKit` and `Tests/RayLoom_ArchitectKitTests` now have no `as!`, `try!`, `fatalError`, or `preconditionFailure` matches.
- Hardened the ArchitectKit core-render handoff so texture copying and texture search paths respect the scene-directory resource boundary. Escaped texture references are not copied from outside the imported scene directory, and core material texture metadata receives the sanitized handoff path rather than the raw traversal payload. Added `ArchitecturalRendererBridgeTests` coverage for escaped texture handoff.
- Hardened PBRT/PLY/Loom parsing/serialization cleanup: ASCII numeric scanners now guard their C buffer base addresses instead of force-unwrapping, the Include trailing-medium merge no longer force-unwraps the fallback medium key, and Loom instance-prototype name recovery no longer force-unwraps singleton sets. Added malformed numeric-token and malformed PLY scalar coverage.
- After checking PBRT v4's BSDF and shape contracts, removed more renderer-adjacent optional force unwraps without changing valid-scene behavior: filtered CPU BSDF sampling/PDF now uses an explicit matching helper, triangle tessellation only forwards normals/UVs when all three are present, CPU and GPU curve width fallback no longer force-unwraps `.last`, curve closest-hit tracking avoids optional unwraps, and FunctionIntegrator MSE output chooses a non-empty fallback filename without force-unwrapping.
- Guarded remaining raw Swift buffer pointers in measured-BRDF packing, RGB-to-spectrum upload, MetalFX motion zero-fill, and grid/RGB-grid medium texture uploads before passing bytes to `memcpy`, `makeBuffer`, or `replace(region:)`.
- After checking PBRT v4's `BVHLightSampler` build/flatten shape, hardened `LightBVH` construction and GPU flattening so child construction, malformed one-child interiors, and out-of-range leaf indices return safe empty/collapsed results instead of force-unwrapping internal nodes or emitting invalid GPU leaf references. Added `LightBVHTests`.
- Hardened the image infinite-light pixel load path so CoreGraphics data providers with missing or truncated backing bytes fall back through the existing white-environment warning path instead of force-unwrapping `CFDataGetBytePtr`. The area-light emission helper now returns a concrete value instead of making callers force-unwrap an optional that never actually represented failure.
- Removed scene-graph explorer dictionary force unwraps for named media/material snapshots; stale/missing entries are skipped rather than crashing the inspector build task.
- Reviewed Metal acceleration-structure setup. Replaced forced buffer/command encoder allocation unwraps with guarded failure paths, rejected empty instance builds, and validated triangle indices before creating GPU index buffers.
- Hardened `RayLoom_DracoBridge` against decoded count overflow and invalid decoded face indices.
- Built and launched the actual RayLoom app target (`mac_pbrt` scheme, `com.mac-pbrt.mac-pbrt`) in Release via `script/build_and_run.sh --verify`; the helper no longer points at the `RayLoom_Architect` target.
- Hardened `RGBToSpectrumTable` resource loading so a missing, truncated, or invalid `srgb_spectrum_table.bin` no longer terminates the process. Added `SpectralTests` coverage for malformed payload rejection.
- Hardened loop subdivision topology handling. Out-of-range indices, degenerate faces, and non-manifold edges now return an empty mesh instead of crashing; unused vertices no longer trip `startFace!`, and child-vertex/child-face updates no longer force-unwrap internal child links after comparing the flow with PBRT v4's LoopSubdiv refinement. Added `LoopSubdivisionTests`.
- Hardened `SPPMIntegrator` Metal setup. Dummy buffers/textures, hash-grid allocation, command buffers, and compute/blit encoders now fail through diagnostics and early return instead of force-unwrapping Metal allocation failures.
- Hardened the main `WavefrontRenderLoop` scheduler's command-buffer and compute/blit encoder creation. The audited wavefront render loop and SPPM paths now have no scanned `makeCommandBuffer()!`, `makeComputeCommandEncoder()!`, or `makeBlitCommandEncoder()!` calls.
- Hardened the remaining `WavefrontRenderLoop` light-buffer binding fallbacks after checking PBRT v4's wavefront light-sampler ownership. `lightBuffer` is now a required scene resource, missing allocation reports `RenderSetupFailure.missingSceneResources(["lightBuffer"])`, and the render loop binds a guarded `requiredLightBuffer` instead of force-unwrapping the optional at each medium/surface/emissive/environment fallback site.
- Hardened `MIPMap` texture sampling and URL handling. Float/Spectrum interpolation now uses a typed `MIPMapSample` constraint instead of runtime `as!` casts, and invalid remote/file URL strings now warn and fall back instead of force-unwrapping. Added `TextureTests` coverage for Spectrum filtering and invalid URL fallback.
- Hardened the base `Texture` evaluation path. `Texture<T>` is now constrained to supported sample values and returns a typed fallback with a debug diagnostic instead of terminating through an abstract-method `fatalError`. Added `TextureTests` coverage for Float and Spectrum fallbacks.
- Hardened remaining scanned non-core traps. `Vector3` and `SampledValues` invalid subscripts now clamp with a debug diagnostic instead of terminating, and AppKit-only coder initializers now fail initialization instead of calling `fatalError`.
- Replaced the measured-material shader's light-selection loop with direct indexing of the sampled light. The Metal shader compile gate caught the old loop-only `continue` path, which is now an explicit zero-contribution null-environment case.
- Removed the remaining `nonisolated(unsafe)` cache state from `Sources/mac_pbrt`. `MIPMap`, `BSDFLoader`, `Spectrumf` SPD loading, `MaterialNormalMapStore`, and `SceneBuilder` implicit-alpha detection now use explicit locked cache owner types; texture tests now clear the MIPMap CPU cache in setup/teardown.
- Fixed a hair/fur material black-render bug in CPU/simplepath paths. `HairMaterial` no longer installs an empty BSDF, and `color`-to-`sigma_a` conversion now matches PBRT v4's reflectance formula. Added tests for white hair absorption, PBRT formula parity, and non-black CPU hair BSDF output.
- Completed the mechanical `RayLoomArchitectApp.swift` view split. The app entrypoint is down from 3,942 lines to 18 lines, and `ArchitectWorkspaceView` now lives in its own 600-line file after extracting commands/focused values, inspector tab metadata, toolbar, sidebar, preview pane, viewport canvas, preview badges, inspector router, render preset/weather/camera/import/site/analysis/lighting/material inspectors, imported preview rows, and study strip.
- Updated the hygiene script to handle empty findings correctly and to treat the tracked legacy `tmp/` fixture tree as a separate fixture-policy issue, not disposable local debris.
- Added `DiagnosticsLogger.debugArtifactURL(named:)`, `PBRT_DEBUG_ARTIFACT_DIR`, and `RAYLOOM_DEBUG_ARTIFACT_DIR`; GUI/sensor debug artifact writes no longer use fixed `/tmp/mac_pbrt...` paths.

## Progress Update - 2026-05-13

Started the diagnostics cleanup:

- Added `RendererDiagnosticsOptions` and `DiagnosticsLogger` in `Sources/mac_pbrt/Core/Diagnostics.swift`.
- Gated `WavefrontIntegrator` render startup/status logs through diagnostics.
- Moved pipeline, shadow, medium, spot, and center-pixel debug readbacks behind both `PBRT_DIAGNOSTICS=debug` and `PBRT_GPU_DEBUG_READBACKS=1`.
- Moved per-sample global brightness instrumentation behind `PBRT_DIAGNOSTICS=trace`.
- Moved GUI `/tmp/mac_pbrt_gui_render_stats.txt` and `/tmp/mac_pbrt_gui_last.exr` writes behind `PBRT_WRITE_DEBUG_ARTIFACTS=1` plus debug diagnostics.
- Moved the CLI periodic `MemoryTracker` start behind `PBRT_MEMORY_TRACKER=1` plus debug diagnostics.
- Continued the cleanup by removing direct `print` calls from `SceneBuilder`, `Parser`, `MIPMap`, `BSDFLoader`, `SPPMIntegrator`, and `GPUBDPTIntegrator`; those now route through `DiagnosticsLogger`.
- Passed diagnostics options through GUI/CLI Wavefront, SPPM, and GPU BDPT integrator construction.
- Split `WavefrontIntegrator.swift` into focused extension files: support/cache types, transient buffer-pool/cache release, render utilities, color/sensor/RGB2Spec and texture upload, material/measured-BRDF upload, scene resource collection, film readback, and the render loop. The main file is now 251 lines, down from roughly 4,820.
- Split `ContentView.swift` into focused view-adjacent files for file actions, preview actions, rendering, security-scoped access, scene helpers, and the About sheet. The main file is now 446 lines, down from roughly 1,700.
- Hardened the first batch of user-controlled crash paths: sampler randomization, excessive PMJ samples, unknown function integrator names, invalid image infinite light files/pixels, and GPU environment-map reload failures now warn/fallback instead of terminating. Added `UserInputRecoveryTests`.
- Hardened binary parsing for measured BSDF and glTF/GLB inputs: `BSDFLoader` now validates tensor directories and float ranges, while `BufferResolver`/`GlbReader` no longer force-unwrap raw pointers and now guard accessor/chunk overflow cases. Added malformed binary regression tests.
- Fixed measured-BRDF GPU registration so same-shaped datasets no longer collapse to the same GPU BRDF unless both source and content signature match. Added `MeasuredBRDFDedupTests`.
- Cleaned production build inputs by removing tracked generated Python bytecode and the shader scratch file, then excluding `__pycache__`, `*.pyc`, and `*.metal.test` from SwiftPM/Xcode source handling.
- Moved shader refactor scripts out of `Sources/mac_pbrt/Shaders/scripts/` and into `tools/shaders/` so they are no longer packaged into the app bundle as resources.
- Made `MetalContext.shared()` an actual cached singleton and added `MetalContext.makeForTesting()` for fresh-context tests. Added `MetalContextTests`.
- Replaced print-only quadric bounds/intersection tests with numeric assertions, cutting several lines of default test noise.
- Routed Sobol sample-count warnings, image-light portal/illuminance logs, and basic PLY parser diagnostics through `DiagnosticsLogger`. Removed print noise and `/tmp/out_gpu.png` writes from external render/PLY smoke tests.
- Added `DiagnosticsTests` for environment parsing and the "no debug readbacks/artifacts by default" contract.
- Routed small parser/cache/BVH/material-catalog status messages through `DiagnosticsLogger` instead of direct `print`.
- Routed glTF debug helpers, MetalFX denoiser status, and material-upload debug messages through `DiagnosticsLogger`.
- Routed SceneKit preview, memory-tracker dumps, and mesh-simplifier progress messages through `DiagnosticsLogger`.
- Routed NanoVDB importer warnings/progress through `DiagnosticsLogger`.
- Routed Loom load/save status and GUI scene/glTF import status through `DiagnosticsLogger`.
- Routed sensor/RGB2Spec debug output, texture upload/cache status, and texture downscale messages through `DiagnosticsLogger`; sensor artifacts now require debug artifact diagnostics.
- Added `tools/maintenance/check_no_core_prints.sh` and wired it into preflight so Swift app/library code cannot reintroduce direct `print(` calls outside the CLI entrypoint and `DiagnosticsLogger` sink.
- Gated GPU-side medium/material diagnostic counters behind an explicit render-option bit that is only set when `diagnostics.gpuReadbacksEnabled` is true. The shader still binds the counter buffer for ABI stability, but default/release renders no longer pay the old unconditional atomic-counter tax.
- Centralized Swift-side GPU render-option packing in `GPURenderOptions` and added `GPURenderOptionsTests` to pin every Swift bit against `KernelsCore.metalh`, removing duplicated magic constants from Wavefront and SPPM setup.
- Fixed the newly declared `RayLoom_Architect` SwiftPM targets so the package no longer fails planning on empty executable/test targets.

Remaining diagnostics debt:

- CLI status paths, some external smoke-test paths, and exporter scripts still call `print` directly.
- The diagnostics API is intentionally small; it still needs structured categories, destinations, and test coverage.
- Remaining internal diagnostics should move toward structured categories and destinations while the render loop continues to split apart.
- The wavefront scheduler still uses required queue-count readbacks for control flow; that is separate from optional diagnostics and needs a scheduler redesign rather than another logging cleanup pass.

## Executive Summary

The highest-return work is to make the project less fragile before adding more rendering features:

1. Replace crash-on-input behavior with typed errors and recoverable diagnostics.
2. Reduce the giant orchestration files that currently mix resource gathering, GPU binding, render-loop control, diagnostics, and feature policy.
3. Put shader/Swift binding contracts behind named layouts or generated definitions; the current hard-coded buffer indices are too easy to break.
4. Move logging, debug readbacks, and instrumentation behind an explicit diagnostics system.
5. Add bounds validation for binary parsers and downloaded resources.
6. Clean build inputs so SwiftPM/Xcode do not carry stale/generated junk.
7. Turn print-only tests into assertion-driven regression tests with stable fixtures.

The renderer is doing serious work, but the code currently relies on institutional memory. That is how bugs get tenure.

## Priority Findings

### P0 - Fix First

#### 1. User-controlled input can terminate the process

Evidence:
- Status: first batch addressed on 2026-05-13. `SceneBuilder`, `ImageInfiniteLight`, `FunctionIntegrator`, and `WavefrontRenderLoop` no longer terminate for the audited sampler/function/image-light cases.
- `SceneBuilder` now warns and falls back for unsupported sampler randomization, excessive PMJ samples, conflicting image-light parameters, and unknown function integrator names.
- `ImageInfiniteLight` now falls back to a 1x1 white environment for unreadable, non-square, empty, or invalid-pixel image maps.
- `FunctionIntegrator` now falls back to `step` for unknown function names and warns instead of terminating on a Sobol sampler mismatch.
- `WavefrontRenderLoop` now creates a white fallback texture when reloading an image infinite light texture fails after CPU pixels were freed.
- `RGBToSpectrumTable` now validates its bundled binary payload and degrades to a grayscale spectrum fallback if the app resource is missing or unreadable.
- `LoopSubdivision` now validates malformed topology and handles unused vertices without process termination.
- `Texture<T>.evaluate` now returns typed Float/Spectrum fallback values instead of terminating if the base texture type is evaluated.
- `SampledValues` now clamps invalid dynamic component access instead of terminating through `preconditionFailure`.
- 2026-05-22 follow-up: glTF optional references, PBRT/PLY numeric scanners, Loom instance-prototype recovery, renderer-adjacent BSDF/shape helpers, raw Swift upload buffers, and `LightBVH` build/flattening were hardened against the next audited force-unwrap/raw-pointer batch.
- 2026-05-22 ArchitectKit follow-up: oversized OBJ/glTF/GLB/MTL inputs are rejected before reads, OBJ/MTL parsing now streams lines with per-line caps, active missing glTF geometry/instancing buffers, missing OBJ/glTF material textures, and escaped OBJ/glTF resource paths are reported as asset references/warnings, escaped texture paths are confined again during core-render handoff, and malformed Draco preview payloads, negative glTF accessor counts, negative/overflowing buffer-view ranges, and bounds-only fallback previews now use safe proxy/empty behavior instead of constructing unchecked Swift ranges/arrays or claiming exact geometry from user JSON.
- Current scan status on 2026-05-22: `rg -n "as!|URL\\(string: filename\\)!|fatalError|preconditionFailure|try!|makeCommandBuffer\\(\\)!|makeComputeCommandEncoder\\(\\)!|makeBlitCommandEncoder\\(\\)!" Sources/mac_pbrt --glob '*.swift'` returns no matches. A second targeted scan for the recently removed optional unwraps (`baseAddress!`, `type!`, `n0!`, `uv0!`, `closest!`, `width.last!`, `defaultOutputFilename!`, `v.child!`, `node.left!`, `node.right!`, `lightBuffer!`) also returns no matches. The remaining broad `!` text inventory under `Sources/mac_pbrt` is now CLI error-message punctuation and a parser comment, not Swift force unwraps.

Why it matters:
- A malformed scene, unsupported PBRT option, or inconvenient texture should not crash the GUI or CLI.
- These are not programmer-contract violations; they are scene/resource validation failures.

Action:
- Keep the fallback behavior covered by `Tests/mac_pbrtTests/UserInputRecoveryTests.swift`.
- Keep malformed spectral-table coverage in `Tests/mac_pbrtTests/SpectralTests.swift`.
- Keep malformed subdivision coverage in `Tests/mac_pbrtTests/LoopSubdivisionTests.swift`.
- Keep malformed LightBVH flattening coverage in `Tests/mac_pbrtTests/LightBVHTests.swift`.
- Keep ArchitectKit oversized-input, escaped-resource, renderer-handoff, and malformed glTF/Draco coverage in `Tests/RayLoom_ArchitectKitTests/ArchitecturalSceneImportTests.swift` and `Tests/RayLoom_ArchitectKitTests/ArchitecturalRendererBridgeTests.swift`.
- Keep base texture fallback coverage in `Tests/mac_pbrtTests/TextureTests.swift`.
- Continue the broader audit for remaining user-controlled `fatalError` paths outside this first batch, especially binary parsers, resource loaders, and render setup.
- Longer term, introduce `SceneBuildError`, `RenderSetupError`, and `ImageLightError` so the app can choose between strict failure and permissive fallback instead of relying only on warning logs.

#### 2. Binary parsing trusts file internals too much

Evidence:
- Status: addressed for the audited loaders on 2026-05-13.
- `BSDFLoader` now uses checked binary reads, validates dtype/rank/shape/offsets, rejects impossible shape products, and reads float arrays only after file-bounds validation.
- `Tests/mac_pbrtTests/BSDFLoaderTests.swift` covers a minimal valid tensor file plus truncated directory, unsupported dtype, out-of-bounds offset, and huge-shape cases.
- `BufferResolver` and `GlbReader` now use `loadUnaligned` after explicit bounds checks instead of force-unwrapped base pointers, and accessor/chunk overflow cases are covered by `Tests/mac_pbrtTests/GltfBinaryReaderTests.swift`.
- Sparse glTF accessors now use typed sparse index/value schema, apply checked sparse overrides for float and scalar accessors, reject out-of-range sparse target indices, and reject negative accessor counts.

Why it matters:
- The RGL/material database path downloads binary files. A partial cache file, corrupted download, or malicious file can crash the process.

Action:
- Keep expanding malformed `.glb`/buffer-view fixtures as importer features grow. Sparse accessors, basic ArchitectKit Draco/buffer-view paths, oversized OBJ rejection, chunked OBJ streaming, active missing glTF geometry/instancing buffer warnings, missing OBJ/glTF material texture warnings, escaped OBJ/glTF resource paths, interleaved glTF stride handling, bounds-box proxy fidelity labeling, and escaped texture handoff now have first-pass coverage. Importer file IO is isolated behind `ArchitecturalImportFileIO`, GLB container parsing lives in `GLBContainerReader`, active glTF buffer-reference discovery lives in `GltfReferencedBufferCollector`, glTF material preview/name/glass discovery lives in `GltfMaterialCollector`, glTF object-preview collection and triangle counting live in `GltfObjectCollector`/`GltfTriangleCounter`, glTF punctual-light previews live in `GltfLightCollector`, glTF texture slot/reference discovery lives in `GltfTextureReferenceCollector`, glTF scene topology/visibility lives in `GltfSceneTopology`/`GltfNodeVisibility`, resource resolution/reference reporting is isolated behind `ArchitecturalImportAssetResolver`, OBJ parsing lives in `OBJSceneSummarizer`, and MTL parsing lives in `MTLMaterialReader`; glTF JSON summarizer extraction still needs work.
- Consider extracting the checked little-endian readers into a shared `BinaryDataReader` once a third parser needs the same pattern.

#### 3. Measured BRDF GPU dedup key can collapse distinct materials

Evidence:
- Status: addressed for GPU registration on 2026-05-13.
- `WavefrontIntegrator.registerMeasuredBRDF` previously keyed datasets by counts/dimensions only, which was moved during the integrator split to `Sources/mac_pbrt/Core/Metal/WavefrontMaterialUpload.swift`.

Why it matters:
- Many materials share tensor dimensions. They can be incorrectly treated as the same GPU BRDF.

Action:
- GPU registration now keys `MeasuredMaterial` entries by normalized source identity plus a content signature derived from all measured tensor arrays and dimensions.
- `Tests/mac_pbrtTests/MeasuredBRDFDedupTests.swift` covers identical tensor shapes with different contents and identical content from different source paths.
- Longer-term catalog work can still promote source identity into `BSDFData` if measured materials need to be tracked independently of `MeasuredMaterial`.

### P1 - High-Impact Cleanup

#### 4. `WavefrontIntegrator.swift` is doing too much

Evidence:
- Status: structural split completed enough to make the facade real on 2026-05-13. `WavefrontIntegrator.swift` is down to 251 lines, with support/cache types, buffer-pool logic, render utilities, texture upload, material upload, scene resource collection, film readback, and the render loop moved into focused files.
- It still owns GPU context setup, memory pools, texture caching, primitive collection orchestration, render-loop scheduling, debug counters, denoiser orchestration, output readback, and diagnostics.
- Medium upload has been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`; scene-light conversion, emissive triangle extraction, and light buffer/PMF/CDF/LightBVH upload have been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`; collected scene buffer upload and top-level AS assembly have been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontSceneResources.swift`. The render loop still binds many kernels manually and remains oversized at 1,113 lines.

Why it matters:
- Every feature lands in the same file. This makes regressions hard to isolate and discourages tests.

Action:
- Split into:
  - `GPUSceneBuilder`
  - `GPUResourceBinder`
  - `WavefrontRenderLoop`
  - `GPUMaterialUploader`
  - `GPUMediumUploader`
  - `GPUTextureTable`
  - `RenderDiagnostics`
- Keep `WavefrontIntegrator` as a facade.
- Next split should continue moving kernel binding layouts behind named constants and then peel render-loop helper closures out of `WavefrontRenderLoop.swift`.

#### 5. Hard-coded Metal binding contracts are brittle

Evidence:
- Status: first Swift-side binding-constant pass started on 2026-05-15 for `WavefrontRenderLoop.swift` and `SPPMIntegrator.swift`; direct numeric binding indices in those files have been replaced with named constants. Metal kernel entry-point strings used by the Wavefront/SPPM setup path are also centralized and checked against shader sources. Reusable parser-backed tests now verify representative Swift constants against actual Metal signature annotations, and `check_shader_contracts.sh` exposes those tests as a named local/CI gate. This covers ray generation, active-ray compaction, queued intersection, null-boundary continuation, escaped-ray handling, emissive-hit handling, surface-hit compaction, standard material shade passes, measured-BRDF shade pass, medium ray compaction/processing, shadow tracing, shadow accumulation, primary AOV capture, denoiser input/output, SPPM visible-point generation, BDPT visible-point connection, SPPM hash-grid build, photon tracing, SPPM statistics update, material texture slots, medium texture slots, and environment texture slots.
- `shade_surface_measured` declares 31 buffer slots plus texture slots: `Sources/mac_pbrt/Shaders/KernelsMeasuredBRDF.metalh:593`.
- Swift binds matching magic indices by hand: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4387`.
- `Kernels.metal` has many kernels with independent numeric binding layouts; examples start at `Sources/mac_pbrt/Shaders/Kernels.metal:23`, `Sources/mac_pbrt/Shaders/Kernels.metal:132`, `Sources/mac_pbrt/Shaders/Kernels.metal:341`, and `Sources/mac_pbrt/Shaders/Kernels.metal:1666`.

Why it matters:
- One index shift can compile and still render nonsense.

Action:
- Continue defining binding enums/constants, prioritizing remaining duplicated layouts and high-risk light/shadow kernels.
- Generate both Swift and Metal constants from one source if possible; the current Swift constants are an incremental guardrail, not the final answer.
- Prefer Metal argument buffers for large repeated resource groups.
- Expand validation tests that check Swift-side constants against shader layout constants.

#### 6. Production render path has unconditional debug logging and readbacks

Evidence:
- Status: further addressed on 2026-05-14 by routing direct `WavefrontRenderLoop` status/debug output through `DiagnosticsLogger`.
- Status: further addressed by adding `GPU_RENDER_OPTION_GPU_DIAGNOSTICS`; medium/material shader diagnostic counters now increment only when GPU debug readbacks are explicitly enabled.
- Status: follow-up cleanup moved GPU render-option packing to `GPURenderOptions`; the Swift constants are tested against the Metal constants so diagnostics and sampler flags cannot silently drift.
- Earlier cleanup added `RendererDiagnosticsOptions`, gated the worst `WavefrontIntegrator` hot-path logs/readbacks, and migrated `SceneBuilder`, `Parser`, `MIPMap`, `BSDFLoader`, `SPPMIntegrator`, and `GPUBDPTIntegrator` to `DiagnosticsLogger`.
- `WavefrontRenderLoop.swift` now has no direct `print(` calls.
- ContentView and CLI still have user-facing status prints and duplicate render policy.

Why it matters:
- Console IO and CPU readbacks are slow.
- Debug output makes real errors harder to see.

Action:
- Continue migrating direct `print` calls to `DiagnosticsLogger`, but separate user-facing CLI output from internal diagnostics before swinging the axe.
- Add diagnostics categories for render, import, memory, GPU resources, and UI.
- Keep `DiagnosticsTests` covering environment parsing and no-artifact-by-default behavior as new toggles are added.
- Keep debug artifact writes behind `DiagnosticsLogger.debugArtifactURL(named:)` so future artifacts inherit the explicit directory and filename sanitization behavior.

#### 7. MetalContext is not actually shared

Evidence:
- Status: addressed on 2026-05-13.
- `MetalContext.shared()` previously constructed a new `MetalContext` every call. It now caches the first successfully created context behind a small locked storage object.

Why it matters:
- Pipeline/library/device setup can be repeated unnecessarily.
- The name `shared()` lies, which is worse than being merely inefficient.

Action:
- Keep production code on `MetalContext.shared()`.
- Use `MetalContext.makeForTesting()` only when a test or benchmark needs an isolated context.
- `Tests/mac_pbrtTests/MetalContextTests.swift` verifies shared identity when Metal and the shader library are available, and skips cleanly on hosts that cannot initialize Metal.

#### 8. UI and CLI duplicate render policy

Evidence:
- Status: second pass done. `RenderConfigurationResolver` now owns GUI/CLI camera resolution lookup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth clamping, GPU-camera approximation policy, setup warning generation, shared texture-upload warning extraction, and post-render completion reporting. `ResolvedRenderSetup` bundles the core scene + user override setup consumed by both GUI and CLI. `RenderOutputWriter` now owns shared image encoding. Sampler override construction now covers the same supported sampler families that the UI advertises, including `pmj02bn`, `paddedsobol`, and `zsobol`, and `RenderSamplerOverride` / `RenderIntegratorOverride` keep Settings picker labels/tags in the same source as resolver parsing.
- Remaining caller-specific differences are now mostly presentation and lifecycle concerns: CLI prints selected integrator names and build-only status, while the GUI wires denoiser state and user-facing failure/status updates. Realistic-camera GPU approximation warnings now surface in the GUI warning list instead of only going to diagnostics logs, and the status-bar warning count now opens a selectable warning popover instead of relying only on hover help.

Why it matters:
- Fixes to integrator policy, sampler overrides, camera approximation warnings, and film setup can drift.

Action:
- Continue expanding render-session boundaries only where they remove real duplicated behavior. The remaining work is fuller fallback reports and moving task lifetime out of `ContentViewRendering`; the first fixture-facing metadata/setup validation now lives in the render fixture harness, the first explicit categorized GUI warning surface is in the status bar, lifecycle state is owned by `RenderSessionController`, scene preparation is owned by `RenderScenePreparation`, setup is owned by `RenderIntegratorSetup`, execution is owned by `RenderExecution`, failure presentation is owned by `RenderTaskFailurePresentation`, final output is owned by `RenderFinalization`, and completion warnings now preserve/summarize camera, film, and texture fallback categories.

#### 9. Global mutable caches are scattered and manually managed

Evidence:
- Status: the audited `nonisolated(unsafe)` cache state under `Sources/mac_pbrt` was removed on 2026-05-15.
- `MIPMap` now owns CPU texture cache state through `MIPMapCPUCache`.
- `BSDFLoader` now owns measured-BSDF cache state through an explicit locked cache type.
- `Spectrum` SPD loading now owns its cache through `SPDFileCache`.
- `MaterialNormalMapStore` now wraps normal-map associations in an explicit locked store.
- `SceneBuilder` implicit-alpha detection now uses an explicit locked cache type.

Why it matters:
- Memory pressure handling is inconsistent.
- Swift concurrency warnings were being dodged rather than solved; the current source scan now has no `nonisolated(unsafe)` matches under `Sources/mac_pbrt`.

Action:
- Create a `ResourceCacheManager` with explicit budgets and purge hooks.
- Keep shared cache state behind explicit owners rather than file-level dictionaries.
- Make tests clear caches in setup/teardown when they rely on shared state.

### P2 - Important but Less Urgent

#### 10. SwiftPM build inputs are messy

Evidence:
- Status: hygiene guard added on 2026-05-14 after the first cleanup pass on 2026-05-13.
- Removed tracked generated Python bytecode from `Sources/mac_pbrt/Resources/__pycache__/`.
- Removed tracked shader scratch file `Sources/mac_pbrt/Shaders/Kernels.metal.test`.
- `.gitignore`, `Package.swift`, and `project.yml` now exclude `__pycache__`, `*.pyc`, and `*.metal.test` from future source/package input churn.
- `.gitignore` now also covers generic `*.log` files and root `tmp/`.
- `tools/maintenance/check_repo_hygiene.sh` now passes after the generated/local artifact cleanup.
- `tools/maintenance/check_git_submodules.sh` now verifies gitlinks and `.gitmodules` stay in sync.
- `tools/maintenance/check_draco_dependency.sh` now validates the expected `ThirdParty/draco-install` headers and static library.
- `tools/maintenance/bootstrap_draco.sh --clean` now rebuilds `ThirdParty/draco-install` from `ThirdParty/draco-src`.
- `ThirdParty/draco-build` is ignored so the local CMake build tree does not become source input.
- `tools/maintenance/preflight.sh --strict-hygiene` now passes locally and should be treated as the release preflight.

Why it matters:
- Build warnings become background noise.
- Generated artifacts make packaging less deterministic.

Action:
- Move shader refactor scripts to `tools/`.
- Keep package/project excludes reviewed whenever source generators are added.
- Wire `tools/maintenance/preflight.sh --strict-hygiene` into CI.
- Decide whether the tracked legacy `tmp/` fixture tree should move under `Tests/Fixtures`, be regenerated on demand, or be deleted.
- Keep `.gitmodules` and gitlinks reviewed together whenever reference repositories are added, removed, or replaced.
- Replace the local Draco unsafe flags with a better dependency policy when practical: binary target, source package/submodule, or CI bootstrap using `tools/maintenance/bootstrap_draco.sh --clean`.
- Use `tools/maintenance/preflight.sh` as the local stabilization check and `tools/maintenance/preflight.sh --strict-hygiene` as the release check.

#### 11. Tests include smoke tests with weak assertions and local fixtures

Evidence:
- Status: the audited `RenderTests` and `PLYParserTests` personal-path skips were replaced with checked-in fixtures on 2026-05-15. `tools/maintenance/check_portable_test_fixtures.sh` now guards production sources/tests/config against personal absolute paths and XCTest external-fixture skips.
- Status: quadric bounds/intersection/BVH tests now assert concrete bounds and hit distances instead of printing them.
- Several tests print substantial diagnostic output.

Why it matters:
- CI cannot catch regressions if tests silently skip or only print.

Action:
- Move small `.pbrt`, `.gltf`, `.ply`, `.bsdf`, and image fixtures into `Tests/Fixtures`.
- Continue replacing print-only tests with numeric assertions; the quadric smoke tests are now covered.
- Add one CPU-only test suite and one GPU-required suite with explicit availability checks.

#### 12. The app target and Swift package are tightly coupled

Evidence:
- `Package.swift` declares an executable target that includes AppKit/SwiftUI app files and resources: `Package.swift:12`.
- CLI logic and GUI app entry are in the same target: `Sources/mac_pbrt/mac_pbrtApp.swift:62`.

Why it matters:
- Core renderer tests pay for app dependencies.
- It is harder to reuse the renderer as a library.

Action:
- Split into targets:
  - `RayloomCore`
  - `RayloomGPU`
  - `RayloomImport`
  - `RayloomApp`
  - `rayloom-cli`
- Keep tests mostly against the library targets.

#### 13. `ContentView.swift` is a view, controller, importer, render coordinator, and file manager

Evidence:
- Status: first structural split completed on 2026-05-13. `ContentView.swift` is down to 446 lines; file actions, preview actions, rendering setup, security-scoped access, scene parsing/stat helpers, save-panel delegate, and About UI now live in focused files under `Sources/mac_pbrt/Views/`.
- The split started mechanically. The rendering path now has `RenderSessionController` for render-only lifecycle state, `RenderScenePreparation` for cached/parsed/fallback scene preparation, `RenderIntegratorSetup` for setup/integrator construction, `RenderExecution` for progress/cancellation/completion-report execution, `RenderTaskFailurePresentation` for failure/status text, and `RenderFinalization` for diagnostics/output/final image creation, but the detached render task body still coordinates task lifetime.
- Scene parsing now lives in `Sources/mac_pbrt/Views/ContentViewSceneHelpers.swift:22`.
- Render configuration now starts in `Sources/mac_pbrt/Views/ContentViewRendering.swift:8`, scene preparation starts in `Sources/mac_pbrt/Views/RenderScenePreparation.swift:1`, integrator setup starts in `Sources/mac_pbrt/Views/RenderIntegratorSetup.swift:1`, render execution starts in `Sources/mac_pbrt/Views/RenderExecution.swift:1`, failure presentation starts in `Sources/mac_pbrt/Views/RenderTaskFailurePresentation.swift:1`, render finalization starts in `Sources/mac_pbrt/Views/RenderFinalization.swift:1`, and render-session state lives in `Sources/mac_pbrt/Views/RenderSessionController.swift:1`.

Why it matters:
- SwiftUI state bugs will be hard to diagnose.
- UI changes risk render behavior changes.

Action:
- Extract:
  - `SceneDocumentController`
  - `RenderSessionController`
  - `SceneImportCoordinator`
  - `ExportCoordinator`
- Keep `ContentView` mostly declarative.
- Next pass should either move the remaining task lifetime wrapper into a coordinator or pivot back to renderer correctness fixtures; the latter is probably higher production-readiness value now.

#### 14. Texture loading does synchronous UI-era image decoding in core code

Evidence:
- `MIPMap` loads via `NSImage(contentsOf:)`: `Sources/mac_pbrt/Core/MIPMap.swift:164`.
- Status: URL construction force unwrap addressed on 2026-05-15. Invalid URL strings now log a warning and use fallback texture data.
- Status: interpolation runtime casts addressed on 2026-05-15. `MIPMap` now constrains sample types through `MIPMapSample`.

Why it matters:
- `NSImage` is convenient but not a great core renderer dependency.
- Remote URL strings should not be force-unwrapped.

Action:
- Use `CGImageSource`/ImageIO in a renderer image loader.
- Return typed errors for invalid URLs.
- Keep AppKit image types at the app boundary.

#### 15. Shader code has duplication and generated-looking leftovers

Evidence:
- `Kernels.metal` is 7,851 lines and includes many kernels plus comments about split/refactor work.
- `KernelsLightMediaBDPT.metalh` is 2,840 lines and includes light sampling, spectra, media, BDPT, area lights, MIS, and geometry helpers.
- Status: first packaging cleanup completed on 2026-05-13. Shader refactor scripts now live in `tools/shaders/` instead of `Sources/mac_pbrt/Shaders/scripts/`.

Why it matters:
- Shader regressions are hard to isolate.
- Repeated helper definitions and long files increase compile/debug cost.
- Maintenance scripts should not ship in the app bundle.

Action:
- Split shader headers by domain:
  - `Spectral.metalh`
  - `LightSampling.metalh`
  - `MediumSampling.metalh`
  - `BSDFSampling.metalh`
  - `BDPTMIS.metalh`
  - `MeasuredBRDF.metalh`
- Keep generated tables separate and clearly generated.
- Keep shader maintenance scripts in `tools/shaders` or another non-runtime tools directory.

#### 16. Texture and medium slot limits are hard-coded and user-visible

Evidence:
- Material textures bind up to 127 slots and use texture index 127 for environment map: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4077`, `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4415`, `Sources/mac_pbrt/Shaders/KernelsMeasuredBRDF.metalh:608`.
- Medium kernels bind only 8 grid textures, with warnings in `WavefrontIntegrator`: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:2933`.

Why it matters:
- Scenes can silently degrade if texture references exceed slots.
- The fixed table design will fight larger glTF/Blender scenes.

Action:
- Move material textures and medium grids to argument buffers or texture arrays where possible.
- Fail or mark materials explicitly when texture slots are unavailable; do not let them sample fallback data silently.

#### 17. Silent fallbacks make correctness hard to reason about

Evidence:
- Unknown materials can fall back to gray matte: `Sources/mac_pbrt/Core/SceneBuilder.swift:1032`.
- Missing named materials resolve to fallback materials: `Sources/mac_pbrt/Core/SceneBuilder.swift:2827`.
- Film types accept unsupported outputs with RGB fallback warning: `Sources/mac_pbrt/Core/Scene.swift:39`.
- Docs track many parity caveats and fallback behaviors in `docs/PBRT_GPU_PARITY_FIRST_PRINCIPLES.md`.

Why it matters:
- A render can look "reasonable" while being materially wrong.

Action:
- Add a render/import "strict mode" that turns fallbacks into errors.
- Emit a structured fallback report with counts by category.
- Surface fallback badges in the GUI inspector.

## Quick Wins

These are small enough to do without a grand refactor:

1. Remove `__pycache__` and `Kernels.metal.test` from production source inputs. Done on 2026-05-13.
2. Continue gating render debug prints behind the diagnostics system. WavefrontRenderLoop direct prints are done on 2026-05-14.
3. Replace `MetalContext.shared()` with a real singleton or rename it. Done on 2026-05-13.
4. Convert sampler `fatalError` branches to thrown scene-build errors. First user-input batch done on 2026-05-13.
5. Add bounds checks to `BSDFLoader.readFloats`. Done on 2026-05-13.
6. Fix measured BRDF dedup key. Done on 2026-05-13.
7. Replace the measured-material light loop with direct indexing. Done on 2026-05-15.
8. Add a `Logger` wrapper and stop calling `print` from core code. Done for Swift app/library code on 2026-05-15; `check_no_core_prints.sh` now gates regressions while preserving user-facing CLI output.
9. Move hard-coded `/tmp` and `/Users/...` paths into fixtures or config. Current status: production sources/tests/config now have a portable fixture guard; maintenance and shader helper scripts resolve paths from the repo root; manual probes require explicit `RAYLOOM_MANUAL_*` external inputs; the GUI/CLI default render output now uses `RenderOutputWriter.defaultOutputURL` instead of duplicated `/tmp/output.png` literals.
10. Continue expanding shared render-session policy only where it removes duplicated behavior. The first fixture-facing setup validation, categorized GUI warning popover, lifecycle helper pass, typed/category-summarized completion warnings, GUI render-session owner object, GUI scene-preparation helper, GUI integrator-setup helper, GUI execution helper, GUI failure-presentation helper, and GUI finalization helper are done; next useful targets are fuller fallback reports and, more importantly, renderer correctness fixtures.

## Suggested Work Plan

### Week 1: Stabilize

- Done: replace the first crash-on-input fatal errors in `SceneBuilder`, `ImageInfiniteLight`, and `Integrator`.
- Done: add checked binary readers for `.bsdf` and GLB/glTF buffers.
- Done: remove direct `WavefrontRenderLoop` logging.
- Done: clean the first build inputs and update `.gitignore`.
- Done: remove local generated artifacts and make strict preflight pass.
- Done: add the strict preflight check to CI.
- Done: add the `RayLoom_Architect` Xcode Release app build to CI.
- Done: add the Metal shader compile check to CI.
- Done: add the first scene fixture import job to CI.
- Done: add the first image-output smoke render to CI.
- Done: make the smoke render assert bounded decoded image-content metrics.
- Done: add the first checked-in render fixture metric comparison to CI.
- Done: add a second render fixture that exercises direct lighting and material color.
- Done: teach the render fixture metric harness to compile a temporary Metal shader library and run GPU `path` fixtures.
- Done: add a tiny GPU white-hair mesh render fixture with bounded neutral-channel metrics.
- Done: add a tiny CPU native-curve render fixture with bounded image metrics; this covers parser/curve geometry behavior. Done: add tiny GPU emissive and direct-lit diffuse analytic-curve fixtures with bounded image metrics; these cover native analytic curve visibility and direct-light visibility, not full representative bunny-fur convergence.
- Done: add a tiny GPU emissive-triangle render fixture with bounded neutral-channel metrics.
- Done: add a tiny GPU uniform infinite-light render fixture with bounded image metrics.
- Done: add tiny GPU uniform-grid and RGB-grid medium emission fixtures with bounded image metrics after fixing grid `Le` accumulation order against PBRT v4's medium-emission estimator.
- Done: make the render fixture metric harness accept absolute `RENDER_FIXTURE_DIR` overrides for temporary or out-of-tree fixture probes.
- Done: front-load render fixture scene/metrics pairing and required-metadata validation before expensive render fixture builds.
- Done: extract the first shared `RenderConfigurationResolver` / `RenderOutputWriter` path so GUI and CLI no longer maintain separate output/film/integrator-construction/integrator-display/sampler/camera-resolution/camera-warning/completion-report policy.
- Done: make the GUI status-bar warning count clickable and show selectable render warning details in a popover.
- Done: centralize the first GUI render-session lifecycle mutations for startup, cancellation, progress/preview updates, and finish paths behind small helpers.
- Done: preserve camera-vs-film-vs-texture warning categories in `RenderCompletionReport`, summarize finished-render warnings by category, carry the categories through the GUI warning popover, and route film RGB-output fallback through the same completion-report warning path while keeping existing CLI warning messages stable.
- Done: add checked-in albedo-texture, bump-texture, normal-texture, and film-output warning fixtures so CLI warning coverage includes multiple texture load failures plus film RGB-output fallback warnings.
- Done: add `Tests/Fixtures/render/warning_fixtures.tsv` as the single manifest for warning-only render fixtures; the warning check validates manifest shape, duplicate entries, scene existence, warning-only ownership, and `_warning.pbrt` coverage before rendering those scenes, while the render-metric check skips them by manifest instead of by hard-coded duplicate lists.
- Done: clean the current generated `.DS_Store` / Python bytecode cache artifacts from release-checked paths and tighten `check_repo_hygiene.sh` so `__pycache__` failures report the cache directory once instead of every child `.pyc`.
- Done: add `tools/maintenance/check_legacy_tmp_policy.sh` and wire it into preflight. The legacy tracked `tmp/` payload remains a known content-policy problem, but ignored/untracked files under `tmp/` now fail the local release gate instead of silently accumulating.
- Done: replace personal absolute paths in `docs/blender-import-test-scenes.md` with repo-relative legacy paths or explicit manual-scene environment-variable guidance, and add `tools/maintenance/check_docs_personal_paths.sh` to preflight so this machine's home path does not leak back into docs/policy files.
- Done: add `tools/maintenance/check_maintenance_script_modes.sh` to preflight so newly added maintenance shell checks cannot silently lose executable bits and break direct CI/preflight invocation.
- Done: add `tools/maintenance/check_maintenance_shell_syntax.sh` to preflight so maintenance shell syntax errors fail before longer build/render checks start.
- Done: add `tools/maintenance/check_maintenance_shell_contracts.sh` to preflight so maintenance shell scripts keep the standard bash shebang and `set -euo pipefail` contract.
- Done: add `tools/maintenance/check_maintenance_docs.sh` to preflight so new `check_*.sh` maintenance checks must be listed in `tools/maintenance/README.md` instead of becoming invisible local lore.
- Done: add `tools/maintenance/check_draco_bootstrap_policy.sh` to preflight so the current local Draco dependency policy stays consistent across SwiftPM flags, the Draco source submodule, bootstrap/dependency scripts, dependency docs, and CI bootstrap steps. This is a guardrail, not the final replacement for the unsafe-flag dependency model.
- Done: centralize render warning category display order and labels on `RenderCompletionReport.Warning.Kind` so completion summaries and GUI warning sections share one policy.
- Done: introduce `RenderSessionController` so GUI render progress, rendering status, completion warnings, start time, and cancellation token have a focused owner instead of living as scattered `ContentView` state; `RenderSessionControllerTests` now pins the basic lifecycle contract.
- Done: introduce `RenderScenePreparation` so cached parse reuse, selected scene parsing/Blender conversion, fallback scene construction, and import metadata propagation are no longer embedded in the render task body; `RenderScenePreparationTests` cover fallback preparation and cached edited-camera reuse.
- Done: introduce `RenderFinalization` so GUI diagnostics summary text, optional debug artifacts, default output writing, and final preview image creation are no longer embedded in the render task body; `RenderFinalizationTests` cover diagnostics summary fields.
- Done: introduce `RenderIntegratorSetup` so shared setup resolution, setup diagnostics, integrator construction, and Wavefront denoiser wiring are no longer embedded in the render task body; `RenderIntegratorSetupTests` cover CPU integrator setup and resolved film policy.
- Done: introduce `RenderExecution` so progress-preview throttling, cancellation closure plumbing, and completion-report creation are no longer embedded in the render task body; `RenderExecutionTests` cover progress forwarding, cancellation propagation, first-positive-progress preview capture, and throttling of non-initial preview updates.
- Done: introduce `RenderTaskFailurePresentation` so render failure/cancellation/no-geometry/GPU setup status policy is explicit and covered by tests.
- Next: continue with renderer-contract fixtures where they can assert correct behavior. The direct-lit diffuse GPU analytic curve path, rough-dielectric glass sphere path, image environment-map output, homogeneous medium emission, uniform/RGB-grid medium emission, homogeneous/uniform-grid/RGB-grid/cloud camera-medium attenuation paths, first early-preview/progress contract, and generated minimal/multi-angle/larger-angular measured-BSDF render paths now have passing tests; the next high-value contracts are real RGL measured materials, richer volumetric parity cases, and bunny-fur performance traces.

### Week 2: Make Contracts Explicit

- In progress: introduce Swift/shader binding constants.
- In progress: add tests for binding layout assumptions.
- Fix texture/medium slot warnings to produce structured fallback reports.
- Add strict mode for import/render.

### Week 3: Split the Biggest Files

- Extract resource upload and render-loop orchestration from `WavefrontIntegrator`.
- Continue extracting render task orchestration from `ContentView` only where it removes real behavior risk; render-session state, scene preparation, integrator setup, render execution, failure presentation, and finalization now have focused owners, so further UI slicing is lower value than renderer correctness coverage.
- Continue reducing `ArchitectWorkspaceView.swift` by extracting workspace actions/controllers; the view-only split is complete enough that further gains should come from boundaries, not just more files.
- Split shader helpers by domain.

### Week 4: Regression Safety

- Add stable fixture scenes and image comparison tests.
- Replace print-only tests with assertions.
- Create GPU-required test markers and CPU-only CI-safe tests.
- Add corrupt binary fixture tests.

## Proposed Ownership Slices

- **Core parsing and scene build:** `Parser`, `SceneBuilder`, `ImageInfiniteLight`, `BSDFLoader`, `BufferResolver`.
- **GPU runtime:** `WavefrontIntegrator`, `SPPMIntegrator`, `MetalContext`, `GPUTypes`, shader binding contracts.
- **Shader modularity:** `Kernels.metal`, `KernelsCore.metalh`, `KernelsLightMediaBDPT.metalh`, measured/layered helpers.
- **App architecture:** `ContentView`, CLI entrypoint, render/session coordinators.
- **Tests and build hygiene:** `Package.swift`, test fixtures, `.gitignore`, resource exclusions.

## Closing Assessment

The codebase is not doomed; it is just carrying too much bravery in places where boring engineering would be kinder. The renderer will become much easier to extend once scene/resource errors are recoverable, debug behavior is intentional, GPU binding contracts are explicit, and the giant orchestration files are broken into modules with names that say what they do.
