# Source Code Quality Assessment - 2026-05-14

Reviewer stance: critical but fair. Goal: production quality.

## Verdict

The codebase is not production-ready today. It is a serious renderer and app prototype with meaningful technical depth, but production quality needs a hard stabilization pass before more features land.

Current grade after the latest 2026-05-15 reassessment: B- for renderer core progress, C+ for product engineering readiness.

The strongest parts are the growing regression suite, the recent diagnostics work, the renderer decomposition, the shared GUI/CLI render configuration path, the architecture-domain model/test coverage in `RayLoom_ArchitectKit`, and the local/CI preflight gates. The weakest parts are representative renderer coverage, Wavefront scheduler utilization, dependency policy, oversized orchestration files, product boundaries, and still-incomplete Swift/Metal contract hardening.

## First-Principles Reassessment Addendum - 2026-05-15

The bunny-fur incident changed the priority ordering. It exposed a production-quality gap that the existing assessment understated: renderer changes are still being validated mostly by generic smoke tests, not by user-visible scene contracts. The app can now build and survive more failures, but a renderer is only production-quality when representative scenes stay visually and interactively correct while performance work lands.

What the incident proved:

- A correct-looking low-level fix can still ship a broken user workflow. The bunny-fur material path was fixed, then a Release-app crash exposed a Metal encoder-ordering bug, then a performance readback optimization made the early GUI preview appear black at `6 / 8192` spp.
- Our fixture suite is too thin for renderer behavior. Checked-in render fixtures now include tiny GPU Wavefront white-hair mesh, emissive-triangle, and uniform infinite-light fixtures, but there is still no checked-in native curve/fur scene that asserts early-preview nonblack output, curve response, or convergence/progress behavior.
- Build success and gross image metrics are necessary but insufficient. `swift build`, smoke PNG validation, and warning checks did not represent the bunny-fur workflow closely enough.
- The Wavefront scheduler still has CPU/GPU synchronization as a design smell, not just an optimization opportunity. The loop still waits after every bounce, reads queue counters on the CPU, and uses CPU state to decide path termination. This is a measurable production risk for hair/fur and other many-path scenes.
- Observed bunny-fur GPU utilization remains minimal during rendering even after the crash and early-preview fixes. Do not treat the first utilization cleanup as sufficient; this still needs real GPU trace evidence and scheduler work.
- GUI behavior needs its own renderer-facing contracts. A final image can be correct while live preview is broken, stale, or misleading.

Updated production-readiness call:

- Internal development: acceptable only if renderer changes include a scene-specific regression check or a written reason one is not practical.
- Private alpha / trusted-user testing: plausible for noncritical use, but hair/fur/heavy Wavefront scenes must be treated as known-risk areas until they have fixtures and trace evidence.
- Public beta: still no. The app needs representative GPU-render fixtures, early-preview assertions, and performance traces before it can credibly ask users to trust long renders.
- Production release: no.

Updated top priorities:

1. Add representative renderer-correctness fixtures before further renderer optimization: native hair/fur curves, GUI early-preview behavior, image environment maps, media, measured BSDFs, and texture fallback. Direct lighting, emissive triangles, uniform infinite lighting, and a tiny white-hair mesh now have first metric fixtures, but they are not enough.
2. Add an early-preview/progress contract for GUI Wavefront renders so performance throttling cannot leave the user staring at a black/stale image while samples advance.
3. Replace CPU-driven Wavefront bounce termination with GPU-side scheduling/indirect dispatch or another design that removes per-bounce CPU waits and counter readbacks.
4. Continue the Swift/Metal binding-contract work toward a generated or shared manifest.
5. Continue replacing render setup silent returns with typed `RenderSetupError` / `GPUResourceError` flows that tests and UI can inspect.
6. Turn dependency/bootstrap and release packaging into a reproducible CI/release policy.

## First-Principles Reassessment - 2026-05-15

Production quality means the project can be built, tested, shipped, diagnosed, and changed without relying on local tribal knowledge or hoping the renderer happens to keep working. From that standard, RayLoom is materially healthier than it was at the start of this audit, but still not production-ready.

What changed:

- Build health is no longer the main blocker. Local SwiftPM build/test/preflight work has been made green, release-target confusion was corrected, and CI definitions now exist for strict preflight, shader compilation, scene fixture import, smoke render, render metric checks, and the Architect release build.
- Crash resistance is much better in the audited paths. Several user-controlled malformed inputs and GPU allocation failures now degrade through diagnostics, fallbacks, empty results, or early guarded returns instead of terminating the process.
- The renderer is no longer one hopeless integration blob. `WavefrontIntegrator.swift` is a facade, `WavefrontRenderLoop.swift` is down to 1,123 lines from its original 2,043-line state, and medium upload, light/emissive upload, collected scene buffer upload, and top-level AS assembly now live in focused extension files.
- Diagnostics are less reckless. Debug prints and artifacts are mostly behind the diagnostics system, and fixed debug artifact paths were replaced with explicit artifact-directory routing.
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
- Public beta: not yet; needs typed render errors, binding-contract hardening, representative render fixture coverage, early-preview assertions, and release/dependency cleanup.
- Production release: no.

Top priorities from here:

1. Add targeted renderer-correctness fixtures for the gaps that still matter most: native curve/fur geometry, GUI live-preview progress, image environment maps, media, measured BSDF paths, and texture fallback.
2. Create a single source of truth for Swift/Metal binding indices and resource limits.
3. Replace CPU-driven Wavefront bounce scheduling with GPU-side scheduling/indirect dispatch where practical.
4. Continue replacing render setup silent returns with typed `RenderSetupError` / `GPUResourceError` flows that tests and UI can inspect.
5. Turn the Draco/dependency bootstrap into a documented CI/release policy, not just a local survival kit.
6. Keep splitting by behavior, not by line count: kernel scheduling, denoiser bridge, render configuration resolution, and package boundaries are better next targets than moving code for sport.

2026-05-15 status: priority 1 now has a named Swift/Metal binding-contract layer, parser-backed tests, and a CI gate. Priority 2 has started in the Wavefront path with `WavefrontIntegrator.RenderSetupFailure` plus `lastRenderSetupFailure` for top-level setup/resource/encoder failures. The SPPM path now has `SPPMIntegrator.RenderFailure` plus `lastRenderFailure` for Wavefront build-only failures, missing shared GPU resources, SPPM allocations, command buffers, and encoders. Texture upload now records `WavefrontIntegrator.TextureUploadIssue` values for material texture slot exhaustion, image load/decode failures, GPU texture allocation failures, skipped optimization, and skipped mipmap generation. The GUI and CLI paths surface these failure/warning states instead of writing a misleading output with no context. RayLoom now keeps completed-render warnings in status-bar state instead of only putting them in a transient status string. A missing-texture warning fixture, headless `--build-only` setup mode, and CI warning check now guard the CLI surfacing contract. The same fixture also exposed and now covers a Wavefront command-encoder ordering bug in the ray-generation pass; the 2026-05-15 bunny-fur Release-app crash report matches that bug in the stale launched bundle. The fur-scene UI path was also hardened so render startup cancels scene-graph building and inspector curve area no longer tessellates every strand. The first fur-scene utilization cleanup is in place: GPU film accumulation now spans samples, CPU readback folds deltas at a throttled cadence when denoising is off, and ray generation no longer waits on the CPU before the bounce loop. The render metric harness now compiles a temporary Metal shader library, accepts absolute `RENDER_FIXTURE_DIR` overrides, and tiny checked-in GPU `path` fixtures guard basic nonblack white-hair mesh response, emissive-triangle output, and uniform infinite-light environment output. The shared `RenderConfigurationResolver` / `RenderOutputWriter` path now keeps GUI and CLI output-writing, camera-resolution, film-construction, sampler, integrator-alias, integrator-construction, integrator-display, max-depth, GPU-camera-approximation, setup-warning, texture-warning extraction, and post-render completion reporting decisions aligned. A native analytic-curve attempt still rendered black even though debug counters showed curve hits, so curve/fur geometry remains a separate correctness gap. A homogeneous-medium fixture probe was not checked in because the current candidates either saturated or went black instead of producing a useful bounded signal. This still needs a fuller user-facing warning panel, early-preview/progress assertions, native curve/fur correctness coverage, stable media/BSDF fixtures, and real GPU trace evidence for the remaining utilization gaps.

## Verification

Commands run on 2026-05-14:

- `git diff --check`: passed.
- `swift build`: passed after fixing the `RayLoom_Architect` SwiftUI style mismatch.
- `swift test`: passed. XCTest executed 148 tests with 2 skipped and 0 failures; Swift Testing executed 134 tests with 0 failures.
- `tools/maintenance/check_repo_hygiene.sh`: passed after removing local generated build/log artifacts.
- `tools/maintenance/preflight.sh --strict-hygiene`: passed. This now covers Git submodule configuration, Draco dependency validation, whitespace checks, `swift build`, `swift test`, and repository hygiene.

Additional spot checks during the 2026-05-15 reassessment:

- `wc -l` on the major hotspots listed below.
- Static scan for common Swift trap/debug patterns under `Sources` and `Tests`.
- Source/test file count scan: 219 Swift/Metal/C/C++ source-like files under `Sources` and `Tests`, 53 files under `Tests`, and roughly 342 test declarations by simple `func test` / `@Test` scan.
- `swift test --filter RenderSetupFailureTests`: passed after the render setup failure and texture warning surfacing work.
- `tools/maintenance/check_render_warnings.sh`: passed with a full Release Wavefront render of the missing-texture warning fixture.
- `tools/maintenance/check_smoke_render.sh`: passed after the bunny-fur crash fix.
- Temporary homogeneous-medium fixture probes: not promoted to checked-in coverage because the candidate metric was not discriminating enough.
- `swift test --filter RenderConfigurationResolverTests`: passed after extracting shared GUI/CLI render configuration policy, setup-warning policy, completion-report policy, integrator construction/display, film construction, output writing, and GUI render teardown helpers.
- `swift test --filter UserInputRecoveryTests`: passed after replacing fixed `/tmp` test paths with `FileManager.default.temporaryDirectory` paths.
- `swift test --filter 'RenderTests|PLYParserTests'`: passed after replacing absolute-path fixture skips with checked-in render and PLY fixtures.
- `tools/maintenance/check_portable_test_fixtures.sh`: passed after adding a preflight guard against personal absolute paths and XCTest external-fixture skips in tests/sources/config.
- `python3 -m py_compile` on the maintenance/shader Python helpers and `ruby -c` on the Xcode maintenance helpers: passed after removing machine-specific checkout paths from those scripts.
- `swift build`: passed after the latest `ContentViewRendering` render teardown cleanup.
- `tools/maintenance/check_render_fixture_metrics.sh`: passed after the latest shared completion-report and render teardown cleanup.
- `git diff --check`: passed after the latest render teardown cleanup.
- `./script/build_and_run.sh --verify`: built and launched the actual `mac_pbrt` Release app bundle.
- `wc -l` after the bunny-fur fixes: `WavefrontRenderLoop.swift` is 1,123 lines, `WavefrontLightUpload.swift` is 761 lines, `WavefrontSceneResources.swift` is 574 lines, `Kernels.metal` is 7,859 lines, `SceneBuilder.swift` is 2,919 lines, and `LoomFormat.swift` is 2,706 lines.
- `find Tests/Fixtures -type f` now includes eleven checked-in render fixture files: smoke AO scene/metrics, direct red sphere scene/metrics, white hair mesh scene/metrics, emissive triangle scene/metrics, infinite light sphere scene/metrics, and a missing-texture warning scene. The render-metric harness now compiles a temporary `default.metallib`, so GPU/Wavefront fixture scenes can run through the SwiftPM CLI path.
- Static Wavefront scheduling spot check still finds `waitUntilCompleted` and CPU counter readbacks in `WavefrontRenderLoop.swift`; these are now explicit scheduler debt rather than incidental debug code.
- User observation: bunny-fur rendering still shows minimal GPU utilization. This was recorded without attempting another fix in this pass.

Progress since this assessment was first written:

- Fixed `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406` by making the ternary return `Color` consistently.
- Routed direct `WavefrontRenderLoop` status/debug output through `DiagnosticsLogger`; this file no longer has direct `print(` calls.
- Guarded dummy 3D density texture allocation in `WavefrontRenderLoop` instead of force-unwrapping the Metal allocation.
- Fixed EPW weather DNI override behavior so weather-backed sun-study samples keep direct radiation even when the synthetic sample's solar altitude is below the clear-sky sun threshold.
- Added `tools/maintenance/check_repo_hygiene.sh` and expanded `.gitignore` for logs and `tmp/`.
- Added `tools/maintenance/check_draco_dependency.sh` so local Draco dependency failures are explicit.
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
- Corrected the release run helper to build and launch the actual RayLoom app target (`mac_pbrt` scheme, `com.mac-pbrt.mac-pbrt`) instead of `RayLoom_Architect`.
- Hardened `RGBToSpectrumTable` resource loading so missing, truncated, or invalid spectral-table data no longer terminates the process. Added malformed payload tests in `SpectralTests`.
- Hardened `LoopSubdivision` topology handling so out-of-range indices, degenerate faces, non-manifold edges, and unused vertices no longer terminate the process. Added `LoopSubdivisionTests`.
- Hardened `SPPMIntegrator` Metal allocation and encoder setup so fallback buffers/textures, hash-grid allocation, command buffers, and compute/blit encoders report diagnostics and return instead of force-unwrapping allocation failures.
- Hardened the main `WavefrontRenderLoop` scheduler's command-buffer and compute/blit encoder creation. The audited wavefront render loop and SPPM paths now have no scanned Metal command-buffer/encoder force unwraps.
- Hardened `MIPMap` texture sampling and URL handling. Float/Spectrum interpolation now uses typed `MIPMapSample` interpolation instead of runtime `as!` casts, and invalid texture URL strings now warn/fallback instead of force-unwrapping.
- Hardened `Vector3` dynamic subscripting and AppKit coder initializers. Invalid vector indices now clamp with a debug diagnostic, while programmatic-only AppKit views fail coder initialization instead of terminating.
- Hardened the base `Texture` evaluation path. `Texture<T>` is now constrained to supported sample values and returns typed Float/Spectrum fallbacks with a debug diagnostic instead of terminating through an abstract-method `fatalError`. Added `TextureTests` coverage.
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
- Added `RenderConfigurationResolver` so GUI and CLI render setup share camera resolution lookup, film construction, sampler override construction, integrator alias mapping, integrator construction, integrator display naming, max-depth override clamping, GPU-camera approximation policy, setup warning generation, texture warning extraction, and post-render completion reporting. Added `RenderOutputWriter` so GUI Save Image, GUI render output, and CLI output share image encoding behavior. Added `RenderConfigurationResolverTests`. `ContentViewRendering` now also centralizes render teardown/status updates through small `finishRender` helpers instead of repeating state-reset blocks across every failure/cancellation/success path.
- Replaced the two audited absolute-path fixture skips with checked-in fixtures: `RenderTests` now renders `Tests/Fixtures/render/direct_red_sphere.pbrt` through the CPU SimplePath integrator, and `PLYParserTests` now parses `Tests/Fixtures/ply/simple_quad.ply`.
- Added `tools/maintenance/check_portable_test_fixtures.sh` to keep personal absolute paths and XCTest external-fixture skips out of production sources/tests/config, and wired it into `tools/maintenance/preflight.sh`.
- Converted maintenance, shader-refactor, and manual-test helper scripts away from personal absolute paths. Production helpers now resolve paths from the repo root; manual probes now require explicit `RAYLOOM_MANUAL_*` inputs for external scenes/images.
- Replaced the duplicated `/tmp/output.png` GUI/CLI fallback with `RenderOutputWriter.defaultOutputURL`, backed by `FileManager.default.temporaryDirectory`, and updated CLI/help text to describe the system temporary-directory default.

The package is now build/test/preflight green locally. The current workspace is improving but still should not be treated as production-ready until dependency policy, renderer correctness coverage, typed render setup errors, remaining monoliths, crash paths, and Swift/Metal contracts are hardened.

## Scope Snapshot

Static scan:

- About 177 Swift/Metal/C/C++/header source-like files under `Sources`.
- About 219 Swift/Metal/C/C++/header source-like files under `Sources` and `Tests`.
- About 83,391 lines across `Sources` and `Tests` for Swift/Metal/C++/headers.
- `Sources/mac_pbrt` plus renderer tests: about 74,284 lines.
- `Sources/mac_pbrt` alone: about 69,590 lines.
- `Sources/RayLoom_ArchitectKit` plus tests: about 13,808 lines.

Largest hotspots:

- `Sources/mac_pbrt/Shaders/RGBToSpectrum_sRGBTable.metalh`: 12,294 lines, generated lookup payload.
- `Sources/mac_pbrt/Shaders/Kernels.metal`: 7,859 lines.
- `Sources/RayLoom_Architect/RayLoomArchitectApp.swift`: 18 lines, down from 3,942 after mechanical view extraction.
- `Sources/RayLoom_Architect/ArchitectWorkspaceView.swift`: 600 lines.
- `Sources/mac_pbrt/Core/SceneBuilder.swift`: 2,919 lines.
- `Sources/mac_pbrt/Core/LoomFormat.swift`: 2,706 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`: 1,123 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontSceneResources.swift`: 574 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift`: 761 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontMediumUpload.swift`: 279 lines.
- `Sources/mac_pbrt/Core/RenderConfigurationResolver.swift`: 330 lines.
- `Sources/mac_pbrt/Views/ContentViewRendering.swift`: 346 lines.

## What Is Working

- The project has real rendering ambition: measured BSDFs, spectral-ish paths, glTF import, GPU wavefront rendering, media, denoising hooks, scene preview, and architectural workflows.
- The recent split of `WavefrontIntegrator` and `ContentView` was worthwhile. The facade files are much smaller and the system is less hopeless to reason about.
- The shared `RenderConfigurationResolver` / `RenderOutputWriter` path removed a meaningful amount of duplicated GUI/CLI render policy. That is the right kind of refactor: one behavioral owner, not just fewer lines.
- `ContentViewRendering` now has centralized render teardown helpers. It is still a view extension doing orchestration, but the state-reset behavior is no longer copy-pasted across every branch.
- Diagnostics cleanup is moving in the right direction. Many previously unconditional logs/readbacks are now gated.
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

- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` is 1,123 lines after medium upload, light upload, collected scene buffer upload, top-level AS assembly extraction, and the bunny-fur crash/performance/preview fixes.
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

- Status: addressed for `LoopSubdivision` on 2026-05-15. Topology validation rejects out-of-range indices, degenerate faces, and non-manifold edges; traversal now tolerates unused vertices and broken adjacency by returning safe fallbacks instead of process traps.
- Status: addressed for `RGBToSpectrumTable` on 2026-05-15. Missing/unreadable app resources now log a diagnostic and degrade to grayscale spectrum fallback; malformed binary payloads throw validation errors in the testable initializer.
- Status: addressed for base `Texture` evaluation on 2026-05-15. `Texture<T>` is constrained to supported sample values and returns a typed fallback with a debug diagnostic instead of terminating.
- Status: addressed for `Vector3` on 2026-05-15. Invalid dynamic subscripts now clamp and emit a debug diagnostic instead of terminating.
- `WavefrontRenderLoop` dummy density texture allocation plus the audited Wavefront/SPPM command-buffer and encoder setup are now guarded. A 2026-05-15 scan for the audited Swift trap patterns (`as!`, `try!`, `fatalError`, forced texture URL construction, and forced Metal command-buffer/encoder creation) returns no matches under `Sources/mac_pbrt`; remaining force unwraps are currently optional-value unwraps in validated branches, not the audited crash patterns.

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
- `ArchitecturalSceneImport.swift` is 2,372 lines and performs JSON parsing, OBJ parsing, asset resolution, preview generation, compressed geometry handling, sparse accessor handling, material extraction, and cleanup summaries in one service.
- OBJ import reads full text into memory at `ArchitecturalSceneImport.swift:194`.
- glTF preview code uses dictionary-based JSON access heavily rather than typed decoding at many inner layers.

Why this matters:

- Architecture imports are user-controlled, often large, and often ugly.
- Dictionary-driven parsing is flexible but error-prone, and memory-heavy full-file reads do not age well.

Action:

- Split import by format: `OBJSceneSummarizer`, `GltfSceneSummarizer`, `GltfAccessorReader`, `ImportAssetResolver`.
- Use typed decoders for top-level glTF schema where practical.
- Add file-size limits and streaming/parsing strategies for large OBJ.
- Keep malformed fixture coverage expanding, especially sparse accessors and Draco paths.

### 10. Diagnostics is useful but still not production observability

Evidence:

- `DiagnosticsLogger` is currently level-based with stdout as the sink.
- Remaining direct prints are concentrated in CLI user-facing output, the diagnostics stdout sink, and false positives such as `materialFingerprint`.
- Status: the audited fixed `/tmp/mac_pbrt...` debug artifact paths in `WavefrontTextureUpload.swift` and `ContentViewRendering.swift` now go through `DiagnosticsLogger.debugArtifactURL(named:)`.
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
- Checked-in render fixtures currently cover smoke AO, one direct-light red sphere, one tiny GPU white-hair mesh fixture, one tiny GPU emissive-triangle fixture, one tiny GPU uniform infinite-light fixture, and missing-texture warnings.
- There is no checked-in native curve/fur render fixture, no early-preview assertion, and no performance/utilization trace baseline for heavy Wavefront scenes.
- Bunny-fur rendering has been observed to leave GPU utilization minimal; this is now a tracked performance readiness issue, not a solved item.

Why this matters:

- Tests that skip local fixtures do not protect CI; the audited renderer/PLY skips are now gone.
- GPU-required tests should be explicit and separate from CPU-only tests.
- The bunny-fur crash and black-preview regression both slipped through the existing checks because the checks did not represent that scene class or GUI progress behavior.

Action:

- Continue moving small PBRT/PLY/glTF/BSDF fixtures into `Tests/Fixtures`; the audited render and PLY absolute-path skips are now covered by checked-in fixtures.
- Split CPU-only, GPU-optional, and external-scene test suites.
- Add CI that runs CPU tests on every PR and GPU smoke tests on a known Metal host.
- Add native curve/fur GPU fixture coverage with bounded expected behavior: nonblack early preview by sample 1-8, curve/fur response, and stable final image metrics at a tiny resolution.
- Add a GUI-facing preview/progress test or headless equivalent that catches stale/black preview frames while sample count advances.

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
- Shader kernels are split somewhat, but `Kernels.metal` remains 7,859 lines.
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
- Done: add a tiny GPU emissive-triangle render fixture with bounded neutral-channel metrics.
- Done: add a tiny GPU uniform infinite-light render fixture with bounded image metrics.
- Done: make the render metric harness accept absolute `RENDER_FIXTURE_DIR` overrides, so temporary renderer-contract probes work outside the repo fixture tree.
- Done: extract the shared `RenderConfigurationResolver` / `RenderOutputWriter` path so GUI and CLI no longer maintain separate output/film/integrator-construction/integrator-display/sampler/camera-resolution/camera-warning/completion-report policy.
- Next: decide whether image snapshots are worth the maintenance cost; otherwise continue with metric fixtures for specific renderer contracts, especially native curve/fur coverage.

### Week 2: Stabilize Boundaries

- Add the remaining renderer-contract fixtures first: native GPU curve/fur, image environment-map lighting, media, measured BSDF, and GUI early-preview/progress behavior.
- Continue splitting `WavefrontRenderLoop.swift`: medium upload, light/emissive upload, collected scene buffer upload, and top-level AS assembly are extracted; the next meaningful split is the scheduler, not another cosmetic line-count move.
- Continue expanding shared render-session policy only where it removes real duplication; output, film, integrator, sampler, camera-resolution, camera-warning, and completion-report policy are now shared, but setup-check and fixture-facing contracts still need a cleaner boundary.
- Continue reducing `ArchitectWorkspaceView.swift` by extracting workspace actions/controllers; the app entrypoint is now 18 lines.
- Replace the current local Draco unsafe-flag policy with a CI-ready dependency strategy.

### Week 3: Harden Inputs and Contracts

- Add typed errors for render setup and resource loading.
- Done for first spectral resource-loader pass: malformed `srgb_spectrum_table.bin` payloads are validated and covered by tests.
- Done for first subdivision pass: malformed loop-subdivision topology is validated and covered by tests.
- In progress: add shader/Swift binding constants or generated manifests.
- Move Wavefront path scheduling away from per-bounce CPU waits/counter readbacks.
- Add malformed subdivision, glTF sparse/Draco, OBJ large-file, and missing-resource tests.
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
