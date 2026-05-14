# Source Code Quality Assessment - 2026-05-14

Reviewer stance: critical but fair. Goal: production quality.

## Verdict

The codebase is not production-ready today. It is a serious renderer and app prototype with meaningful technical depth, but production quality needs a hard stabilization pass before more features land.

Current grade: B- for renderer core progress, C for product engineering readiness.

The strongest parts are the growing regression suite, the recent diagnostics work, the start of renderer decomposition, the architecture-domain model/test coverage in `RayLoom_ArchitectKit`, and the new local preflight gate. The weakest parts are dependency policy, oversized orchestration files, global mutable state, force-crash paths, and hard-coded Swift/Metal contracts.

## Verification

Commands run on 2026-05-14:

- `git diff --check`: passed.
- `swift build`: passed after fixing the `RayLoom_Architect` SwiftUI style mismatch.
- `swift test`: passed. XCTest executed 148 tests with 2 skipped and 0 failures; Swift Testing executed 134 tests with 0 failures.
- `tools/maintenance/check_repo_hygiene.sh`: passed after removing local generated build/log artifacts.
- `tools/maintenance/preflight.sh --strict-hygiene`: passed. This now covers Draco dependency validation, whitespace checks, `swift build`, `swift test`, and repository hygiene.

Progress since this assessment was first written:

- Fixed `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406` by making the ternary return `Color` consistently.
- Routed direct `WavefrontRenderLoop` status/debug output through `DiagnosticsLogger`; this file no longer has direct `print(` calls.
- Guarded dummy 3D density texture allocation in `WavefrontRenderLoop` instead of force-unwrapping the Metal allocation.
- Fixed EPW weather DNI override behavior so weather-backed sun-study samples keep direct radiation even when the synthetic sample's solar altitude is below the clear-sky sun threshold.
- Added `tools/maintenance/check_repo_hygiene.sh` and expanded `.gitignore` for logs and `tmp/`.
- Added `tools/maintenance/check_draco_dependency.sh` so local Draco dependency failures are explicit.
- Added `tools/maintenance/bootstrap_draco.sh` and `docs/DEPENDENCIES.md` so the current Draco install can be rebuilt from vendored source.
- Added `tools/maintenance/preflight.sh` to run dependency validation, whitespace checks, build, and tests from one command; `--strict-hygiene` now passes locally and is the release gate.
- Hardened `RayLoom_DracoBridge` against decoded count overflow and invalid face indices.
- Split the `RayLoomArchitectApp.swift` responsibilities into focused files. The app entrypoint is down from 3,942 lines to 18 lines; `ArchitectWorkspaceView` now lives in its own 600-line file.
- Removed the local generated artifact set from the workspace and fixed `tools/maintenance/check_repo_hygiene.sh` so it handles empty results correctly. The script intentionally prunes the tracked legacy `tmp/` fixture tree; that tree needs a separate fixture policy rather than deletion as disposable output.
- Added a diagnostics artifact directory API and moved the GUI/sensor debug artifact writes off fixed `/tmp/mac_pbrt...` paths. `PBRT_DEBUG_ARTIFACT_DIR` or `RAYLOOM_DEBUG_ARTIFACT_DIR` can now direct debug artifacts to an explicit location.

The package is now build/test/preflight green locally. The current workspace still should not be treated as production-ready until dependency policy, CI coverage, remaining monoliths, crash paths, and Swift/Metal contracts are hardened.

## Scope Snapshot

Static scan:

- About 151 Swift/Metal source files under `Sources`.
- About 89,892 lines across `Sources` and `Tests` for Swift/Metal/C++/headers.
- `Sources/mac_pbrt` plus tests: about 71,186 lines.
- `Sources/RayLoom_ArchitectKit` plus tests: about 13,809 lines.

Largest hotspots:

- `Sources/mac_pbrt/Shaders/RGBToSpectrum_sRGBTable.metalh`: 12,294 lines, generated lookup payload.
- `Sources/mac_pbrt/Shaders/Kernels.metal`: 7,859 lines.
- `Sources/RayLoom_Architect/RayLoomArchitectApp.swift`: 18 lines, down from 3,942 after mechanical view extraction.
- `Sources/RayLoom_Architect/ArchitectWorkspaceView.swift`: 600 lines.
- `Sources/mac_pbrt/Core/SceneBuilder.swift`: 2,909 lines.
- `Sources/mac_pbrt/Core/LoomFormat.swift`: 2,706 lines.
- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`: 2,043 lines.

## What Is Working

- The project has real rendering ambition: measured BSDFs, spectral-ish paths, glTF import, GPU wavefront rendering, media, denoising hooks, scene preview, and architectural workflows.
- The recent split of `WavefrontIntegrator` and `ContentView` was worthwhile. The facade files are much smaller and the system is less hopeless to reason about.
- Diagnostics cleanup is moving in the right direction. Many previously unconditional logs/readbacks are now gated.
- Binary parser tests were added for measured BSDF and glTF/GLB malformed inputs.
- `RayLoom_ArchitectKit` has noticeably better domain-level tests than the older renderer UI layer. It is the clearest evidence of where the codebase should go: typed domain model, pure services, testable adapters.
- `git diff --check` is clean, so the current edits are at least whitespace-safe.

## P0 - Release Blockers

### 1. The package currently does not compile

Evidence:

- Status: addressed on 2026-05-14.
- `swift build` now passes.
- `swift test` now passes: 148 XCTest tests with 2 skipped, plus 134 Swift Testing tests.
- Original failure was in `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406`.

Why this matters:

- Production quality starts with "main builds from a clean checkout".
- CI would be red. Release builds are not meaningful while SwiftPM cannot compile all declared targets.

Action:

- Keep the `foregroundStyle` type mismatch fix.
- Add a CI build matrix that runs `swift build`, `swift test`, and the Xcode app build.
- Treat any compile failure in any declared product as a stop-the-line issue.

### 2. Build reproducibility depends on local ThirdParty state and unsafe flags

Evidence:

- `Package.swift:31` and `Package.swift:34` use `.unsafeFlags` for Draco include/library paths.
- `ThirdParty/draco-install`, `ThirdParty/draco-build`, and `ThirdParty/draco-src` are present in the workspace.
- The package expects `ThirdParty/draco-install/lib/libdraco.a` to exist locally.
- `tools/maintenance/check_draco_dependency.sh` now validates the expected local headers and static library before build/release work.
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
- Wire the Draco dependency check into preflight/CI once CI exists.

### 3. Repository hygiene needed a release gate

Evidence:

- Status: addressed locally on 2026-05-14 for generated/local debris.
- The workspace previously contained build output and logs such as `Kernels.air`, `build/`, `DerivedData/`, `build.log`, and `ThirdParty/draco-build`.
- `.gitignore` now covers generic logs, root `tmp/`, and local Draco build output.
- `tools/maintenance/check_repo_hygiene.sh` now passes and is included in `tools/maintenance/preflight.sh --strict-hygiene`.
- The script prunes the tracked legacy `tmp/` fixture tree. Those files are not cleaned as local artifacts and need a separate repo-content decision.

Why this matters:

- It becomes unclear what is source, generated output, or local investigation debris.
- Packaging and review noise get worse over time.

Action:

- Keep generated build/log artifacts out of the repo/worktree.
- Wire `tools/maintenance/preflight.sh --strict-hygiene` into CI.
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

- `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` is 2,043 lines.
- It builds media textures, collects geometry, uploads materials/textures, builds acceleration structures, builds light buffers, creates LightBVH buffers, configures denoising, and runs the sample loop.
- Status/debug output has been routed through `DiagnosticsLogger`; `rg -n "print\\(" Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` now returns no matches.

Why this matters:

- This file is still a release-risk magnet. Any feature can accidentally affect render setup, memory lifetime, or shader binding.
- It is too hard to unit test meaningful pieces.

Action:

- Split the file again:
  - `GPUMediumUploader`
  - `GPULightUploader`
  - `GPUAccelerationStructureBuilder`
  - `WavefrontKernelScheduler`
  - `WavefrontDenoiserBridge`
  - `WavefrontRenderDiagnostics`
- Continue splitting the uploader/builder/scheduler responsibilities now that direct logging is behind diagnostics.
- Add tests around resource-count limits and fallback behavior.

### 6. Swift/Metal binding contracts are still mostly magic numbers

Evidence:

- Shader files define large kernel binding layouts manually.
- Swift render code binds buffers/textures manually across many call sites.
- Resource limits are encoded in comments and runtime warnings, e.g. the medium texture warning in `WavefrontRenderLoop.swift:295`.

Why this matters:

- A binding-index mismatch can compile and produce wrong images.
- This is one of the highest-cost bug classes in a Metal renderer.

Action:

- Define Swift binding enums and Metal constants from a single source of truth.
- Prefer argument buffers for repeated material/texture/light groups.
- Add a layout validation test that parses generated binding manifests or checks shared constants.

### 7. User-controlled render input can still hit force unwraps and fatal paths

Evidence:

- `LoopSubdivision.swift` uses `fatalError` and force unwraps throughout topology traversal, e.g. lines 21, 24, 50, 82, 94, 105, 237, 284, 319, 336-360, 370, and 460.
- `RGBSigmoidPolynomial.swift:73` and `:80` terminate the process if the spectral table resource is missing or unreadable.
- `Texture.swift:91` has a base-class `fatalError`.
- `Vector.swift:74` terminates on invalid subscript.
- `WavefrontRenderLoop` dummy density texture allocation is now guarded, but several other crash paths remain in topology/resource code.

Why this matters:

- Production apps should not terminate on malformed scene topology, missing resources, or device allocation failure.
- Some of these are developer-contract violations, but several are reachable from scene/resource inputs.

Action:

- Convert scene/resource-triggered crashes to typed errors or fallbacks.
- Keep true programmer-contract traps only in unreachable internal code, and document those invariants.
- Add malformed subdivision and missing-resource regression tests.

### 8. Global mutable caches dodge Swift concurrency instead of solving it

Evidence:

- `MIPMap.swift:81-83` uses `nonisolated(unsafe)` globals for cache state.
- `BSDFLoader.swift:46` uses `nonisolated(unsafe)` static cache.
- `Spectrum.swift:225` uses `nonisolated(unsafe)` static cache.
- `Material.swift:28` uses `nonisolated(unsafe)` global normal-map storage.
- `SceneBuilder.swift:7-8` uses `nonisolated(unsafe)` implicit alpha cache state.

Why this matters:

- The code is asking Swift's concurrency checker to look away.
- Cache lifetime, memory pressure, and test isolation are inconsistent.

Action:

- Introduce explicit cache types with internal locking or actors.
- Add a `ResourceCacheManager` that owns memory budgets and purge hooks.
- Make tests clear caches in setup/teardown so ordering does not matter.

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

- `RenderTests.swift:8` depends on `/Users/holgervonameln/Desktop/quadrics.pbrt`.
- `PLYParserTests.swift:6` depends on `/Users/holgervonameln/Downloads/...`.
- Many new Architect tests are strong, and `swift test` is now locally green, but fixture-dependent tests still skip when local files are absent.

Why this matters:

- Tests that skip local fixtures do not protect CI.
- GPU-required tests should be explicit and separate from CPU-only tests.

Action:

- Move small PBRT/PLY/glTF/BSDF fixtures into `Tests/Fixtures`.
- Split CPU-only, GPU-optional, and external-scene test suites.
- Add CI that runs CPU tests on every PR and GPU smoke tests on a known Metal host.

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

### 14. Error handling is inconsistent across app layers

Evidence:

- Architect services generally use typed errors.
- Older renderer code mixes `nil`, warning logs, `fatalError`, fallback objects, and silent `try?`.
- GUI paths sometimes convert everything to generic user-facing messages.

Why this matters:

- Production support needs actionable errors.
- Silent fallbacks make wrong renders look successful.

Action:

- Define renderer error domains:
  - `SceneBuildError`
  - `ResourceLoadError`
  - `RenderSetupError`
  - `GPUResourceError`
- Include recovery/fallback information in errors and diagnostics.
- Surface warnings in both CLI and GUI result summaries.

## Production Readiness Roadmap

### Week 1: Make Main Green

- Done: fix `RayLoom_Architect` compile failure.
- Done locally: make `swift build` and `swift test` green.
- Done: route `WavefrontRenderLoop` direct logs through diagnostics.
- Done: replace the dummy density texture Metal allocation force unwrap with a guarded fallback.
- Done: add Draco dependency validation and local bootstrap documentation.
- Done: split `RayLoomArchitectApp.swift` down to a tiny app entrypoint with focused SwiftUI files.
- Done: remove local generated build/log artifacts and make `tools/maintenance/preflight.sh --strict-hygiene` pass.
- Next: make Xcode Release build mandatory in CI.
- Next: wire `tools/maintenance/preflight.sh --strict-hygiene` into CI.

### Week 2: Stabilize Boundaries

- Continue reducing `ArchitectWorkspaceView.swift` by extracting workspace actions/controllers; the app entrypoint is now 18 lines.
- Split `WavefrontRenderLoop.swift`.
- Extract `RenderConfigurationResolver` shared by GUI and CLI.
- Move local fixture tests into `Tests/Fixtures`.
- Replace the current local Draco unsafe-flag policy with a CI-ready dependency strategy.

### Week 3: Harden Inputs and Contracts

- Add typed errors for render setup and resource loading.
- Add shader/Swift binding constants or generated manifests.
- Add malformed subdivision, glTF sparse/Draco, OBJ large-file, and missing-resource tests.
- Add diagnostics sinks and run-specific artifact directories.

### Week 4: CI and Release Discipline

- Add CI jobs for formatting, hygiene, SwiftPM build/test, Xcode build, shader compile, and fixture tests.
- Define release artifact creation and signing steps.
- Add a production readiness checklist to PR review.

## Bottom Line

This is not a throwaway codebase. There is real engineering here, especially in the renderer and the emerging Architect domain layer. But production quality is mostly about boring repeatability: clean builds, controlled dependencies, deterministic tests, recoverable failures, and small enough modules that humans can keep the system in their head.

Right now the project is close enough to be worth hardening, and far enough from production that shipping it as-is would be asking future-you to carry a pager with a guilty conscience.
