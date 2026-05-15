# mac_pbrt Code Quality Audit

Date: 2026-05-13

Reviewer stance: grumpy senior developer. The renderer is ambitious and has a lot of good technical work in it, but the codebase is carrying too much prototype-grade scaffolding in production paths. The main concerns are not one isolated subsystem; they repeat across Swift, Metal, UI, importers, and tests.

## Full Assessment - 2026-05-14

Added a fresh production-readiness assessment at `docs/SOURCE_CODE_QUALITY_ASSESSMENT_2026-05-14.md`.

Headline: the package compile blocker found in the assessment has been fixed, and the declared SwiftPM package is now locally green under `tools/maintenance/preflight.sh --strict-hygiene`. The codebase is still not production-ready because dependency policy, remaining monoliths, `WavefrontRenderLoop` debt, unsafe global caches, force-crash paths, and Swift/Metal binding-contract risk still need hardening.

Current production-readiness read: improving, but not production-ready. The local build/test/preflight story is much stronger and the worst crash/logging/resource-lifetime issues are being paid down, but production quality still requires typed render setup failures instead of silent early returns, stronger renderer-correctness fixtures, a CI-ready dependency policy, and explicit Swift/Metal binding contracts.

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
- Added `Tests/Fixtures/render/missing_texture_warning.pbrt`, a hidden CLI `--build-only` mode for Wavefront GPU resource setup, `tools/maintenance/check_render_warnings.sh`, and a CI job that verifies a missing image texture produces a user-facing render warning naming the missing file.
- Fixed a Wavefront command-encoder ordering bug in the ray-generation pass: the sample-clear blit encoder is now ended before creating the ray-generation compute encoder. The release CLI missing-texture fixture now completes a full Wavefront render, emits the texture warning, and writes a PNG.
- Investigated the bunny-fur Release-app crash report from 2026-05-15. The fatal thread matches the same Metal encoder-ordering bug in the previously launched app bundle; the current source has the encoder-order fix and needs a fresh Release rebuild before re-testing.
- Reduced fur-scene render-start pressure from UI background work: starting a render now cancels the scene-graph build task, and the scene graph no longer tessellates `Curve` shapes just to display area metadata. Curve area in the inspector is now a cheap approximation instead of allocating a temporary triangle mesh for every strand.
- Improved Wavefront render utilization for fur/heavy scenes: the GPU film buffer now accumulates across samples, CPU film readback folds deltas instead of re-adding full cumulative radiance, GUI readbacks are throttled when the denoiser is off, and ray generation no longer performs an avoidable CPU wait before the bounce loop.
- `WavefrontRenderLoop.swift` is now 1,083 lines. This is a useful reduction, but the file is still too large and still owns too much render orchestration.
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
- Added `Tests/Fixtures/render/white_hair_mesh.pbrt` and bounded neutral-channel metrics as a tiny GPU Wavefront hair-material render guardrail. Native analytic curve/fur fixture coverage is still missing; a minimal diffuse curve rendered black in the GPU path during this pass.
- Added `Tests/Fixtures/render/emissive_triangle.pbrt` and bounded neutral-channel metrics as a tiny GPU Wavefront emissive-triangle output guardrail.
- Added `Tests/Fixtures/render/infinite_light_sphere.pbrt` and bounded metrics as a tiny GPU Wavefront uniform infinite-light render guardrail.
- Fixed `tools/maintenance/check_render_fixture_metrics.sh` so `RENDER_FIXTURE_DIR` works with absolute paths as well as repo-relative paths. This came out of a media-fixture probe and keeps temporary renderer-contract checks from accidentally resolving under the repo root.
- Probed a tiny homogeneous-medium render fixture. It is not checked in yet because the current candidate either saturated through the infinite-light path or rendered black when reduced enough to be discriminating; media remains a renderer-contract gap that needs a better scene before becoming a guardrail.
- Added `RenderConfigurationResolver` as the shared GUI/CLI owner for camera resolution lookup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth override clamping, GPU-camera approximation policy, render setup warning generation, texture-warning extraction, and post-render completion reporting. Added `RenderOutputWriter` so GUI Save Image, GUI render output, and CLI output share PNG/EXR/HDR/TIFF encoding rules. The old duplicate GUI/CLI film, integrator, sampler, camera-warning, post-render failure/warning, and output-writing decision logic now goes through these shared helpers, with targeted regression tests including CPU integrator factory coverage, realistic-camera warning policy, completion reporting, crop-window film offsets, and PNG fallback output.
- Started turning `ContentViewRendering` from a state-reset pasteboard into a render-session coordinator: render failure, cancellation, no-geometry, GPU setup failure, and successful completion paths now go through small `finishRender` helpers instead of repeating `isRendering`/`renderCancellation`/status/warning/memory writes at every branch.
- Updated scene fixture and render fixture scripts to build the `mac_pbrt` CLI once and reuse the binary instead of invoking `swift run` for every fixture.
- Reviewed forced unwraps in user-facing/render-adjacent Swift. Removed a render-start camera force unwrap, replaced a forced EXR `UTType`, and hardened mesh simplification against malformed imported mesh indices/attribute arrays. Added `MeshSimplifierTests`.
- Reviewed Metal acceleration-structure setup. Replaced forced buffer/command encoder allocation unwraps with guarded failure paths, rejected empty instance builds, and validated triangle indices before creating GPU index buffers.
- Hardened `RayLoom_DracoBridge` against decoded count overflow and invalid decoded face indices.
- Built and launched the actual RayLoom app target (`mac_pbrt` scheme, `com.mac-pbrt.mac-pbrt`) in Release via `script/build_and_run.sh --verify`; the helper no longer points at the `RayLoom_Architect` target.
- Hardened `RGBToSpectrumTable` resource loading so a missing, truncated, or invalid `srgb_spectrum_table.bin` no longer terminates the process. Added `SpectralTests` coverage for malformed payload rejection.
- Hardened loop subdivision topology handling. Out-of-range indices, degenerate faces, and non-manifold edges now return an empty mesh instead of crashing; unused vertices no longer trip `startFace!`. Added `LoopSubdivisionTests`.
- Hardened `SPPMIntegrator` Metal setup. Dummy buffers/textures, hash-grid allocation, command buffers, and compute/blit encoders now fail through diagnostics and early return instead of force-unwrapping Metal allocation failures.
- Hardened the main `WavefrontRenderLoop` scheduler's command-buffer and compute/blit encoder creation. The audited wavefront render loop and SPPM paths now have no scanned `makeCommandBuffer()!`, `makeComputeCommandEncoder()!`, or `makeBlitCommandEncoder()!` calls.
- Hardened `MIPMap` texture sampling and URL handling. Float/Spectrum interpolation now uses a typed `MIPMapSample` constraint instead of runtime `as!` casts, and invalid remote/file URL strings now warn and fall back instead of force-unwrapping. Added `TextureTests` coverage for Spectrum filtering and invalid URL fallback.
- Hardened the base `Texture` evaluation path. `Texture<T>` is now constrained to supported sample values and returns a typed fallback with a debug diagnostic instead of terminating through an abstract-method `fatalError`. Added `TextureTests` coverage for Float and Spectrum fallbacks.
- Hardened remaining scanned non-core traps. `Vector3` invalid subscripts now clamp with a debug diagnostic instead of terminating, and AppKit-only coder initializers now fail initialization instead of calling `fatalError`.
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
- Fixed the newly declared `RayLoom_Architect` SwiftPM targets so the package no longer fails planning on empty executable/test targets.

Remaining diagnostics debt:

- CLI status paths, some external smoke-test paths, and exporter scripts still call `print` directly.
- The diagnostics API is intentionally small; it still needs structured categories, destinations, and test coverage.
- Remaining internal diagnostics should move toward structured categories and destinations while the render loop continues to split apart.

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
- Current scan status on 2026-05-15: `rg -n "as!|URL\\(string: filename\\)!|fatalError|try!|makeCommandBuffer\\(\\)!|makeComputeCommandEncoder\\(\\)!|makeBlitCommandEncoder\\(\\)!" Sources/mac_pbrt --glob '*.swift'` returns no matches.

Why it matters:
- A malformed scene, unsupported PBRT option, or inconvenient texture should not crash the GUI or CLI.
- These are not programmer-contract violations; they are scene/resource validation failures.

Action:
- Keep the fallback behavior covered by `Tests/mac_pbrtTests/UserInputRecoveryTests.swift`.
- Keep malformed spectral-table coverage in `Tests/mac_pbrtTests/SpectralTests.swift`.
- Keep malformed subdivision coverage in `Tests/mac_pbrtTests/LoopSubdivisionTests.swift`.
- Keep base texture fallback coverage in `Tests/mac_pbrtTests/TextureTests.swift`.
- Continue the broader audit for remaining user-controlled `fatalError` paths outside this first batch, especially binary parsers, resource loaders, and render setup.
- Longer term, introduce `SceneBuildError`, `RenderSetupError`, and `ImageLightError` so the app can choose between strict failure and permissive fallback instead of relying only on warning logs.

#### 2. Binary parsing trusts file internals too much

Evidence:
- Status: addressed for the audited loaders on 2026-05-13.
- `BSDFLoader` now uses checked binary reads, validates dtype/rank/shape/offsets, rejects impossible shape products, and reads float arrays only after file-bounds validation.
- `Tests/mac_pbrtTests/BSDFLoaderTests.swift` covers a minimal valid tensor file plus truncated directory, unsupported dtype, out-of-bounds offset, and huge-shape cases.
- `BufferResolver` and `GlbReader` now use `loadUnaligned` after explicit bounds checks instead of force-unwrapped base pointers, and accessor/chunk overflow cases are covered by `Tests/mac_pbrtTests/GltfBinaryReaderTests.swift`.

Why it matters:
- The RGL/material database path downloads binary files. A partial cache file, corrupted download, or malicious file can crash the process.

Action:
- Keep expanding malformed `.glb`/buffer-view fixtures as importer features grow, especially for sparse accessors and interleaved vertex formats.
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
- Medium upload has been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`; scene-light conversion, emissive triangle extraction, and light buffer/PMF/CDF/LightBVH upload have been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`; collected scene buffer upload and top-level AS assembly have been peeled out to `Sources/mac_pbrt/Core/Metal/WavefrontSceneResources.swift`. The render loop still binds many kernels manually and remains oversized at 1,083 lines.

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
- Status: first pass done. `RenderConfigurationResolver` now owns GUI/CLI camera resolution lookup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth clamping, GPU-camera approximation policy, setup warning generation, shared texture-upload warning extraction, and post-render completion reporting. `RenderOutputWriter` now owns shared image encoding.
- Remaining caller-specific differences are now mostly presentation and lifecycle concerns: CLI prints selected integrator names and build-only status, while the GUI wires denoiser state and user-facing failure/status updates. Realistic-camera GPU approximation warnings now surface in the GUI warning list instead of only going to diagnostics logs.

Why it matters:
- Fixes to integrator policy, sampler overrides, camera approximation warnings, and film setup can drift.

Action:
- Continue expanding `RenderConfigurationResolver` until scene + user overrides and fixture-facing render setup checks all flow through one shared path.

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
- The split started mechanically. The extracted files still share `ContentView` state directly, but the rendering path now has small `finishRender` helpers that centralize render teardown/status updates; this is a useful first step toward a real render-session coordinator.
- Scene parsing now lives in `Sources/mac_pbrt/Views/ContentViewSceneHelpers.swift:22`.
- Render configuration now starts in `Sources/mac_pbrt/Views/ContentViewRendering.swift:8`, with shared render teardown helpers in the same extension.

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
- Next pass should turn the new extension files into actual controller/coordinator types instead of letting them remain stateful `ContentView` extensions forever.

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
- `Kernels.metal` is 7,859 lines and includes many kernels plus comments about split/refactor work.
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
7. Replace the measured-material light loop with direct indexing.
8. Add a `Logger` wrapper and stop calling `print` from core code.
9. Move hard-coded `/tmp` and `/Users/...` paths into fixtures or config. Current status: production sources/tests/config now have a portable fixture guard; maintenance and shader helper scripts resolve paths from the repo root; manual probes require explicit `RAYLOOM_MANUAL_*` external inputs; the GUI/CLI default render output now uses `RenderOutputWriter.defaultOutputURL` instead of duplicated `/tmp/output.png` literals.
10. Continue expanding the shared `RenderConfigurationResolver` beyond the first GUI/CLI integrator/sampler/camera/output/warning policy pass, especially fixture-facing setup checks.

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
- Done: add a tiny GPU emissive-triangle render fixture with bounded neutral-channel metrics.
- Done: add a tiny GPU uniform infinite-light render fixture with bounded image metrics.
- Done: make the render fixture metric harness accept absolute `RENDER_FIXTURE_DIR` overrides for temporary or out-of-tree fixture probes.
- Done: extract the first shared `RenderConfigurationResolver` / `RenderOutputWriter` path so GUI and CLI no longer maintain separate output/film/integrator-construction/integrator-display/sampler/camera-resolution/camera-warning/completion-report policy.
- Next: decide whether image snapshots are worth the maintenance cost; otherwise continue with metric fixtures for specific renderer contracts, especially native curve/fur coverage.

### Week 2: Make Contracts Explicit

- In progress: introduce Swift/shader binding constants.
- In progress: add tests for binding layout assumptions.
- Fix texture/medium slot warnings to produce structured fallback reports.
- Add strict mode for import/render.

### Week 3: Split the Biggest Files

- Extract resource upload and render-loop orchestration from `WavefrontIntegrator`.
- Continue extracting scene parsing/render session coordination from `ContentView`; render teardown is now centralized, but parsing and task orchestration still live in the view extension.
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
