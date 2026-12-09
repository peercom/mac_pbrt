# Source Code Quality Assessment - 2026-05-14

Reviewer stance: critical but fair. Goal: production quality.

## Verdict

The codebase is not production-ready today. It is a serious renderer and app prototype with meaningful technical depth, but production quality needs a hard stabilization pass before more features land.

Current grade after the latest 2026-05-15 reassessment: B- for renderer core hygiene, B- for app-shell/render-orchestration cleanup, C+ for product engineering readiness, and C for advanced renderer correctness/performance confidence.

The strongest parts are the growing regression suite, the diagnostics work, the renderer decomposition, the shared GUI/CLI render configuration path, the architecture-domain model/test coverage in `RayLoom_ArchitectKit`, and the local/CI preflight gates. The weakest parts are still representative renderer coverage, Wavefront scheduler utilization, dependency/release policy, package boundaries, and incomplete Swift/Metal contract hardening. The GUI render path is no longer the main quality drag; renderer behavior on representative scenes is.

## First-Principles Reassessment Addendum - 2026-05-15

This reassessment deliberately starts from the product contract instead of the refactor ledger. A production renderer has to build reproducibly, avoid crashing on user inputs, show trustworthy progress, preserve representative scene correctness, and leave enough evidence to diagnose failures. RayLoom is better on the first three than it was at the start of this audit. It is still under-proven on representative scene correctness and performance.

Current read:

- Build and crash-resistance have materially improved. The audited Swift trap patterns under `Sources/mac_pbrt` are currently clean, direct core `print(` calls are gated by maintenance checks, Metal shader compilation passes, and focused render-session tests pass.
- The render UI refactor is useful and now mostly "done enough" for this quality phase. `ContentViewRendering.swift` is a 288-line coordinator backed by small tested helpers for session state, scene preparation, setup, execution, failure presentation, and finalization. More slicing here is lower value unless it removes task-lifetime risk or duplicated behavior.
- Renderer coverage is better but still not representative enough. Checked-in render fixtures now cover smoke AO, direct diffuse lighting, a tiny GPU white-hair mesh, GPU emissive triangles, GPU uniform infinite light, GPU image environment maps, CPU native curves, GPU native analytic-curve visibility via an emissive curve, direct-lit diffuse GPU analytic curves, homogeneous medium emission, uniform/RGB-grid medium emission, homogeneous/uniform-grid/RGB-grid/cloud camera-medium attenuation, missing albedo/bump/normal texture warnings, and film fallback warnings. Generated measured-BSDF render checks now exercise minimal, multi-angle, and larger angular GPU measured-material tensor paths without checking in opaque binary `.bsdf` files. A manual `tools/maintenance/compare_cloud_pbrt_v4.sh` harness now renders tiny PBRT-v4-compatible full-cloud scenes through both renderers and reports RGB/EXR comparison stats using a freshly compiled temporary metallib; it also supports controlled sampler/filter/jitter mutations for estimator-isolation runs. The Disney cloud pass has moved from "broken importer" to "known remaining renderer parity gap": active NanoVDB leaf tiles are now densified, NanoVDB leaf bit order/root bbox handling is corrected, NanoVDB-derived dense grids carry an explicit 3D texture-coordinate offset for PBRT/NanoVDB index-sample alignment, and the Wavefront medium phase-function convention now matches PBRT v4's `HGPhaseFunction::p(wo, wi)` / `Sample_p(wo, ...)`. Follow-up PBRT-backed fixes now set medium direct-light phase PDF to zero for delta lights, matching PBRT v4's wavefront `MediumScatterWorkItem` shadow-ray setup, and route medium direct-light sample selection through the render-option-aware sampler helper instead of stale hard-coded low-discrepancy samples. The full Disney 32x18, 64 spp comparison still has close channel means (PBRT mean RGB 0.307612/0.377846/0.542484 vs RayLoom 0.311281/0.374755/0.538297), but RGB RMSE remains 0.115677 on the tiny noisy comparison, so spatial/noise/sampler/spectral-light parity remains open. A controlled independent/box/no-jitter Disney probe improved from RGB RMSE 0.120375 to 0.108356 after the sampler-plumbing cleanup, which is useful evidence but not closure for the production Sobol scene. EXR runs show the remaining mean-energy gap shrinks with more samples on a 16x9 crop: `PARITY_OUTPUT_EXT=exr` reported average delta -12.79% at 64 spp and -3.28% at 256 spp before the rejected dimension-offset experiment, so variance is still a large part of the tiny-image mismatch. A PBRT v4 sampler-family probe found PBRT changes output across Sobol, Padded Sobol, and Z-Sobol while RayLoom's GPU path currently collapses those non-independent families to one approximate stream; `RenderConfigurationResolver` now emits explicit sampler setup/completion warnings for that limitation on GPU paths. The GUI render-execution helper now has a headless early-preview/progress contract: first positive progress must produce a preview image before throttling resumes. Coverage still does not include real RGL measured materials or convergence/performance contracts.
- The bunny-fur path is a useful warning, not a solved class. The user-visible fur now looks correct, and tiny GPU analytic-curve fixtures now prove both native curve AS/intersection visibility and a direct-lit diffuse analytic-curve path. That is a real improvement after consulting PBRT v4's ray-space curve intersection design, but it is not the same as proving full production fur performance or convergence on representative scenes.
- Wavefront scheduling remains the biggest known runtime design debt. The loop still waits on GPU work and reads queue counters from the CPU in the bounce loop. User observation of minimal GPU utilization while rendering bunny fur is recorded as a current performance-readiness risk, not something already fixed.
- The project is now more diagnosable than before, but not yet observability-grade. We have warnings, diagnostics gates, artifact directories, and fixture scripts; we do not yet have enough structured render traces or user-facing failure reports to explain slow/black/partial renders without developer interpretation.

Updated production-readiness call:

- Internal development: acceptable only if renderer changes include a scene-specific regression check or a written reason one is not practical.
- Private alpha / trusted-user testing: plausible for constrained use, but hair/fur/heavy Wavefront scenes, GPU analytic curves, media, measured materials, and long renders must be labeled known-risk areas.
- Public beta: still no. The app needs more representative GPU-render fixtures and performance traces before it can credibly ask users to trust long renders.
- Production release: no.

Updated top priorities:

1. Capture a real Wavefront trace for bunny fur and replace CPU-driven bounce scheduling/readbacks with GPU-side scheduling, indirect dispatch, or another design that removes the current per-bounce CPU bottleneck.
2. Add representative fixtures for production-scale measured BSDFs, richer texture fallback behavior, and more realistic volumetric scattering/emission. The current fixture set catches gross regressions, not renderer credibility.
3. Continue the Swift/Metal binding-contract work toward a generated/shared manifest and explicit resource-limit schema.
4. Turn dependency/bootstrap, release app signing/packaging, and product boundaries into a reproducible release policy.

Work to deprioritize unless it removes a concrete bug: further line-count-only splitting of `ContentViewRendering.swift` or `WavefrontRenderLoop.swift`. The next splits should be behavior boundaries: `WavefrontKernelScheduler`, `WavefrontDenoiserBridge`, GPU curve/fur resource contracts, and release packaging.

## First-Principles Reassessment - 2026-05-15

Production quality means the project can be built, tested, shipped, diagnosed, and changed without relying on local tribal knowledge or hoping the renderer happens to keep working. From that standard, RayLoom is materially healthier than it was at the start of this audit, but still not production-ready.

What changed:

- Build health is no longer the main blocker. Local SwiftPM build/test/preflight work has been made green, release-target confusion was corrected, and CI definitions now exist for strict preflight, shader compilation, scene fixture import, smoke render, render metric checks, and the Architect release build.
- Crash resistance is much better in the audited paths. Several user-controlled malformed inputs and GPU allocation failures now degrade through diagnostics, fallbacks, empty results, or early guarded returns instead of terminating the process.
- The renderer is no longer one hopeless integration blob. `WavefrontIntegrator.swift` is a facade, `WavefrontRenderLoop.swift` is down to 1,113 lines from its original 2,043-line state, and medium upload, light/emissive upload, collected scene buffer upload, and top-level AS assembly now live in focused extension files.
- Diagnostics are less reckless. Debug prints and artifacts are mostly behind the diagnostics system, fixed debug artifact paths were replaced with explicit artifact-directory routing, GPU-side medium/material diagnostic counters now require the explicit GPU readback diagnostics option instead of running unconditional atomics in normal renders, and Swift/Metal render-option flags now have a drift test.
- The codebase now has real guardrails: local preflight, submodule validation, Draco validation/bootstrap, shader compile checks, smoke render checks, and checked-in render fixture metrics.

What still blocks production:

- Renderer correctness is under-proven. Smoke and metric checks catch gross failures, not subtle BSDF, medium, light sampling, color-management, convergence, or live-preview regressions.
- Swift/Metal binding contracts are still too informal. Manual buffer/texture indices across Swift and Metal remain one of the highest-risk bug classes.
- Render setup error handling is only partially typed. Wavefront, SPPM, texture upload, and shared GUI/CLI completion reporting now have inspectable states, but many scene/resource failures still degrade through logs, fallbacks, or `try?`.
- Wavefront scheduling still has CPU/GPU bubbles. Per-bounce `waitUntilCompleted` calls and CPU counter readbacks are now the main known utilization smell in heavy scenes.
- Dependency policy is still local/bootstrap-heavy. The Draco/submodule story is explicit now, but still not as clean as a release-quality dependency model.
- Several monoliths remain: `SceneBuilder.swift`, `LoomFormat.swift`, `Kernels.metal`, and now the large but more focused `WavefrontLightUpload.swift` / `WavefrontSceneResources.swift` files.
- The package/product boundary is still muddy. Renderer core, renderer Metal backend, GUI app, CLI, and Architect surfaces are not cleanly separated into production-grade products.

Current production-readiness call:

- Internal development: acceptable only if renderer changes include a scene-specific regression check or a written reason one is not practical.
- Private alpha / trusted-user testing: plausible only with clear known-issues notes, crash/report collection, and known-risk labeling for hair/fur/heavy Wavefront scenes.
- Public beta: not yet; needs typed render errors, binding-contract hardening, representative render fixture coverage, performance traces, and release/dependency cleanup.
- Production release: no.

Top priorities from here:

1. Add targeted renderer-correctness fixtures for the gaps that still matter most: native fur performance/convergence, production-scale measured BSDF paths, richer volumetric parity, and texture fallback.
2. Create a single source of truth for Swift/Metal binding indices and resource limits.
3. Replace CPU-driven Wavefront bounce scheduling with GPU-side scheduling/indirect dispatch where practical.
4. Continue replacing render setup silent returns with typed `RenderSetupError` / `GPUResourceError` flows that tests and UI can inspect.
5. Turn the Draco/dependency bootstrap into a documented CI/release policy, not just a local survival kit.
6. Keep splitting by behavior, not by line count: kernel scheduling, denoiser bridge, render configuration resolution, and package boundaries are better next targets than moving code for sport.

2026-05-15 status: priority 1 now has a named Swift/Metal binding-contract layer, parser-backed tests, and a CI gate. Priority 2 has started in the Wavefront path with `WavefrontIntegrator.RenderSetupFailure` plus `lastRenderSetupFailure` for top-level setup/resource/encoder failures. The SPPM path now has `SPPMIntegrator.RenderFailure` plus `lastRenderFailure` for Wavefront build-only failures, missing shared GPU resources, SPPM allocations, command buffers, and encoders. Texture upload now records `WavefrontIntegrator.TextureUploadIssue` values for material texture slot exhaustion, image load/decode failures, GPU texture allocation failures, skipped optimization, and skipped mipmap generation. The GUI and CLI paths surface these failure/warning states instead of writing a misleading output with no context. RayLoom now keeps completed-render warnings in status-bar state instead of only putting them in a transient status string; GUI render progress/status/warnings/start-time/cancellation state now lives behind `RenderSessionController`; GUI render scene preparation now lives behind `RenderScenePreparation`; GUI setup/integrator construction now lives behind `RenderIntegratorSetup`; GUI progress/cancellation/completion-report execution now lives behind `RenderExecution`; GUI failure/status presentation now lives behind `RenderTaskFailurePresentation`; and GUI render output/debug/final-image work now lives behind `RenderFinalization` instead of being embedded in the render task body. `RenderExecutionTests` now pin the early-preview contract: first positive progress produces a preview image immediately, then non-final progress updates are throttled. A missing-texture warning fixture, headless `--build-only` setup mode, and CI warning check now guard the CLI surfacing contract. The same fixture also exposed and now covers a Wavefront command-encoder ordering bug in the ray-generation pass; the 2026-05-15 bunny-fur Release-app crash report matches that bug in the stale launched bundle. The fur-scene UI path was also hardened so render startup cancels scene-graph building and inspector curve area no longer tessellates every strand. The first fur-scene utilization cleanup is in place: GPU film accumulation now spans samples, CPU readback folds deltas at a throttled cadence when denoising is off, and ray generation no longer waits on the CPU before the bounce loop. The render metric harness now compiles a temporary Metal shader library, accepts absolute `RENDER_FIXTURE_DIR` overrides, validates fixture scene/metrics pairing and required metric metadata before expensive renders, and tiny checked-in fixtures guard basic nonblack white-hair mesh response, emissive-triangle output, uniform infinite-light environment output, image environment-map output with relative asset loading, CPU native-curve geometry output, GPU emissive analytic-curve visibility, direct-lit diffuse GPU analytic-curve visibility, homogeneous medium emission, uniform/RGB-grid medium emission, and homogeneous/uniform-grid/RGB-grid/cloud camera-medium attenuation. The uniform-grid emission fixture exposed a real estimator ordering bug: grid `Le` was only credited on scattering events, so absorbing emissive grids could render black. After consulting PBRT v4's medium-emission estimator, grid `Le` is now accumulated at sampled majorant events before absorption/scattering/null selection; the RGB-grid emission fixture covers the separate RGB `Le` texture path. The generated measured-BSDF render check now creates minimal, multi-angle, and larger angular tensor files in a temp directory, renders them through the GPU measured-material path, and validates bounded output metrics; the packer also expands undersized RGB/test grids instead of trapping. The larger generated case improves offset, slice-stride, and CDF packing coverage, but it still is not representative RGL material validation. The direct-lit analytic-curve fix was made after consulting PBRT v4 curve intersection behavior; the shader now approximates PBRT's curve hit-error offset by committing the visible cylinder surface point, and direct-light visibility is queued through the shadow-trace kernel where analytic shape data is available. The shared `RenderConfigurationResolver` / `RenderOutputWriter` path now keeps GUI and CLI output-writing, camera-resolution, film-construction, sampler, integrator-alias, integrator-construction, integrator-display, max-depth, GPU-camera-approximation, setup-warning, texture-warning extraction, and post-render completion reporting decisions aligned. This still needs a fuller user-facing warning panel, real RGL measured-material fixtures, richer volumetric parity coverage, and real GPU trace evidence for the remaining utilization gaps.

## Verification

Current reassessment checks run on 2026-05-15:

- `git status --short`: dirty workspace with the current quality/refactor/test/doc changes; no attempt was made to revert unrelated work.
- `tools/maintenance/preflight.sh`: passed after adding the maintenance mode, shell-syntax, docs-discoverability, docs personal-path, and legacy-`tmp` policy checks. This run covered submodule validation, Draco validation, maintenance check hygiene, whitespace, `swift build`, and full `swift test`; strict repository hygiene remains a separate `--strict-hygiene` release gate.
- `tools/maintenance/preflight.sh --strict-hygiene`: passed again on 2026-05-21 with the newer maintenance shell-contract gate included. This run covered submodule validation, Draco validation, maintenance script mode/syntax/contract/docs checks, legacy `tmp` policy, docs personal-path policy, portable fixture policy, core print policy, whitespace, `swift build`, full `swift test`, and repository hygiene.
- `rg -n "as!|URL\\(string: filename\\)!|fatalError|preconditionFailure|try!|makeCommandBuffer\\(\\)!|makeComputeCommandEncoder\\(\\)!|makeBlitCommandEncoder\\(\\)!" Sources/mac_pbrt --glob '*.swift'`: no matches for the audited Swift trap patterns.
- `tools/maintenance/check_no_core_prints.sh`: passed.
- `tools/maintenance/check_metal_shaders.sh`: passed and produced a temporary `default.metallib`.
- `git diff --check`: passed.
- `swift build`: passed.
- `swift test --filter 'RenderTaskFailurePresentationTests|RenderExecutionTests|RenderIntegratorSetupTests|RenderFinalizationTests|RenderScenePreparationTests|RenderSessionControllerTests'`: passed, 9 XCTest cases.
- `tools/maintenance/check_render_fixture_metrics.sh`: passed across cloud medium attenuation, direct red sphere, emissive triangle, direct-lit GPU analytic curve, GPU emissive analytic curve, homogeneous medium emission, uniform-grid medium emission, RGB-grid medium emission, homogeneous medium attenuation, uniform-grid medium attenuation, RGB-grid medium attenuation, image environment sphere, infinite light sphere, native CPU curve, smoke AO, and white hair mesh fixtures.
- Current hotspot sizes: `Kernels.metal` 7,851 lines, `SceneBuilder.swift` 2,923, `LoomFormat.swift` 2,709, `WavefrontRenderLoop.swift` 1,113, `WavefrontLightUpload.swift` 761, `WavefrontSceneResources.swift` 574, and `ContentViewRendering.swift` 288.
- Current source/test scope scan: 231 Swift/Metal/C/C++ source-like files under `Sources` and `Tests`, 64 files under `Tests`, and roughly 358 test declarations by simple `func test` / `@Test` scan.

Commands run on 2026-05-14:

- `git diff --check`: passed.
- `swift build`: passed after fixing the `RayLoom_Architect` SwiftUI style mismatch.
- `swift test`: passed. XCTest executed 148 tests with 2 skipped and 0 failures; Swift Testing executed 134 tests with 0 failures.
- `tools/maintenance/check_repo_hygiene.sh`: passed after removing local generated build/log artifacts.
- `tools/maintenance/preflight.sh --strict-hygiene`: passed. This now covers Git submodule configuration, Draco dependency validation, whitespace checks, `swift build`, `swift test`, and repository hygiene.

Additional spot checks during the 2026-05-15 reassessment:

- `wc -l` on the major hotspots listed below.
- Static scan for common Swift trap/debug patterns under `Sources` and `Tests`.
- Source/test file count scan at that time: 219 Swift/Metal/C/C++ source-like files under `Sources` and `Tests`, 53 files under `Tests`, and roughly 342 test declarations by simple `func test` / `@Test` scan.
- `swift test --filter RenderSetupFailureTests`: passed after the render setup failure and texture warning surfacing work.
- `tools/maintenance/check_render_warnings.sh`: passed with Release CLI renders of missing albedo-texture, missing bump-texture, missing normal-texture, and unsupported-film-output warning fixtures.
- `tools/maintenance/check_smoke_render.sh`: passed after the bunny-fur crash fix.
- Homogeneous camera-medium attenuation fixture: promoted to checked-in render-metric coverage after comparing against PBRT v4's medium sampling structure and finding a bounded non-saturated scene.
- `swift test --filter RenderConfigurationResolverTests`: passed after extracting shared GUI/CLI render configuration policy, setup-warning policy, completion-report policy, integrator construction/display, aggregate render setup, film construction, output writing, and GUI render teardown helpers.
- `swift test --filter UserInputRecoveryTests`: passed after replacing fixed `/tmp` test paths with `FileManager.default.temporaryDirectory` paths.
- `swift test --filter SpectralTests`: passed after replacing the remaining `SampledValues` `preconditionFailure` paths with clamped component access.
- `swift test --filter 'RenderTests|PLYParserTests'`: passed after replacing absolute-path fixture skips with checked-in render and PLY fixtures.
- `swift test --filter 'LightBVHTests|LoopSubdivisionTests|TextureTests/testBSDFFilteredSamplingReturnsNilWhenNoBxDFMatches|RenderSetupFailureTests|MeshSimplifierTests|UserInputRecoveryTests|PLYParserTests|GltfBinaryReaderTests'`: passed on 2026-05-22 after the LightBVH, LoopSubdivision child-link, image-light pixel-buffer, scene-graph dictionary, glTF sparse accessor, parser, light-buffer binding, and renderer-adjacent unwrap cleanups.
- `swift test --filter ArchitecturalSceneImportTests`: passed on 2026-05-22 after hardening the ArchitectKit import boundary against oversized OBJ/glTF/GLB/MTL inputs, streaming OBJ/MTL text parsing, malformed Draco payloads, negative accessor counts, hostile buffer-view ranges, and missing external glTF geometry buffers.
- `swift build -c release --product mac_pbrt`: passed on 2026-05-22 after the same cleanup batch, including the guarded `lightBuffer` render-loop binding cleanup.
- `tools/maintenance/check_portable_test_fixtures.sh`: passed after adding a preflight guard against personal absolute paths and XCTest external-fixture skips in tests/sources/config.
- `tools/maintenance/check_no_core_prints.sh`: passed after removing the last commented direct print from Metal acceleration-structure setup and allowing only the CLI entrypoint plus diagnostics sink.
- `python3 -m py_compile` on the maintenance/shader Python helpers and `ruby -c` on the Xcode maintenance helpers: passed after removing machine-specific checkout paths from those scripts.
- `swift build`: passed after introducing `RenderSessionController` and wiring GUI render-session state through it.
- `swift test --filter RenderSessionControllerTests`: passed after adding lifecycle coverage for render progress, warning retention, cancellation, and non-render resets.
- `swift test --filter 'RenderScenePreparationTests|RenderSessionControllerTests'`: passed after moving cached/parsed/fallback scene preparation behind `RenderScenePreparation`.
- `swift test --filter 'RenderFinalizationTests|RenderScenePreparationTests|RenderSessionControllerTests'`: passed after moving GUI diagnostics/output/final-image creation behind `RenderFinalization`.
- `swift test --filter 'RenderIntegratorSetupTests|RenderFinalizationTests|RenderScenePreparationTests|RenderSessionControllerTests'`: passed after moving GUI setup/integrator construction behind `RenderIntegratorSetup`.
- `swift test --filter 'RenderExecutionTests|RenderIntegratorSetupTests|RenderFinalizationTests|RenderScenePreparationTests|RenderSessionControllerTests'`: passed after moving GUI progress/cancellation/completion-report execution behind `RenderExecution`.
- `swift test --filter 'RenderTaskFailurePresentationTests|RenderExecutionTests|RenderIntegratorSetupTests|RenderFinalizationTests|RenderScenePreparationTests|RenderSessionControllerTests'`: passed after making GUI failure/status presentation explicit.
- `tools/maintenance/check_render_fixture_metrics.sh`: passed after adding the CPU native-curve fixture and keeping the render fixture scene/metrics pairing gate green.
- `git diff --check`: passed after the latest render teardown cleanup.
- `./script/build_and_run.sh --verify`: built and launched the actual `mac_pbrt` Release app bundle.
- `wc -l` after the bunny-fur fixes: `WavefrontRenderLoop.swift` is 1,113 lines, `WavefrontLightUpload.swift` is 761 lines, `WavefrontSceneResources.swift` is 574 lines, `Kernels.metal` is 7,851 lines, `SceneBuilder.swift` is 2,923 lines, and `LoomFormat.swift` is 2,709 lines.
- `find Tests/Fixtures/render -type f` now includes 38 checked-in render fixture files: smoke AO scene/metrics, direct red sphere scene/metrics, white hair mesh scene/metrics, native curve CPU scene/metrics, GPU emissive analytic curve scene/metrics, GPU direct-lit analytic curve scene/metrics, homogeneous medium emission scene/metrics, uniform-grid medium emission scene/metrics, RGB-grid medium emission scene/metrics, homogeneous/uniform-grid/RGB-grid/cloud medium attenuation scenes/metrics, emissive triangle scene/metrics, uniform infinite light scene/metrics, image environment scene/metrics plus its PPM asset, missing albedo/bump/normal texture warning scenes, an unsupported-film-output warning scene, and the warning fixture manifest. The render-metric harness now compiles a temporary `default.metallib`, validates scene/metrics pairing plus metric metadata before rendering, skips warning-only fixtures by manifest, and runs GPU/Wavefront fixture scenes through the SwiftPM CLI path where applicable.
- Static Wavefront scheduling spot check still finds `waitUntilCompleted` and CPU counter readbacks in `WavefrontRenderLoop.swift`; these are now explicit scheduler debt rather than incidental debug code.
- User observation: bunny-fur rendering still shows minimal GPU utilization. This was recorded without attempting another fix in this pass.

Progress since this assessment was first written:

- Fixed `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406` by making the ternary return `Color` consistently.
- Routed direct `WavefrontRenderLoop` status/debug output through `DiagnosticsLogger`; this file no longer has direct `print(` calls.
- Guarded dummy 3D density texture allocation in `WavefrontRenderLoop` instead of force-unwrapping the Metal allocation.
- Fixed EPW weather DNI override behavior so weather-backed sun-study samples keep direct radiation even when the synthetic sample's solar altitude is below the clear-sky sun threshold.
- Added `tools/maintenance/check_repo_hygiene.sh` and expanded `.gitignore` for logs and `tmp/`.
- Added `tools/maintenance/check_draco_dependency.sh` so local Draco dependency failures are explicit.
- Added `tools/maintenance/check_draco_bootstrap_policy.sh` so the current local Draco policy is checked across `Package.swift`, `.gitmodules`, dependency docs, maintenance scripts, and CI bootstrap steps.
- Added `tools/maintenance/bootstrap_draco.sh` and `docs/DEPENDENCIES.md` so the current Draco install can be rebuilt from vendored source.
- Added `.gitmodules` and `tools/maintenance/check_git_submodules.sh` so root gitlinks are explicit and validated.
- Added `tools/maintenance/preflight.sh` to run submodule validation, dependency validation, whitespace checks, build, and tests from one command; `--strict-hygiene` now passes locally and is the release gate.
- Added `.github/workflows/preflight.yml` so pull requests and pushes to `main` run strict preflight on the `macos-26` GitHub Actions runner after bootstrapping Draco from the checked-out submodule.
- Regenerated `mac_pbrt.xcodeproj` from `project.yml` so `RayLoom_ArchitectKit` includes the weather and HBJSON source files, then added `tools/maintenance/check_xcode_release.sh` and a CI job for the `RayLoom_Architect` Release app build.
- Added `tools/maintenance/check_metal_shaders.sh` and a CI job that compiles the Metal shader entry point into a metallib.
- Added `tools/maintenance/check_scene_fixtures.sh` and a CI job that imports representative PBRT fixtures through the headless CLI.
- Added `tools/maintenance/check_smoke_render.sh` and a CI job that renders a generated 16x16 CPU scene, validates PNG output, and checks bounded decoded-pixel metrics.
- Added `Tests/Fixtures/render/smoke_ao.pbrt`, `Tests/Fixtures/render/smoke_ao.metrics`, `tools/maintenance/check_render_fixture_metrics.sh`, and a CI job for checked-in render fixture metric comparisons.
- Added `Tests/Fixtures/render/direct_red_sphere.pbrt` and channel-sum bounds to exercise direct lighting and diffuse material color in the render fixture metric gate.
- Updated scene fixture and render fixture scripts to build the `mac_pbrt` CLI once and reuse the binary instead of invoking `swift run` for every fixture.
- Reviewed forced unwraps in user-facing/render-adjacent Swift. Removed a render-start camera force unwrap, replaced a forced EXR `UTType`, and hardened mesh simplification against malformed imported mesh indices/attribute arrays. Added `MeshSimplifierTests`.
- Reviewed Metal acceleration-structure setup. Replaced forced buffer/command encoder allocation unwraps with guarded failure paths, rejected empty instance builds, and validated triangle indices before creating GPU index buffers.
- Hardened `RayLoom_DracoBridge` against decoded count overflow and invalid face indices.
- Hardened the ArchitectKit import boundary around compressed geometry, text/binary file size, resource paths, instancing resources, and buffer access. Oversized OBJ/glTF/GLB/MTL files are rejected before reads, OBJ/MTL parsing now streams text lines instead of materializing whole files below the size cap, malformed Draco payloads now fall back to proxy metadata, decoded Draco counts are capped before Swift array allocation, glTF accessor counts are rejected when negative/absurd, buffer-view byte ranges use checked arithmetic instead of trusting JSON offsets, bounds-box fallback previews are labeled as proxy fidelity instead of exact geometry, active external glTF geometry and instancing buffers are now surfaced as asset references so missing `.bin` resources hit the existing warning path, missing OBJ/MTL and glTF material textures produce import warnings, and escaped OBJ material-library / glTF buffer paths are treated as missing instead of reading outside the imported scene directory. `ArchitecturalSceneImportTests` now cover chunked OBJ streaming, oversized OBJ rejection, escaped OBJ material-library paths, missing OBJ material textures, valid interleaved glTF positions, malformed interleaved glTF stride fallback, malformed Draco bytes, negative accessor counts, negative/overflowing buffer-view ranges, bounds-box proxy fidelity labeling, missing external geometry buffers, missing external instancing buffers, escaped glTF geometry-buffer paths, and missing glTF material textures.
- Cleaned the remaining forced JSON casts out of `ArchitecturalSceneImportTests`; scanned `Sources/RayLoom_ArchitectKit` and `Tests/RayLoom_ArchitectKitTests` now have no `as!`, `try!`, `fatalError`, or `preconditionFailure` matches.
- Hardened the ArchitectKit-to-core render handoff so texture asset copying uses the same scene-directory confinement. Escaped texture references are no longer copied from outside the imported scene directory, texture search paths no longer include directories derived from raw asset-reference payloads, and core material texture metadata now receives the sanitized handoff path instead of the raw traversal string. `ArchitecturalRendererBridgeTests` covers the escaped-texture handoff case.
- Corrected the release run helper to build and launch the actual RayLoom app target (`mac_pbrt` scheme, `com.mac-pbrt.mac-pbrt`) instead of `RayLoom_Architect`.
- Hardened `RGBToSpectrumTable` resource loading so missing, truncated, or invalid spectral-table data no longer terminates the process. Added malformed payload tests in `SpectralTests`.
- Hardened `LoopSubdivision` topology handling so out-of-range indices, degenerate faces, non-manifold edges, unused vertices, and missing internal child links no longer terminate the process. Added `LoopSubdivisionTests`.
- Hardened `SPPMIntegrator` Metal allocation and encoder setup so fallback buffers/textures, hash-grid allocation, command buffers, and compute/blit encoders report diagnostics and return instead of force-unwrapping allocation failures.
- Hardened the main `WavefrontRenderLoop` scheduler's command-buffer and compute/blit encoder creation. The audited wavefront render loop and SPPM paths now have no scanned Metal command-buffer/encoder force unwraps.
- Hardened `MIPMap` texture sampling and URL handling. Float/Spectrum interpolation now uses typed `MIPMapSample` interpolation instead of runtime `as!` casts, and invalid texture URL strings now warn/fallback instead of force-unwrapping.
- Hardened `Vector3` dynamic subscripting and AppKit coder initializers. Invalid vector indices now clamp with a debug diagnostic, while programmatic-only AppKit views fail coder initialization instead of terminating.
- Hardened the base `Texture` evaluation path. `Texture<T>` is now constrained to supported sample values and returns typed Float/Spectrum fallbacks with a debug diagnostic instead of terminating through an abstract-method `fatalError`. Added `TextureTests` coverage.
- Hardened `SampledValues` component access. Out-of-range reads/writes now clamp to the nearest valid channel with a debug diagnostic instead of terminating through `preconditionFailure`; `SpectralTests` covers the behavior.
- Replaced the measured-material shader's sampled-light loop with direct indexing and verified the shader still compiles.
- Split medium upload/resource setup out of `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` into `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`, including GPU medium slot mapping, volume texture upload, dummy density texture allocation, initial camera medium lookup, and medium spectral table packing.
- Split light buffer, light PMF/CDF, and LightBVH upload out of `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` into `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`. This also fixed the ordering smell where goniometric/projection light-map textures could be appended after `self.textures` had already been assigned.
- Moved analytic/environment light conversion and environment/goniometric/projection texture side effects into `WavefrontLightUpload.swift`.
- Moved emissive triangle extraction, emissive buffer/CDF upload, primitive-to-emissive map upload, and synthetic emissive-area-light creation into `WavefrontLightUpload.swift`.
- Moved collected scene buffer upload for geometry, materials, spectral conductor data, measured BRDF data, instance data, and analytic shapes into `WavefrontSceneResources.swift`.
- Moved top-level instance acceleration-structure assembly and instance mask policy into `WavefrontSceneResources.swift`; IAS build failure now emits an explicit render-guard diagnostic.
- Added first Swift-side binding constants in `WavefrontBindingIndices.swift` for the shared surface-shading layout, ray generation, active-ray compaction, queued intersection, null-boundary continuation, escaped-ray handling, emissive-hit handling, surface-hit compaction, medium-ray compaction, medium-processing kernel layout, shadow tracing, shadow accumulation, primary AOV capture, denoiser input/output, SPPM visible-point generation, BDPT visible-point connection, SPPM hash-grid build, photon tracing, SPPM statistics update, and material/medium/environment texture slots. `WavefrontRenderLoop.swift` and `SPPMIntegrator.swift` now use named constants for their direct shader binding call sites. Wavefront/SPPM kernel entry-point names are also centralized and checked against shader sources, with `WavefrontBindingIndicesTests` pinning the current values and reusable parser-backed tests comparing representative constants against actual Metal signature annotations. `check_shader_contracts.sh` now exposes this as a fast named maintenance/CI gate.
- Removed the remaining `nonisolated(unsafe)` cache state from `Sources/mac_pbrt`. CPU texture, measured-BSDF, SPD spectrum, material normal-map, and implicit-alpha caches now sit behind explicit locked owner types.
- Split the `RayLoomArchitectApp.swift` responsibilities into focused files. The app entrypoint is down from 3,942 lines to 18 lines; `ArchitectWorkspaceView` now lives in its own 600-line file.
- Removed the local generated artifact set from the workspace and fixed `tools/maintenance/check_repo_hygiene.sh` so it handles empty results correctly. The script intentionally prunes the tracked legacy `tmp/` fixture tree; that tree needs a separate fixture policy rather than deletion as disposable output.
- Added a diagnostics artifact directory API and moved the GUI/sensor debug artifact writes off fixed `/tmp/mac_pbrt...` paths. `PBRT_DEBUG_ARTIFACT_DIR` or `RAYLOOM_DEBUG_ARTIFACT_DIR` can now direct debug artifacts to an explicit location.
- Fixed the bunny-fur Release-app crash and the follow-on early-preview regression. The crash was a Metal encoder-ordering bug; the preview regression came from throttling film readback before the first visible samples. Both are fixed, but they remain evidence that renderer work needs scene-specific visual/progress fixtures.
- Added `RenderConfigurationResolver` so GUI and CLI render setup share camera resolution lookup, aggregate render setup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth override clamping, GPU-camera approximation policy, setup warning generation, texture warning extraction, and post-render completion reporting. Added `RenderOutputWriter` so GUI Save Image, GUI render output, and CLI output share image encoding behavior. Added `RenderConfigurationResolverTests`. `ContentViewRendering` now also centralizes render teardown/status updates through small `finishRender` helpers instead of repeating state-reset blocks across every failure/cancellation/success path. Follow-up cleanup fixed a UI/resolver mismatch where the Settings menu offered `pmj02bn` but the shared override factory did not construct it; `RenderSamplerOverride` now keeps Settings labels/tags and resolver parsing in one source, the resolver and picker cover Independent, Halton, Sobol, Padded Sobol, z-Sobol, PMJ02BN, and Stratified, Halton/Sobol overrides preserve the default scene seed, and PMJ02BN override samples clamp to the shared PBRT-derived cap. `RenderIntegratorOverride` now similarly centralizes Settings integrator labels/tags while leaving raw override-name support for non-UI callers.
- Replaced the two audited absolute-path fixture skips with checked-in fixtures: `RenderTests` now renders `Tests/Fixtures/render/direct_red_sphere.pbrt` through the CPU SimplePath integrator, and `PLYParserTests` now parses `Tests/Fixtures/ply/simple_quad.ply`.
- Added `tools/maintenance/check_portable_test_fixtures.sh` to keep personal absolute paths and XCTest external-fixture skips out of production sources/tests/config, and wired it into `tools/maintenance/preflight.sh`.
- Converted maintenance, shader-refactor, and manual-test helper scripts away from personal absolute paths. Production helpers now resolve paths from the repo root; manual probes now require explicit `RAYLOOM_MANUAL_*` inputs for external scenes/images.
- Replaced the duplicated `/tmp/output.png` GUI/CLI fallback with `RenderOutputWriter.defaultOutputURL`, backed by `FileManager.default.temporaryDirectory`, and updated CLI/help text to describe the system temporary-directory default.
- Added `tools/maintenance/check_no_core_prints.sh` to keep direct Swift `print(` calls out of app/library code except the CLI entrypoint and diagnostics sink, and wired it into preflight.

The package is now build/test/preflight green locally. The current workspace is improving but still should not be treated as production-ready until dependency policy, renderer correctness coverage, typed render setup errors, remaining monoliths, crash paths, and Swift/Metal contracts are hardened.

## Scope Snapshot

Static scan:

- About 177 Swift/Metal/C/C++/header source-like files under `Sources`.
- About 231 Swift/Metal/C/C++/header source-like files under `Sources` and `Tests`.
- About 93,637 lines across `Sources` and `Tests` for Swift/Metal/C++/headers.
- `Sources/mac_pbrt` plus renderer tests: about 75,161 lines.
- `Sources/mac_pbrt` alone: about 70,051 lines.
- `Sources/RayLoom_ArchitectKit` plus tests: about 13,808 lines.

Largest hotspots:

- `Sources/mac_pbrt/Shaders/RGBToSpectrum_sRGBTable.metalh`: 12,294 lines, generated lookup payload.
- `Sources/mac_pbrt/Shaders/Kernels.metal`: 7,851 lines.
- `Sources/RayLoom_Architect/RayLoomArchitectApp.swift`: 18 lines, down from 3,942 after mechanical view extraction.
- `Sources/RayLoom_Architect/ArchitectWorkspaceView.swift`: 600 lines.
- `Sources/mac_pbrt/Core/SceneBuilder.swift`: 2,923 lines.
- `Sources/mac_pbrt/Core/LoomFormat.swift`: 2,709 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`: 1,113 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontSceneResources.swift`: 574 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`: 761 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`: 279 lines.
- `Sources/mac_pbrt/Core/RenderConfigurationResolver.swift`: 330 lines.
- `Sources/mac_pbrt/Views/ContentViewRendering.swift`: 288 lines.
- `Sources/mac_pbrt/Views/RenderTaskFailurePresentation.swift`: 28 lines.
- `Sources/mac_pbrt/Views/RenderExecution.swift`: 49 lines.
- `Sources/mac_pbrt/Views/RenderIntegratorSetup.swift`: 64 lines.
- `Sources/mac_pbrt/Views/RenderFinalization.swift`: 71 lines.
- `Sources/mac_pbrt/Views/RenderScenePreparation.swift`: 76 lines.
- `Sources/mac_pbrt/Views/RenderSessionController.swift`: 46 lines.

## What Is Working

- The project has real rendering ambition: measured BSDFs, spectral-ish paths, glTF import, GPU wavefront rendering, media, denoising hooks, scene preview, and architectural workflows.
- The recent split of `WavefrontIntegrator` and `ContentView` was worthwhile. The facade files are much smaller and the system is less hopeless to reason about.
- The shared `RenderConfigurationResolver` / `RenderOutputWriter` path removed a meaningful amount of duplicated GUI/CLI render policy. That is the right kind of refactor: one behavioral owner, not just fewer lines.
- `ContentViewRendering` now has centralized render lifecycle helpers for startup, cancellation, progress/preview updates, and teardown, with render-only state owned by `RenderSessionController`, scene preparation owned by `RenderScenePreparation`, setup/integrator construction owned by `RenderIntegratorSetup`, progress/cancellation/completion-report execution owned by `RenderExecution`, failure/status text owned by `RenderTaskFailurePresentation`, and GUI output/final-image work owned by `RenderFinalization`. It is still a view extension doing orchestration, but state-reset, cached/parsed/fallback preparation, setup, execution plumbing, failure presentation, and diagnostics/output/final-image behavior are no longer embedded directly in the task body.
- Render warnings are now more visibly user-facing in the GUI: the status-bar warning count opens a selectable popover with the actual warning messages instead of relying only on hover help.
- Render completion warnings now preserve and summarize source categories for camera, film, and texture-upload warnings. The GUI status bar carries those typed warnings through to a grouped popover, and film RGB-output fallback now uses the same setup-warning path instead of a side-channel log/print. Warning category display order and labels now live on `RenderCompletionReport.Warning.Kind`, so future fallback reporting can keep grouping/summaries without scraping display strings or duplicating UI labels.
- Diagnostics cleanup is moving in the right direction. Many previously unconditional logs/readbacks are now gated, shader diagnostic counters now increment only when GPU debug readbacks are explicitly enabled, and GPU render-option bit packing has a single Swift owner with tests against the Metal constants.
- Binary parser tests were added for measured BSDF and glTF/GLB malformed inputs.
- `RayLoom_ArchitectKit` has noticeably better domain-level tests than the older renderer UI layer. It is the clearest evidence of where the codebase should go: typed domain model, pure services, testable adapters.
- `git diff --check` is clean, so the current edits are at least whitespace-safe.

## P0 - Current Release Blockers

### 1. Build is green, but release quality still depends on keeping the gate enforced

Evidence:

- Status: addressed on 2026-05-14 and rechecked during the 2026-05-15 cleanup.
- `swift build` now passes.
- `swift test` now passes: 148 XCTest tests with 2 skipped, plus 134 Swift Testing tests.
- Original failure was in `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406`.
- `tools/maintenance/preflight.sh --strict-hygiene` is the intended local/release gate and now covers submodules, Draco validation, whitespace, build, tests, and hygiene.

Why this matters:

- Production quality starts with "main builds from a clean checkout"; this is now true locally, but it has to stay non-negotiable.
- This item is no longer a current compile blocker. It remains in P0 as a policy blocker: any declared-product compile failure should stop release work immediately.

Action:

- Keep the `foregroundStyle` type mismatch fix and the actual RayLoom release-target correction.
- Keep CI running SwiftPM build/test, strict preflight, shader compilation, scene fixtures, render metrics, and Xcode Release builds.
- Treat any compile failure in any declared product as a stop-the-line issue.

### 2. Build reproducibility depends on local ThirdParty state and unsafe flags

Evidence:

- `Package.swift:31` and `Package.swift:34` use `.unsafeFlags` for Draco include/library paths.
- `ThirdParty/draco-install`, `ThirdParty/draco-build`, and `ThirdParty/draco-src` are present in the workspace.
- `ThirdParty/draco-src`, `pbrt-v4`, and `tungsten_clone` are now explicitly declared in the root `.gitmodules`.
- The package expects `ThirdParty/draco-install/lib/libdraco.a` to exist locally.
- `tools/maintenance/check_draco_dependency.sh` now validates the expected local headers and static library before build/release work.
- `tools/maintenance/check_git_submodules.sh` now validates that gitlinks and `.gitmodules` stay in sync.
- `tools/maintenance/bootstrap_draco.sh` now documents and automates the local CMake build/install path from `ThirdParty/draco-src` to `ThirdParty/draco-install`.
- `.gitignore` now ignores `ThirdParty/draco-build`.

Why this matters:

- A fresh checkout on another machine can fail or link against a different local library.
- Unsafe flags bypass SwiftPM's normal dependency model.
- Bundling build directories and source/vendor trees without a clear vendoring policy bloats the repo and muddies provenance.

Action:

- Decide one policy: SwiftPM binary target, checked-in source package, submodule, or documented bootstrap script.
- Remove `ThirdParty/draco-build` from source control and ignore it.
- Keep `tools/maintenance/bootstrap_draco.sh --clean` working for the current vendored-source policy.
- Keep strict preflight wired into CI, and make sure CI bootstraps Draco from the declared submodule rather than relying on a developer machine.

### 3. Repository hygiene is gated, but fixture/content policy is unfinished

Evidence:

- Status: generated/local debris is addressed locally as of 2026-05-14.
- The workspace previously contained build output and logs such as `Kernels.air`, `build/`, `DerivedData/`, `build.log`, and `ThirdParty/draco-build`.
- `.gitignore` now covers generic logs, root `tmp/`, and local Draco build output.
- `tools/maintenance/check_repo_hygiene.sh` now passes and is included in `tools/maintenance/preflight.sh --strict-hygiene`.
- The script prunes local generated output but intentionally leaves the tracked legacy `tmp/` fixture tree alone. Those files are not treated as disposable artifacts and need a separate repo-content decision.

Why this matters:

- Without a clear fixture/content policy, it becomes unclear what is source, generated output, local investigation debris, or historical reference data.
- Packaging and review noise get worse over time.

Action:

- Keep generated build/log artifacts out of the repo/worktree.
- Keep `tools/maintenance/preflight.sh --strict-hygiene` wired into CI.
- Decide whether tracked legacy `tmp/` fixtures should move under `Tests/Fixtures`, be regenerated on demand, or be removed.
- Keep source-generation scripts under `tools/`, not inside app resource trees.

## P1 - High Impact Before Production

### 4. `RayLoomArchitectApp.swift` is a new monolith

Evidence:

- `Sources/RayLoom_Architect/RayLoomArchitectApp.swift` is now 18 lines, down from 3,942; `ArchitectWorkspaceView.swift` is 600 lines.
- Status: mechanical view split completed on 2026-05-14.
- Commands, focused command values, inspector tab metadata, toolbar, sidebar, preview pane, preview badges, viewport canvas, inspector router, render preset inspector, weather inspector, camera inspector, import cleanup inspector, imported preview rows, site compositing inspector, analysis probe inspector, lighting plan inspector, material library inspector, and study strip now live in focused files.
- The app entrypoint is now tiny. `ArchitectWorkspaceView` still mixes view composition with report export, import/reimport, weather import, and render queue actions.

Why this matters:

- It recreates the same maintainability problem that `ContentView.swift` had.
- SwiftUI compiler errors become harder to isolate.
- UI behavior is hard to test because layout, state policy, and domain logic are interleaved.

Action:

- Extract report export, import/reimport, weather import, and render queue actions into controller/service types.
- Move non-view calculations out to `RayLoom_ArchitectKit` where tests can cover them.

### 5. `WavefrontRenderLoop` is still too large and still owns setup policy

Evidence:

- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` is 1,113 lines after medium upload, light upload, collected scene buffer upload, top-level AS assembly extraction, and the bunny-fur crash/performance/preview fixes.
- It still orchestrates primitive collection, configures denoising, and runs the sample loop.
- It still waits for the GPU after every bounce and reads surface/medium queue counters back to the CPU to decide whether to continue.
- Medium upload now lives in `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`, which is progress but still tightly coupled to `WavefrontIntegrator` state.
- Scene-light conversion, environment texture/CDF upload, goniometric/projection texture upload, emissive triangle extraction/upload, and light buffer/PMF/CDF/LightBVH upload now live in `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`.
- Geometry/material/instance/analytic-shape buffer upload and top-level instance AS assembly now live in `Sources/mac_pbrt/Core/Metal/WavefrontSceneResources.swift`.
- Status/debug output has been routed through `DiagnosticsLogger`; `rg -n "print\\(" Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` now returns no matches.

Why this matters:

- This file is still a release-risk magnet. Any feature can accidentally affect render setup, memory lifetime, or shader binding.
- It is too hard to unit test meaningful pieces.
- The bunny-fur regression showed that scheduler/readback changes can break the live app even when generic render fixtures pass.

Action:

- Convert the existing extension-level splits into clearer helper/coordinator boundaries where that buys testability:
  - `GPUMediumUploader`
  - `GPULightUploader`
  - `GPUAccelerationStructureBuilder`
  - `WavefrontKernelScheduler`
  - `WavefrontDenoiserBridge`
  - `WavefrontRenderDiagnostics`
- Prioritize scheduler and denoiser boundaries next; medium, light, collected scene resources, and IAS assembly are already out of the main loop file at the source-file level.
- Move per-bounce path termination and queue sizing toward GPU-side scheduling/indirect dispatch so the CPU does not have to wait and read counters after every bounce.
- Add tests around resource-count limits and fallback behavior.

### 6. Swift/Metal binding contracts are partially guarded, but not yet a single source of truth

Evidence:

- Shader files define large kernel binding layouts manually.
- Swift render code binds buffers/textures manually across many call sites.
- Status: first Swift-side constants now cover the direct binding call sites in `WavefrontRenderLoop.swift` and `SPPMIntegrator.swift`, plus the Wavefront/SPPM kernel entry-point strings used by the setup path. Table-driven parser-backed tests in reusable shader-source test support verify representative constants against actual Metal signature annotations, and the checks now have a dedicated maintenance script/CI job. This includes the shared surface-shading layout used by standard material shading and measured-BRDF shading, wavefront scheduling kernels, null-boundary continuation, escaped/emissive handling, surface-hit compaction, shadow handling, denoiser/AOV helpers, the medium-processing layout, SPPM camera/photon/statistics passes, and material/medium/environment texture slots.
- `WavefrontBindingIndicesTests` pins these constants to the current Metal signature values.
- Resource limits are still encoded in comments, constants, and runtime warnings rather than a generated/shared schema.

Why this matters:

- A binding-index mismatch can compile and produce wrong images.
- This is one of the highest-cost bug classes in a Metal renderer.

Action:

- Continue defining Swift binding enums and Metal constants from a single source of truth. The current Swift constants are a first guardrail, not the final generated-contract solution.
- Prefer argument buffers for repeated material/texture/light groups.
- Expand layout validation tests to parse generated binding manifests or check shared constants against shader signatures.

### 7. Audited user-controlled crash paths are improved, but the policy is not complete

Evidence:

- Status: addressed for `LoopSubdivision` on 2026-05-15, with a 2026-05-22 follow-up after checking PBRT v4's LoopSubdiv refinement flow. Topology validation rejects out-of-range indices, degenerate faces, and non-manifold edges; traversal now tolerates unused vertices and broken adjacency by returning safe fallbacks instead of process traps, and child-face stitching no longer force-unwraps internal child links.
- Status: addressed for `RGBToSpectrumTable` on 2026-05-15. Missing/unreadable app resources now log a diagnostic and degrade to grayscale spectrum fallback; malformed binary payloads throw validation errors in the testable initializer.
- Status: addressed for base `Texture` evaluation on 2026-05-15. `Texture<T>` is constrained to supported sample values and returns a typed fallback with a debug diagnostic instead of terminating.
- Status: addressed for `Vector3` on 2026-05-15. Invalid dynamic subscripts now clamp and emit a debug diagnostic instead of terminating.
- Status: addressed for `SampledValues` on 2026-05-15. Invalid dynamic subscripts now clamp and emit a debug diagnostic instead of terminating.
- Status: addressed for the mesh simplifier import-preview path. Malformed indices and short optional attribute arrays already fall back safely, and the simplifier no longer force-unwraps optional normal/UV output arrays while rebuilding preview meshes.
- 2026-05-22 update: after checking PBRT v4's BSDF and shape contracts, filtered CPU BSDF sampling/PDF, triangle tessellation optional attribute forwarding, CPU/GPU curve width fallback, curve closest-hit tracking, and FunctionIntegrator MSE filename fallback no longer rely on optional force unwraps. Valid-scene behavior should be unchanged; malformed/edge inputs now follow explicit nil/fallback branches.
- 2026-05-22 update: measured-BRDF packing, RGB-to-spectrum upload, MetalFX motion zero-fill, and grid/RGB-grid medium texture upload now guard Swift raw buffer pointers before handing them to Metal or C APIs.
- 2026-05-22 update: after checking PBRT v4's `BVHLightSampler` tree construction/flattening shape, `LightBVH` build and GPU flattening no longer force-unwrap child nodes. Malformed one-child interiors collapse to the valid child, out-of-range leaf indices are rejected before a GPU node is emitted, and `LightBVHTests` now cover valid two-light flattening, empty input, and invalid leaf-index rejection.
- 2026-05-22 update: image infinite-light pixel loading now guards missing/truncated CoreGraphics byte buffers before reading pixels, the scene-graph explorer skips stale named media/material entries instead of force-unwrapping dictionary lookups, and area-light emission setup no longer exposes a fake optional result that forced callers to unwrap.
- 2026-05-22 update: after checking PBRT v4's wavefront light-sampler ownership, `WavefrontRenderLoop` now treats `lightBuffer` as a required scene resource and binds a guarded local buffer for light/PMF/environment-CDF fallbacks instead of force-unwrapping the optional throughout medium, escaped-ray, emissive-hit, surface-shading, and measured-material passes.
- `WavefrontRenderLoop` dummy density texture allocation plus the audited Wavefront/SPPM command-buffer and encoder setup are now guarded. A 2026-05-22 scan for the audited Swift trap patterns (`as!`, `try!`, `fatalError`, `preconditionFailure`, forced texture URL construction, forced Metal command-buffer/encoder creation, forced raw buffer base addresses, and the recently removed renderer-adjacent optional unwraps) returns no matches under `Sources/mac_pbrt`. The remaining broad `!` text inventory under `Sources/mac_pbrt` is only CLI error-message punctuation plus a parser comment, not Swift force unwraps.
- 2026-05-22 update: glTF import warning paths for invalid punctual-light node references, missing texture sampler references, and camera-node lookup no longer use optional force unwraps. `GltfBinaryReaderTests.testImporterReportsInvalidOptionalReferencesWithoutForceUnwraps` pins the warning/fallback behavior for malformed user files.
- 2026-05-22 update: glTF sparse accessors now have typed sparse index/value schema and checked decode behavior for float and scalar accessors. Sparse VEC3 accessors without base buffer views are decoded correctly, while out-of-range sparse target indices and negative accessor counts fail with `GltfBufferResolverError` instead of trapping.
- 2026-05-22 update: PBRT and ASCII PLY numeric scanners now guard their unsafe buffer pointers before calling C parsers, Include trailing-medium merge no longer force-unwraps the fallback medium name, and Loom instance-prototype name recovery no longer force-unwraps singleton sets. `UserInputRecoveryTests` covers malformed numeric token recovery and `PLYParserTests` covers malformed ASCII scalar recovery.

Why this matters:

- Production apps should not terminate on malformed scene topology, missing resources, or device allocation failure.
- Some of these are developer-contract violations, but several are reachable from scene/resource inputs.

Action:

- Convert scene/resource-triggered crashes to typed errors or fallbacks.
- Keep true programmer-contract traps only in unreachable internal code, and document those invariants.
- Keep malformed subdivision, spectral-resource, vector-index, and base-texture fallback tests in place, and keep expanding resource-loader regression tests beyond the spectral-table payload coverage.

### 8. Global mutable caches dodge Swift concurrency instead of solving it

Evidence:

- Status: addressed for the audited `nonisolated(unsafe)` cache state under `Sources/mac_pbrt` on 2026-05-15.
- `MIPMap`, `BSDFLoader`, `Spectrum` SPD loading, `MaterialNormalMapStore`, and `SceneBuilder` implicit-alpha detection now use explicit locked cache owner types.
- `TextureTests` now clears the MIPMap CPU texture cache in setup/teardown so shared texture cache state does not leak between tests.

Why this matters:

- The old code asked Swift's concurrency checker to look away.
- Cache lifetime, memory pressure, and test isolation are inconsistent.

Action:

- Add a `ResourceCacheManager` that owns memory budgets and purge hooks.
- Continue making tests clear shared caches in setup/teardown when ordering would otherwise matter.

### 9. Binary/import boundaries are improved but still uneven

Evidence:

- Measured BSDF and core glTF binary readers have new bounds tests.
- `ArchitecturalSceneImport.swift` is still a large service and performs JSON parsing, OBJ parsing, asset resolution, preview generation, compressed geometry handling, sparse accessor handling, material extraction, and cleanup summaries in one place.
- OBJ/MTL imports now use line streaming with per-file and per-line caps; glTF/GLB still use whole-file reads behind explicit size caps because JSON/container parsing is currently whole-document. External OBJ material-library, texture, image, and glTF active-buffer references are resolved through a scene-directory-confined asset resolver.
- The renderer handoff now respects that import boundary for texture copying as well; raw asset-reference paths do not get to add arbitrary texture search directories or copy files from outside the imported scene root.
- glTF preview code uses dictionary-based JSON access heavily rather than typed decoding at many inner layers.

Why this matters:

- Architecture imports are user-controlled, often large, and often ugly.
- Dictionary-driven parsing is flexible but error-prone, and memory-heavy full-file reads do not age well.

Action:

- Split import by format: `GltfSceneSummarizer`; `OBJSceneSummarizer` now owns OBJ parsing, `GLBContainerReader` owns GLB chunk extraction, `GltfReferencedBufferCollector` owns active buffer-reference discovery, `GltfMaterialCollector` owns material preview/name/glass discovery, `GltfObjectCollector`/`GltfTriangleCounter` own object previews and triangle counting, `GltfLightCollector` owns punctual-light previews, `GltfTextureReferenceCollector` owns glTF texture slot/reference discovery, `GltfSceneTopology`/`GltfNodeVisibility` own scene graph visibility/topology, and `ArchitecturalImportAssetResolver` covers the previously scattered resource-resolution/reference-reporting boundary.
- Use typed decoders for top-level glTF schema where practical.
- Continue splitting the glTF JSON summarizer out of `ArchitecturalSceneImportService`; capped file IO and streaming text reads now live in `ArchitecturalImportFileIO`, GLB chunk extraction now lives in `GLBContainerReader`, active buffer-reference discovery now lives in `GltfReferencedBufferCollector`, material preview/name/glass discovery now lives in `GltfMaterialCollector`, object previews and triangle counting now live in `GltfObjectCollector`/`GltfTriangleCounter`, punctual-light previews now live in `GltfLightCollector`, texture slot/reference discovery now lives in `GltfTextureReferenceCollector`, scene graph visibility/topology now lives in `GltfSceneTopology`/`GltfNodeVisibility`, resource resolution/reference reporting now lives in `ArchitecturalImportAssetResolver`, OBJ parsing now lives in `OBJSceneSummarizer`, and MTL parsing now lives in `MTLMaterialReader`, but the remaining glTF JSON/service boundary is still too broad.
- Keep malformed fixture coverage expanding. Sparse accessors, basic malformed Draco/buffer-view paths, oversized OBJ rejection, chunked OBJ streaming, active missing glTF geometry/instancing buffers, escaped OBJ/glTF resource paths, missing OBJ/glTF material textures, interleaved glTF stride handling, and bounds-box proxy fidelity labeling now have first-pass coverage; remaining gaps include typed glTF decoding and more malformed instanced geometry cases.

### 10. Diagnostics is useful but still not production observability

Evidence:

- `DiagnosticsLogger` is currently level-based with stdout as the sink.
- Remaining direct prints are concentrated in CLI user-facing output, the diagnostics stdout sink, and false positives such as `materialFingerprint`.
- Status: the audited fixed `/tmp/mac_pbrt...` debug artifact paths in `WavefrontTextureUpload.swift` and `ContentViewRendering.swift` now go through `DiagnosticsLogger.debugArtifactURL(named:)`.
- Status: GPU-side medium/material debug counters are now controlled by a `GPU_RENDER_OPTION_GPU_DIAGNOSTICS` bit that is set only when `diagnostics.gpuReadbacksEnabled` is true.
- Status: `GPURenderOptions` now owns Swift-side render-option bit packing for Wavefront and SPPM, and `GPURenderOptionsTests` pins those values to `KernelsCore.metalh`.
- `PBRT_DEBUG_ARTIFACT_DIR` and `RAYLOOM_DEBUG_ARTIFACT_DIR` provide explicit artifact directories when debug artifact diagnostics are enabled.
- `Tests/mac_pbrtTests/DiagnosticsTests.swift` covers disabled-by-default behavior, configured artifact directories, and filename sanitization.

Why this matters:

- Production diagnostics need categories, destinations, privacy decisions, and user-facing error presentation.
- Fixed `/tmp` paths collide across runs and can leak stale data.

Action:

- Add categories: render, import, resource, gpu, memory, ui, cli.
- Support OSLog and test sink implementations.
- Keep debug artifacts routed through `DiagnosticsLogger.debugArtifactURL(named:)`.
- Include artifact paths in render summaries when debug artifacts are requested.
- Separate CLI progress output from internal diagnostics.

## P2 - Important Cleanup

### 11. Test strategy is broad but not yet CI-grade

Evidence:

- Status: the two audited absolute-path tests were moved to checked-in fixtures. `RenderTests` now uses `Tests/Fixtures/render/direct_red_sphere.pbrt`, and `PLYParserTests` now uses `Tests/Fixtures/ply/simple_quad.ply`.
- Many new Architect tests are strong, and `swift test` is now locally green, but any remaining fixture-dependent tests should keep moving toward checked-in or explicitly external fixture policy.
- Checked-in render fixtures currently cover smoke AO, one direct-light red sphere, one tiny GPU white-hair mesh fixture, one tiny CPU native-curve fixture, one tiny GPU emissive analytic-curve fixture, one tiny GPU emissive-triangle fixture, one tiny GPU uniform infinite-light fixture, missing albedo/bump/normal texture warnings, and unsupported-film-output warnings.
- There is now a checked-in direct-lit diffuse GPU native analytic curve fixture, a checked-in image environment-map fixture, and a headless early-preview/progress assertion, but there is still no performance/utilization trace baseline for heavy Wavefront scenes.
- Bunny-fur rendering has been observed to leave GPU utilization minimal; this is now a tracked performance readiness issue, not a solved item.

Why this matters:

- Tests that skip local fixtures do not protect CI; the audited renderer/PLY skips are now gone.
- GPU-required tests should be explicit and separate from CPU-only tests.
- The bunny-fur crash and black-preview regression both slipped through the older checks because the checks did not represent that scene class or GUI progress behavior. The first GUI progress contract is now covered, but the scene-class coverage and performance trace are still missing.

Action:

- Continue moving small PBRT/PLY/glTF/BSDF fixtures into `Tests/Fixtures`; the audited render and PLY absolute-path skips are now covered by checked-in fixtures.
- Split CPU-only, GPU-optional, and external-scene test suites.
- Add CI that runs CPU tests on every PR and GPU smoke tests on a known Metal host.
- Done: add direct-lit native curve GPU fixture coverage with bounded expected behavior for a tiny direct-light case; representative fur-scene convergence still needs a separate trace/fixture.
- Done: add a headless GUI execution test that catches the stale-preview class by requiring first positive progress to carry a preview image.

### 12. Package/product boundaries are confused

Evidence:

- `Package.swift` has `RayLoom_Core`, `RayLoom_ArchitectKit`, `RayLoom_Architect`, and `mac_pbrt`, but the old renderer target is still an executable app target rather than reusable libraries.
- `project.yml` has deployment target `14.0`, while `Package.swift:8` declares `.macOS(.v26)`.
- CLI and GUI behavior still share `mac_pbrtApp.swift`.

Why this matters:

- Library clients cannot depend on the renderer without dragging app/UI concerns.
- Different build systems express different platform requirements.

Action:

- Split old renderer into library targets:
  - `RayLoomRendererCore`
  - `RayLoomRendererMetal`
  - `RayLoomRendererImport`
  - `RayLoomApp`
  - `rayloom-cli`
- Align SwiftPM and Xcode deployment targets.
- Move CLI argument parsing into a dedicated executable target.

### 13. Generated data and shader organization need a policy

Evidence:

- `RGBToSpectrum_sRGBTable.metalh` is 12,294 lines.
- Shader kernels are split somewhat, but `Kernels.metal` remains 7,851 lines.
- Shader refactor scripts were moved to `tools/shaders`, which is good, but generated payloads and shader binding contracts are still informal.

Why this matters:

- Generated payloads should be reproducible.
- Huge shader files slow review and make subtle rendering regressions harder to isolate.

Action:

- Add generator scripts and checksums for generated tables.
- Split shader kernels by pipeline stage and feature family.
- Add shader compile tests and minimal render goldens for representative paths.

### 14. Error handling is improving, but still inconsistent across app layers

Evidence:

- Architect services generally use typed errors.
- The audited renderer trap paths are much better: top-level Wavefront setup failures, SPPM failures, and texture-upload issues now have inspectable state, and the shared completion report surfaces them consistently to GUI and CLI.
- Older renderer/import code still mixes `nil`, warning logs, fallback objects, and silent `try?`.
- GUI paths still sometimes convert lower-level failures into generic user-facing messages, though the render path is less opaque than it was.

Why this matters:

- Production support needs actionable errors with recovery context.
- Silent fallbacks can make wrong renders look successful, especially in resource loading and scene import.

Action:

- Define renderer error domains:
  - `SceneBuildError`
  - `ResourceLoadError`
  - `RenderSetupError` / `WavefrontIntegrator.RenderSetupFailure`
  - `GPUResourceError`
- Include recovery/fallback information in errors and diagnostics.
- Keep surfacing render warnings in both CLI and GUI result summaries, and extend that pattern to scene import/resource loading.

## Production Readiness Roadmap

### Week 1: Make Main Green

- Done: fix `RayLoom_Architect` compile failure.
- Done locally: make `swift build` and `swift test` green.
- Done: route `WavefrontRenderLoop` direct logs through diagnostics.
- Done: gate Wavefront shader diagnostic counters behind the explicit GPU debug-readback diagnostics option.
- Done: centralize GPU render-option bit packing and test the Swift constants against the Metal shader constants.
- Done: replace the dummy density texture Metal allocation force unwrap with a guarded fallback.
- Done: replace `SPPMIntegrator` Metal fallback buffer/texture and encoder force unwraps with guarded diagnostics.
- Done: replace the main `WavefrontRenderLoop` command-buffer and encoder force unwraps with guarded diagnostics.
- Done: add Draco dependency validation and local bootstrap documentation.
- Done: split `RayLoomArchitectApp.swift` down to a tiny app entrypoint with focused SwiftUI files.
- Done: remove local generated build/log artifacts and make `tools/maintenance/preflight.sh --strict-hygiene` pass.
- Done: add a portable fixture preflight check so checked-in tests do not silently depend on personal Desktop/Downloads paths.
- Done: add a GitHub Actions strict-preflight workflow for PRs and `main`.
- Done: make the `RayLoom_Architect` Xcode Release app build mandatory in CI.
- Done locally: correct `script/build_and_run.sh` so release app runs build and launch the `mac_pbrt` RayLoom app target, not the Architect target.
- Done: add the Metal shader compile check to CI.
- Done: add the first scene fixture import job to CI.
- Done: add the first image-output smoke render to CI.
- Done: make the smoke render assert bounded decoded image-content metrics.
- Done: add the first checked-in render fixture metric comparison to CI.
- Done: add a second render fixture that exercises direct lighting and material color.
- Done: teach the render metric harness to compile a temporary Metal shader library so GPU `path` fixtures can run from SwiftPM CLI.
- Done: add a tiny GPU white-hair mesh render fixture with bounded neutral-channel metrics.
- Done: add a tiny CPU native-curve render fixture plus tiny GPU emissive and direct-lit diffuse analytic-curve render fixtures with bounded image metrics.
- Done: add a tiny GPU emissive-triangle render fixture with bounded neutral-channel metrics.
- Done: add a tiny GPU uniform infinite-light render fixture with bounded image metrics.
- Done: add tiny GPU uniform-grid and RGB-grid medium emission fixtures with bounded image metrics after fixing grid `Le` accumulation order against PBRT v4's medium-emission estimator.
- Done: add `tools/maintenance/compare_cloud_pbrt_v4.sh` as a manual PBRT-v4/RayLoom cloud parity harness. The first tiny 32x18, 32 spp comparison against the full `clouds.pbrt` scene on 2026-05-21 produced close channel means and RGB RMSE around 0.075 after stripping alpha; that is useful evidence, but not enough to close the richer volumetric parity gap.
- Done: extend the cloud parity harness so `CLOUD_SCENE=...` can target other full scenes. The Disney cloud scene exercises PBRT v4 `nanovdb`; the first 32x18, 16 spp comparison produced RGB RMSE around 0.129. The traced importer cause was not Monte Carlo noise: PBRT/NanoVDB reports 24,063,202 active voxels, while RayLoom's old leaf-mask-only densifier materialized 15,712,994; the missing 8,350,208 voxels exactly matched 16,309 active leaf tiles times 512 voxels. RayLoom now densifies those lower-node active leaf tiles, uses PBRT/NanoVDB's inclusive root active bbox, unpacks leaf voxel coordinates with NanoVDB's x-high/z-low bit order, and bounds-checks source coordinates before downsample division. `NanoVDBReaderTests.testDisneyCloudDensifiesActiveLeafTiles` pins a Disney active-tile coordinate. After consulting PBRT v4 `NanoVDBMedium` and NanoVDB `SampleFromVoxels`, NanoVDB-derived dense grids now preserve an explicit `textureCoordOffset` through `GridMedium`, `.loom`, GPU upload, `GPU_Medium`, and Metal medium texture sampling so PBRT/NanoVDB integer index samples align with Metal normalized 3D texture centers. A follow-up 32x18, 16 spp comparison remains at RGB RMSE 0.128341, so this pass fixed importer/sampler-contract debt but did not explain the remaining visual delta. Forcing native dense import with `RAYLOOM_NANOVDB_MAX_DENSE_VOXELS=134217728` did not improve the metric, switching colored light normalization to PBRT's direct `SpectrumToPhotometric(L)` rule over-brightened the scene in the current compact RGB/D65 GPU light path, and a PBRT-style fixed 64³ NanoVDB majorant experiment worsened the tiny comparison to RGB RMSE 0.133268 with RayLoom's current dense downsampled representation, so it was not kept. Remaining Disney parity work should move to medium sampling estimator details, film/sampler differences, explicit spectral light upload, or sparse NanoVDB sampling.
- Done: fix the full `matchbulb` scene's missing flames at the importer boundary after checking PBRT v4 `NanoVDBMedium::Create`, `NanoVDBMedium::Le`, and a verbose PBRT v4 render. The important correction is that the shipped matchbulb `.nvdb` files do contain real `temperature` grids. They are stored as concatenated NanoVDB streams: the first `NanoVDB0` stream contains `density`, and a later unaligned `NanoVDB0` stream contains `temperature`. PBRT's `nanovdb::io::readGrid()` scans those streams and reported matching active voxel counts for `density` and `temperature` plus max temperature around 0.97. RayLoom's pure-Swift reader only parsed the first stream and therefore incorrectly concluded the temperature grid was absent. `NanoVDBReader` now scans concatenated streams and uses unaligned binary loads; `SceneBuilder` now takes the real temperature grid path for matchbulb instead of the normalized-density fallback. GPU upload packs scalar density and scalar temperature into red/green channels of one 3D texture when both grids are present, keeping matchbulb's six flame media within the current medium texture binding budget without discarding PBRT's actual temperature data. A follow-up smoke check found another importer mismatch against PBRT/NanoVDB: `getValue()` / `SampleFromVoxels` sample stored leaf values even when `mValueMask` is off, while RayLoom had been using the active mask as a hard gate. The main matchbulb flame includes positive inactive leaf density values, including density 5.0 samples, so that gate removed real smoke/flame density before the GPU medium sampler ever ran. `NanoVDBReader` now copies all positive stored leaf values and still handles active internal tiles separately. `NanoVDBReaderTests.testMatchbulbNanoVDBStoresDensityAndTemperatureGridStreams`, `testSceneBuilderPreservesNanoVDBTemperatureEmissionParameters`, and the `.loom` grid-medium round-trip test cover the local matchbulb asset path. Remaining risk: the visual needs another app render check, but the prior inner-shell artifact should no longer be attributed to density-as-temperature fallback for this scene.
- Done: make `compare_cloud_pbrt_v4.sh` compile a fresh temporary Metal shader library and pass it via `RAYLOOM_METALLIB_PATH`; `MetalContext` now honors that explicit override before bundled/default libraries. This closes a real audit hole where SwiftPM CLI comparisons could silently exercise a stale `default.metallib`.
- Done: correct the Wavefront medium Henyey-Greenstein convention after checking PBRT v4 `HGPhaseFunction::p(wo, wi)`, `Sample_p(wo, ...)`, and wavefront medium direct-light sampling. Grid and homogeneous medium direct-light/continuation paths now use `wo` rather than `-wo`; the Disney distant-only 32x18, 64 spp comparison improved from RGB RMSE 0.117918 to 0.107788 after that pass. A PBRT `TraceTransmittance`-matched denominator cleanup was also made in grid-medium direct-light shadow transmittance.
- Done: correct medium direct-light MIS for delta lights after checking PBRT v4 `MediumScatterWorkItem` shadow-ray setup and `RecordShadowRayResult`. RayLoom now uses phase PDF zero for point, distant, spot, goniometric, and projection lights in medium NEE, while keeping phase PDF for infinite/area lights. This removed the distant-light-only low-bias in channel means: the 32x18, 64 spp distant-only Disney comparison now has RayLoom mean RGB 0.205167/0.197052/0.185117 vs PBRT 0.196895/0.193471/0.183674, with noisy tiny-render RGB RMSE 0.116648. Full Disney 32x18, 64 spp now has close means (RayLoom 0.311281/0.374755/0.538297 vs PBRT 0.307612/0.377846/0.542484) and RGB RMSE 0.115677.
- Done: extend the PBRT-v4 cloud harness with controlled sampler/filter/jitter mutations and use it to audit sampler plumbing. PBRT v4's wavefront media path generates `RaySamples` from the active sampler and then reuses `direct.uc`/`direct.u` for medium NEE; RayLoom's older grid/homogeneous medium branch still hard-coded some medium direct-light samples to `bdpt_ld_sample` or raw RNG. Direct light selection, environment samples, and bounded emissive-triangle samples now go through `bdpt_sampler_1d`, preserving the existing Sobol stream while making independent diagnostic runs actually use independent samples. The controlled independent/box/no-jitter Disney 32x18, 64 spp probe improved from RGB RMSE 0.120375 before this cleanup to 0.108356 after it. The harness also supports `PARITY_OUTPUT_EXT=exr` and uses PBRT `imgtool` for EXR channel stats/MSE when ImageMagick lacks an EXR delegate. Normal full Disney Sobol numbers remain RGB RMSE 0.115677, so remaining Disney parity work should investigate residual spatial/noise/spectral-light/sparse-NanoVDB differences rather than treating this as closed. An attempted one-line-ish switch to PBRT's `6 + 7 * depth` medium sample dimensions was rejected after measurement: it made the normal 32x18, 64 spp Disney run worse (RGB RMSE 0.122991) because RayLoom's current quasi-random helper is not PBRT's Sobol sampler. A follow-up sampler-family probe made the missing sampler parity visible: PBRT v4 produced different 16x9, 64 spp EXR stats for Sobol, Padded Sobol, and Z-Sobol, while RayLoom produced the same image for those non-independent families. Keep PBRT-style sampler/dimension parity as a real implementation project, not as isolated constant edits; until then, the shared setup path now warns users when GPU rendering approximates a non-independent sampler.
- 2026-05-22 smoke: reran the controlled Disney independent/box/no-pixel-jitter/no-wavelength-jitter harness at 16x9, 16 spp after the shared sampler-contract cleanup. The result is still too small/noisy for acceptance, but it keeps the PBRT-v4 comparison path exercised: PBRT mean RGB roughly 0.2686/0.3954/0.3894 vs RayLoom 0.2644/0.3854/0.3796, with PNG RGB RMSE 0.154901. This reinforces the current state rather than changing it: energy is roughly close in a tiny controlled probe, while spatial/noise/sampler parity is still open.
- Done: start PBRT-style sampler-dimension cleanup in shared Swift sampler code. After checking PBRT v4 `StartPixelSample`, `GetCameraSample`, `PaddedSobolSampler`, `ZSobolSampler`, `SobolSampler`, `PMJ02BNSampler`, PBRT's `SobolIntervalToIndex` tests, and wavefront camera/ray-sample generation, `Sampler` now exposes `startPixelSample(p:sampleIndex:dimension:)` and `getPixel2D()`; CPU integrators use those entry points for camera samples; Halton uses its pixel/sample-index setup path and PBRT-shaped pixel sample; Sobol pixel samples no longer advance the regular dimension stream; PMJ02BN pixel samples no longer advance the regular dimension stream; Padded Sobol 1D sampling now uses Sobol dimension 0 with dimension-specific hash/permutation; and Z-Sobol now advances dimension before deriving the sample hash. Tests now pin the key PBRT dimension contract: Halton/Sobol/PMJ regular streams clamp to dimension 2 after pixel dimensions, while Padded Sobol/Z-Sobol/Stratified start at the requested dimension. The PMJ parser and sampler constructor now share the PBRT-derived 65,536-sample table limit, so helper paths cannot bypass scene-parser validation and the cap cannot drift between call sites. This is CPU/shared sampler groundwork only. The full PBRT `SobolIntervalToIndex` matrix-table port, PBRT's Sobol pixel-cell remap, PBRT's PMJ tiled pixel-sample table, and the GPU path still need a real PBRT-style sampler/dimension implementation, and GPU rendering still warns for non-independent sampler approximation.
- Done: tighten GPU camera sampling after rechecking PBRT v4 wavefront camera generation, `GetCameraSample`, and SPPM visible-point generation. Main wavefront camera wavelength, pixel-filter, and perspective lens samples now all go through the render-option-aware `bdpt_sampler_1d` helper instead of mixing helper calls, direct low-discrepancy calls, and raw RNG. SPPM visible-point filter/lens samples now use the same named camera sample dimensions, while preserving SPPM's PBRT-style pass-wide wavelength packet. This fixes `independent` sampler-policy bypasses in GPU camera paths and gives camera sample dimensions named Metal constants guarded by `GPURenderOptionsTests`. Tiny Disney cloud smoke runs after the main wavefront cleanup stayed in the previous noisy harness band: independent/box/disabled-pixel-jitter with wavelength jitter enabled at 16x9, 16 spp produced close means and PNG RGB RMSE 0.153148; the default scene at 16x9, 16 spp produced close means and RGB RMSE 0.167207. This is useful cleanup for Disney/cloud diagnostic runs, but it is still RayLoom's compact GPU sampler stream rather than exact PBRT Sobol/Z-Sobol parity.
- Done: centralize the remaining obvious GPU sample-dimension magic numbers in `KernelsCore.metalh` after rechecking PBRT v4 wavefront `RaySamples` generation. This is intentionally a no-behavior cleanup: RayLoom still uses its compact GPU sample layout, but the wavefront medium NEE, SPPM camera-continuation direct-light/phase samples, SPPM light-subpath medium phase samples, and SPPM camera-lens connection samples now call named helpers instead of embedding `8/16/24/26/29 + depth` literals in `Kernels.metal`. `GPURenderOptionsTests` pin those helpers and verify the shader call sites use the names, so future PBRT-style sampler parity work has an explicit replacement boundary.
- Open after the RNG audit: surface material kernels still diverge from PBRT v4's wavefront sampler contract. PBRT generates `RaySamples` once per ray segment and uses `raySamples.indirect.uc/u` for BSDF sampling, `raySamples.indirect.rr` for Russian roulette, and `raySamples.direct.uc/u` for direct-light selection/light sampling. RayLoom has now started that migration rather than leaving the gap purely theoretical: `GPU_Ray` carries the render seed, compact surface sample slots are named in `KernelsCore.metalh`, the matte/DiffuseTransmission shader uses those slots for direct-light selection/light samples, indirect cosine/branch samples, and Russian roulette, the glass/thin-dielectric shader uses them for the same main BSDF/direct-light/roulette decisions, and the metal/conductor shader now uses the compact indirect BSDF and Russian-roulette slots for both rough and effectively smooth conductor bounces after rechecking PBRT v4's `RaySamples.indirect` contract. The remaining direct surface-kernel Russian-roulette calls have also been routed through the named compact RR slot, so mirror, coated/plastic, and hair bounces no longer terminate paths from ad hoc local RNG draws. Direct-light selection plus infinite/area light samples for metal, coated/plastic, and hair now also consume the named compact direct-light slots, matching PBRT v4's `raySamples.direct.uc/u` shape instead of local `rng_dl` draws. The simple coated/plastic branch now uses compact indirect BSDF select/X/Y slots; layered coated-diffuse/coated-conductor also passes those same `uc/u` values into the entrance-interface sample of the Metal `LayeredBxDF::Sample_f` equivalent, matching PBRT's initial `top.Sample_f(wo, uc, u)` / `bottom.Sample_f(wo, uc, u)` boundary while intentionally leaving the deeper random walk on its local RNG stream for a separate PBRT-backed pass. Hair now uses the compact indirect select/X/Y slots in the same shape as PBRT's `HairBxDF::Sample_f(wo, uc, u)`, including remapping `uc` within the selected scattering-order interval for azimuthal sampling. Added a rough-dielectric `glass_sphere` render metric fixture to cover the first migrated glass path at the product boundary. The remaining material-specific surface kernels still derive deeper layered random-walk and disabled/secondary emissive-NEE decisions from local RNG streams, so non-independent GPU sampler families remain approximate beyond the camera/medium paths and the migrated matte/glass/metal/coated/hair direct-light and RR boundary. The shared GPU sampler warning still correctly names surface BSDF/direct-light sampling explicitly. Continue migrating behind this PBRT-backed sample boundary with image comparisons; do not replace scattered RNG calls without checking PBRT v4 first.
- Open after the glass-of-water regression: the GPU BDPT/SPPM hybrid is not production-grade for nested specular dielectric scenes. After consulting PBRT v4 BDPT `ConnectBDPT`, `MISWeight`, and smooth dielectric sampling, a reduced glass-of-water comparison showed PBRT v4 bright glass/ice coverage, RayLoom's stable GPU wavefront path visible glass/ice content, and RayLoom's GPU BDPT path mostly black even at 256 spp. Scene-requested PBRT `bdpt` now defaults to the stable GPU wavefront renderer; the hybrid remains explicitly selectable as `gpubdpt` / "GPU BDPT (Experimental)" until its vertex storage, specular-chain handling, direct-light strategy, and PDF/MIS bookkeeping are audited end to end against PBRT v4.
- Done: make the render metric harness accept absolute `RENDER_FIXTURE_DIR` overrides, so temporary renderer-contract probes work outside the repo fixture tree.
- Done: front-load render fixture scene/metrics pairing and required-metadata validation before expensive render fixture builds.
- Done: extract the shared `RenderConfigurationResolver` / `RenderOutputWriter` path so GUI and CLI no longer maintain separate output/aggregate-render-setup/film/integrator-construction/integrator-display/sampler/camera-resolution/camera-warning/completion-report policy.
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
- Done: introduce `RenderSessionController` so GUI render progress, rendering status, completion warnings, start time, and cancellation token have a focused owner instead of living as scattered `ContentView` state.
- Done: introduce `RenderScenePreparation` so cached parse reuse, selected scene parsing/Blender conversion, fallback scene construction, and import metadata propagation are no longer embedded in the render task body.
- Done: introduce `RenderIntegratorSetup` so shared setup resolution, setup diagnostics, integrator construction, and Wavefront denoiser wiring are no longer embedded in the render task body.
- Done: introduce `RenderExecution` so progress-preview throttling, cancellation closure plumbing, and completion-report creation are no longer embedded in the render task body.
- Done: introduce `RenderTaskFailurePresentation` so render failure/cancellation/no-geometry/GPU setup status policy is explicit and covered by tests.
- Done: introduce `RenderFinalization` so GUI diagnostics summary text, optional debug artifacts, default output writing, and final preview image creation are no longer embedded in the render task body.
- Next: decide whether image snapshots are worth the maintenance cost; otherwise continue with metric fixtures for specific renderer contracts, especially media, measured BSDFs, and fur performance/convergence.

### Week 2: Stabilize Boundaries

- Add the remaining renderer-contract fixtures first: production-scale measured BSDF, richer volumetric parity cases, and fur performance/convergence behavior. A small rough-dielectric glass fixture now covers the first migrated glass sampler path, but it is not a substitute for PBRT-v4 image parity.
- Continue splitting `WavefrontRenderLoop.swift`: medium upload, light/emissive upload, collected scene buffer upload, and top-level AS assembly are extracted; the next meaningful split is the scheduler, not another cosmetic line-count move.
- Continue expanding shared render-session policy only where it removes real duplication; output, film, integrator, sampler, camera-resolution, camera-warning, and completion-report policy are now shared, the first fixture-facing metadata boundary is in the render metric harness, the first categorized warning-detail popover is in the status bar, lifecycle state is helper-owned, completion warnings now retain and summarize camera, film, and texture fallback categories, scene preparation has a focused helper, integrator setup has a focused helper, execution has a focused helper with an early-preview contract, failure presentation has a focused helper, and finalization has a focused helper. The remaining boundary work is now lower-value than media, BSDF, and fur performance/convergence coverage.
- Continue reducing `ArchitectWorkspaceView.swift` by extracting workspace actions/controllers; the app entrypoint is now 18 lines.
- Replace the current local Draco unsafe-flag policy with a CI-ready dependency strategy.

### Week 3: Harden Inputs and Contracts

- Add typed errors for render setup and resource loading.
- Done for first spectral resource-loader pass: malformed `srgb_spectrum_table.bin` payloads are validated and covered by tests.
- Done for first subdivision pass: malformed loop-subdivision topology is validated and covered by tests.
- Done for first glTF sparse-accessor pass: sparse accessors use typed schema, checked sparse index/value decoding, and malformed-count/index coverage.
- Done for first ArchitectKit import boundary pass: oversized OBJ inputs are rejected before parsing, OBJ/MTL text parsing now streams lines with per-line caps, active missing glTF geometry/instancing buffers, missing OBJ/glTF material textures, and escaped OBJ/glTF resource paths are reported through asset references/warnings, escaped texture paths are confined during core-render handoff, and malformed Draco payloads, negative accessor counts, and invalid buffer-view ranges are covered without unchecked Swift array/range construction.
- In progress: add shader/Swift binding constants or generated manifests.
- Move Wavefront path scheduling away from per-bounce CPU waits/counter readbacks.
- Extract format-specific importer services, and add richer malformed glTF fixtures for instanced geometry.
- Add diagnostics sinks and run-specific artifact directories.

### Week 4: CI and Release Discipline

- Done: add CI for strict SwiftPM preflight.
- Done: add CI for the `RayLoom_Architect` Xcode Release app build.
- Done: add CI for Metal shader compilation.
- Done: add CI for representative scene fixture imports.
- Done: add CI for a generated image-output smoke render.
- Done: add CI for the first checked-in render fixture metric comparison.
- Add more fixture comparisons only where the image metric is stable enough to be useful.
- Define release artifact creation and signing steps.
- Add a production readiness checklist to PR review.

## Bottom Line

This is not a throwaway codebase. There is real engineering here, especially in the renderer and the emerging Architect domain layer. But production quality is mostly about boring repeatability: clean builds, controlled dependencies, deterministic tests, recoverable failures, and small enough modules that humans can keep the system in their head.

Right now the project is close enough to be worth hardening, and far enough from production that shipping it as-is would be asking future-you to carry a pager with a guilty conscience.
