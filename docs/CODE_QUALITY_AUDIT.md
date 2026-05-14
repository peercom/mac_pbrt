# mac_pbrt Code Quality Audit

Date: 2026-05-13

Reviewer stance: grumpy senior developer. The renderer is ambitious and has a lot of good technical work in it, but the codebase is carrying too much prototype-grade scaffolding in production paths. The main concerns are not one isolated subsystem; they repeat across Swift, Metal, UI, importers, and tests.

## Full Assessment - 2026-05-14

Added a fresh production-readiness assessment at `docs/SOURCE_CODE_QUALITY_ASSESSMENT_2026-05-14.md`.

Headline: the package compile blocker found in the assessment has been fixed, and the declared SwiftPM package is now locally green under `tools/maintenance/preflight.sh --strict-hygiene`. The codebase is still not production-ready because dependency policy, remaining monoliths, `WavefrontRenderLoop` debt, unsafe global caches, force-crash paths, and Swift/Metal binding-contract risk still need hardening.

## Progress Update - 2026-05-14

- Fixed the `RayLoom_Architect` SwiftUI compile failure in `Sources/RayLoom_Architect/RayLoomArchitectApp.swift:2406`.
- Verified `swift build` passes.
- Verified `swift test` passes: 148 XCTest tests with 2 skipped and 0 failures; 134 Swift Testing tests with 0 failures.
- Verified `tools/maintenance/preflight.sh --strict-hygiene` passes, covering Draco dependency validation, whitespace checks, build, tests, and repository hygiene.
- Continued diagnostics cleanup in `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`; direct status/debug `print` calls are now routed through `DiagnosticsLogger`, and `rg -n "print\\(" Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift` returns no matches.
- Replaced the dummy density texture force unwrap in `WavefrontRenderLoop` with a guarded allocation failure path.
- Fixed weather-backed sun-study sample behavior so positive EPW DNI supplies sun illuminance even when the synthetic sample time falls below the clear-sky sun threshold.
- Added `tools/maintenance/check_repo_hygiene.sh` and expanded `.gitignore` for generic logs and root `tmp/`. Removed the local/generated artifact set from the workspace; the hygiene check now passes and is part of the strict preflight gate.
- Added `tools/maintenance/check_draco_dependency.sh` to validate the local Draco install before build/release work, and ignored `ThirdParty/draco-build`.
- Added `tools/maintenance/bootstrap_draco.sh` plus `docs/DEPENDENCIES.md` so the current local Draco install can be rebuilt from vendored source.
- Added `tools/maintenance/preflight.sh` to run dependency validation, whitespace checks, `swift build`, and `swift test` from one command; `--strict-hygiene` enables the release hygiene gate.
- Hardened `RayLoom_DracoBridge` against decoded count overflow and invalid decoded face indices.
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

Why it matters:
- A malformed scene, unsupported PBRT option, or inconvenient texture should not crash the GUI or CLI.
- These are not programmer-contract violations; they are scene/resource validation failures.

Action:
- Keep the fallback behavior covered by `Tests/mac_pbrtTests/UserInputRecoveryTests.swift`.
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
- It owns GPU context setup, memory pools, texture caching, scene flattening, medium upload, material conversion, AS construction, render-loop scheduling, debug counters, denoiser orchestration, output readback, and diagnostics.
- The render loop still binds many kernels manually, but now lives in `Sources/mac_pbrt/Core/Metal/WavefrontRenderLoop.swift`.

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
- Next split should peel medium/light upload and binding-table constants out of `WavefrontRenderLoop.swift`.

#### 5. Hard-coded Metal binding contracts are brittle

Evidence:
- `shade_surface_measured` declares 31 buffer slots plus texture slots: `Sources/mac_pbrt/Shaders/KernelsMeasuredBRDF.metalh:593`.
- Swift binds matching magic indices by hand: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4387`.
- `Kernels.metal` has many kernels with independent numeric binding layouts; examples start at `Sources/mac_pbrt/Shaders/Kernels.metal:23`, `Sources/mac_pbrt/Shaders/Kernels.metal:132`, `Sources/mac_pbrt/Shaders/Kernels.metal:341`, and `Sources/mac_pbrt/Shaders/Kernels.metal:1666`.

Why it matters:
- One index shift can compile and still render nonsense.

Action:
- Define binding enums/constants in one shared source of truth.
- Prefer Metal argument buffers for large repeated resource groups.
- Add a small validation test that checks Swift-side constants against shader layout constants.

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
- GUI integrator selection and fallback mapping is in `ContentViewRendering`: `Sources/mac_pbrt/Views/ContentViewRendering.swift:8`.
- CLI repeats equivalent logic in `mac_pbrtApp`: `Sources/mac_pbrt/mac_pbrtApp.swift:270`.

Why it matters:
- Fixes to integrator policy, sampler overrides, camera approximation warnings, and film setup can drift.

Action:
- Create `RenderConfigurationResolver` that converts scene + user overrides into `Film`, `Sampler`, `Integrator`, resolution, and warnings.
- Use it from both GUI and CLI.

#### 9. Global mutable caches are scattered and manually managed

Evidence:
- `MIPMap` uses global `nonisolated(unsafe)` caches: `Sources/mac_pbrt/Core/MIPMap.swift:81`.
- `BSDFLoader` has a static cache guarded by `NSLock`: `Sources/mac_pbrt/Core/BSDFLoader.swift:45`.
- `Spectrum` has an SPD file cache: `Sources/mac_pbrt/Core/Spectrum.swift:225`.
- `MaterialNormalMapStore` uses static global state: `Sources/mac_pbrt/Core/Material.swift:27`.

Why it matters:
- Memory pressure handling is inconsistent.
- Swift concurrency warnings are being dodged rather than solved.

Action:
- Create a `ResourceCacheManager` with explicit budgets and purge hooks.
- Replace `nonisolated(unsafe)` globals with actors, locks hidden behind cache types, or main-thread confinement where appropriate.

### P2 - Important but Less Urgent

#### 10. SwiftPM build inputs are messy

Evidence:
- Status: hygiene guard added on 2026-05-14 after the first cleanup pass on 2026-05-13.
- Removed tracked generated Python bytecode from `Sources/mac_pbrt/Resources/__pycache__/`.
- Removed tracked shader scratch file `Sources/mac_pbrt/Shaders/Kernels.metal.test`.
- `.gitignore`, `Package.swift`, and `project.yml` now exclude `__pycache__`, `*.pyc`, and `*.metal.test` from future source/package input churn.
- `.gitignore` now also covers generic `*.log` files and root `tmp/`.
- `tools/maintenance/check_repo_hygiene.sh` now passes after the generated/local artifact cleanup.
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
- Replace the local Draco unsafe flags with a better dependency policy when practical: binary target, source package/submodule, or CI bootstrap using `tools/maintenance/bootstrap_draco.sh --clean`.
- Use `tools/maintenance/preflight.sh` as the local stabilization check and `tools/maintenance/preflight.sh --strict-hygiene` as the release check.

#### 11. Tests include smoke tests with weak assertions and local fixtures

Evidence:
- `RenderTests` depends on `/Users/holgervonameln/Desktop/quadrics.pbrt` and skips otherwise: `Tests/mac_pbrtTests/RenderTests.swift:8`.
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
- The split is intentionally mechanical. The extracted files still share `ContentView` state directly, so this is not yet a real controller/coordinator boundary.
- Scene parsing now lives in `Sources/mac_pbrt/Views/ContentViewSceneHelpers.swift:22`.
- Render configuration now starts in `Sources/mac_pbrt/Views/ContentViewRendering.swift:8`.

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
- It force unwraps remote/file URL construction for string URLs: `Sources/mac_pbrt/Core/MIPMap.swift:158`.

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
9. Move hard-coded `/tmp` and `/Users/...` paths into fixtures or config.
10. Create a `RenderConfigurationResolver` shared by GUI and CLI.

## Suggested Work Plan

### Week 1: Stabilize

- Done: replace the first crash-on-input fatal errors in `SceneBuilder`, `ImageInfiniteLight`, and `Integrator`.
- Done: add checked binary readers for `.bsdf` and GLB/glTF buffers.
- Done: remove direct `WavefrontRenderLoop` logging.
- Done: clean the first build inputs and update `.gitignore`.
- Done: remove local generated artifacts and make strict preflight pass.
- Next: add the strict preflight check to CI.

### Week 2: Make Contracts Explicit

- Introduce Swift/shader binding constants.
- Add tests for binding layout assumptions.
- Fix texture/medium slot warnings to produce structured fallback reports.
- Add strict mode for import/render.

### Week 3: Split the Biggest Files

- Extract resource upload and render-loop orchestration from `WavefrontIntegrator`.
- Extract scene parsing/render session coordination from `ContentView`.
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
