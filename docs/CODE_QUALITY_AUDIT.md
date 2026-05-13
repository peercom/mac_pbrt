# mac_pbrt Code Quality Audit

Date: 2026-05-13

Reviewer stance: grumpy senior developer. The renderer is ambitious and has a lot of good technical work in it, but the codebase is carrying too much prototype-grade scaffolding in production paths. The main concerns are not one isolated subsystem; they repeat across Swift, Metal, UI, importers, and tests.

## Progress Update - 2026-05-13

Started the diagnostics cleanup:

- Added `RendererDiagnosticsOptions` and `DiagnosticsLogger` in `Sources/mac_pbrt/Core/Diagnostics.swift`.
- Gated `WavefrontIntegrator` render startup/status logs through diagnostics.
- Moved pipeline, shadow, medium, spot, and center-pixel debug readbacks behind both `PBRT_DIAGNOSTICS=debug` and `PBRT_GPU_DEBUG_READBACKS=1`.
- Moved per-sample global brightness instrumentation behind `PBRT_DIAGNOSTICS=trace`.
- Moved GUI `/tmp/mac_pbrt_gui_render_stats.txt` and `/tmp/mac_pbrt_gui_last.exr` writes behind `PBRT_WRITE_DEBUG_ARTIFACTS=1` plus debug diagnostics.
- Moved the CLI periodic `MemoryTracker` start behind `PBRT_MEMORY_TRACKER=1` plus debug diagnostics.

Remaining diagnostics debt:

- `SceneBuilder`, `Parser`, `MIPMap`, `BSDFLoader`, `SPPMIntegrator`, preview builders, and exporter scripts still call `print` directly.
- The diagnostics API is intentionally small; it still needs structured categories, destinations, and test coverage.
- Some `WavefrontIntegrator` setup/resource logs remain direct prints and should be migrated while that file is split apart.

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
- `SceneBuilder` calls `fatalError` for sampler randomization and unsupported function integrator names: `Sources/mac_pbrt/Core/SceneBuilder.swift:2605`, `Sources/mac_pbrt/Core/SceneBuilder.swift:2613`, `Sources/mac_pbrt/Core/SceneBuilder.swift:2623`, `Sources/mac_pbrt/Core/SceneBuilder.swift:2639`, `Sources/mac_pbrt/Core/SceneBuilder.swift:2747`.
- `ImageInfiniteLight` calls `fatalError` for non-square maps, NaN pixels, unreadable images, and empty maps: `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:176`, `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:195`, `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:218`, `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:251`, `Sources/mac_pbrt/Core/Lights/ImageInfiniteLight.swift:254`.
- `Integrator` also has fatal input paths: `Sources/mac_pbrt/Core/Integrator.swift:335`, `Sources/mac_pbrt/Core/Integrator.swift:454`.

Why it matters:
- A malformed scene, unsupported PBRT option, or inconvenient texture should not crash the GUI or CLI.
- These are not programmer-contract violations; they are scene/resource validation failures.

Action:
- Introduce `SceneBuildError`, `RenderSetupError`, and `ImageLightError`.
- Make parsers/builders throw or accumulate `ImportReport`/`RenderReport` diagnostics.
- In GUI, surface the error in the status panel. In CLI, print and exit non-zero.

#### 2. Binary parsing trusts file internals too much

Evidence:
- `BSDFLoader` reads offsets, shapes, and float arrays without validating field ranges: `Sources/mac_pbrt/Core/BSDFLoader.swift:106`, `Sources/mac_pbrt/Core/BSDFLoader.swift:135`, `Sources/mac_pbrt/Core/BSDFLoader.swift:143`, `Sources/mac_pbrt/Core/BSDFLoader.swift:227`.
- `readFloats` assumes `raw.baseAddress` and `offset + count * 4` are valid: `Sources/mac_pbrt/Core/BSDFLoader.swift:229`.
- `BufferResolver` and `GlbReader` are better about bounds, but still use `baseAddress!` and typed pointer rebinding: `Sources/mac_pbrt/Core/Import/BufferResolver.swift:334`, `Sources/mac_pbrt/Core/Import/GlbReader.swift:94`.

Why it matters:
- The RGL/material database path downloads binary files. A partial cache file, corrupted download, or malicious file can crash the process.

Action:
- Add a `DataReader` helper with checked little-endian reads and checked array slicing.
- Validate tensor field dtype, ndim, shape rank, shape products, offsets, and byte lengths before allocation.
- Add tests with truncated `.bsdf`, bad field offsets, huge shape products, and unknown dtype.

#### 3. Measured BRDF GPU dedup key can collapse distinct materials

Evidence:
- `WavefrontIntegrator.registerMeasuredBRDF` keys datasets by counts/dimensions only: `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:2090`.

Why it matters:
- Many materials share tensor dimensions. They can be incorrectly treated as the same GPU BRDF.

Action:
- Include source identity in `BSDFData`, e.g. canonical path, catalog id, or SHA-256.
- Use that identity as the GPU registration key.
- Add a test with two synthetic `BSDFData` objects with identical dimensions but different contents.

### P1 - High-Impact Cleanup

#### 4. `WavefrontIntegrator.swift` is doing too much

Evidence:
- `WavefrontIntegrator.swift` is 4,807 lines.
- It owns GPU context setup, memory pools, texture caching, scene flattening, medium upload, material conversion, AS construction, render-loop scheduling, debug counters, denoiser orchestration, output readback, and diagnostics.
- The render loop binds many kernels manually around `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:3906` through `Sources/mac_pbrt/Core/Metal/WavefrontIntegrator.swift:4719`.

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
- Status: partially addressed on 2026-05-13 by adding `RendererDiagnosticsOptions` and gating the worst `WavefrontIntegrator` hot-path logs/readbacks.
- `WavefrontIntegrator` still has direct setup/resource prints outside the tight render loop.
- `SceneBuilder.makeMaterial` prints every material type: `Sources/mac_pbrt/Core/SceneBuilder.swift:721`.
- `ContentView` and CLI duplicate status prints: `Sources/mac_pbrt/Views/ContentView.swift:1103`, `Sources/mac_pbrt/mac_pbrtApp.swift:348`.

Why it matters:
- Console IO and CPU readbacks are slow.
- Debug output makes real errors harder to see.

Action:
- Continue migrating direct `print` calls to `DiagnosticsLogger`.
- Add diagnostics categories for render, import, memory, GPU resources, and UI.
- Add tests for environment parsing and no-artifact-by-default behavior.

#### 7. MetalContext is not actually shared

Evidence:
- `MetalContext.shared()` constructs a new `MetalContext` every call: `Sources/mac_pbrt/Core/Metal/MetalContext.swift:28`.

Why it matters:
- Pipeline/library/device setup can be repeated unnecessarily.
- The name `shared()` lies, which is worse than being merely inefficient.

Action:
- Either rename to `make()` or implement a cached singleton.
- If multiple contexts are intentional for tests, provide both `shared()` and `makeForTesting()`.

#### 8. UI and CLI duplicate render policy

Evidence:
- GUI integrator selection and fallback mapping is in `ContentView`: `Sources/mac_pbrt/Views/ContentView.swift:1150`.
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
- Repository contains generated Python bytecode under resources: `Sources/mac_pbrt/Resources/__pycache__/mac_pbrt_export.cpython-314.pyc`.
- Repository contains `Sources/mac_pbrt/Shaders/Kernels.metal.test`.
- `swift test` reports unhandled shader/helper/script files unless they are explicitly excluded or processed.
- `Package.swift` only processes `Resources`, not shader files: `Package.swift:12`.

Why it matters:
- Build warnings become background noise.
- Generated artifacts make packaging less deterministic.

Action:
- Remove `__pycache__` and add it to `.gitignore`.
- Move shader refactor scripts to `tools/`.
- Exclude `.metal.test` or move it to `Tests/Fixtures`.
- Update `Package.swift` with explicit `exclude` entries or resource processing intent.

#### 11. Tests include smoke tests with weak assertions and local fixtures

Evidence:
- `RenderTests` depends on `/Users/holgervonameln/Desktop/quadrics.pbrt` and skips otherwise: `Tests/mac_pbrtTests/RenderTests.swift:8`.
- `QuadricBoundsTests` mostly prints bounds and asserts nothing: `Tests/mac_pbrtTests/QuadricBoundsTests.swift:5`.
- Several tests print substantial diagnostic output.

Why it matters:
- CI cannot catch regressions if tests silently skip or only print.

Action:
- Move small `.pbrt`, `.gltf`, `.ply`, `.bsdf`, and image fixtures into `Tests/Fixtures`.
- Replace print-only tests with numeric assertions.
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
- `ContentView.swift` is 1,696 lines.
- It loads scenes, manages security-scoped access, parses/imports, configures renderers, exports Loom, writes debug EXRs, updates UI, and handles inspector state.
- Scene parsing is in the view file: `Sources/mac_pbrt/Views/ContentView.swift:1472`.
- Render configuration starts around `Sources/mac_pbrt/Views/ContentView.swift:1120`.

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
- Shader refactor scripts live under source: `Sources/mac_pbrt/Shaders/scripts/`.

Why it matters:
- Shader regressions are hard to isolate.
- Repeated helper definitions and long files increase compile/debug cost.

Action:
- Split shader headers by domain:
  - `Spectral.metalh`
  - `LightSampling.metalh`
  - `MediumSampling.metalh`
  - `BSDFSampling.metalh`
  - `BDPTMIS.metalh`
  - `MeasuredBRDF.metalh`
- Keep generated tables separate and clearly generated.
- Move refactor scripts to `tools/shaders`.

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

1. Remove `__pycache__` and `Kernels.metal.test` from production source inputs.
2. Continue gating render debug prints behind the diagnostics system.
3. Replace `MetalContext.shared()` with a real singleton or rename it.
4. Convert sampler `fatalError` branches to thrown scene-build errors.
5. Add bounds checks to `BSDFLoader.readFloats`.
6. Fix measured BRDF dedup key.
7. Replace the measured-material light loop with direct indexing.
8. Add a `Logger` wrapper and stop calling `print` from core code.
9. Move hard-coded `/tmp` and `/Users/...` paths into fixtures or config.
10. Create a `RenderConfigurationResolver` shared by GUI and CLI.

## Suggested Work Plan

### Week 1: Stabilize

- Replace crash-on-input fatal errors in `SceneBuilder`, `ImageInfiniteLight`, and `Integrator`.
- Add checked binary readers for `.bsdf` and GLB/glTF buffers.
- Remove unconditional render-loop logging.
- Clean build inputs and update `.gitignore`.

### Week 2: Make Contracts Explicit

- Introduce Swift/shader binding constants.
- Add tests for binding layout assumptions.
- Fix texture/medium slot warnings to produce structured fallback reports.
- Add strict mode for import/render.

### Week 3: Split the Biggest Files

- Extract resource upload and render-loop orchestration from `WavefrontIntegrator`.
- Extract scene parsing/render session coordination from `ContentView`.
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
