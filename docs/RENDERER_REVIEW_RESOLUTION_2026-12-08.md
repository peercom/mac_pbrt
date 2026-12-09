# Renderer correctness and performance review

8 December 2026. This review covers the first-party PBRT, PLY, glTF and NanoVDB readers, scene and instance construction, CPU intersection, Metal resource lifetimes, the four GPU integrator modes in the benchmark, film accumulation and Release validation. The [first review](CODE_REVIEW_2026-12-08.md) and [second review](RENDERER_REVIEW_FOLLOWUP_2026-12-08.md) preserve the findings and their reproduction steps.

## Findings reproduced in this review

The subsequent Release fixes address all three findings below. [Lighting fixes and measured performance](LIGHTING_AND_MEMORY_VALIDATION_2026-12-08.md)

1. **P1. SPPM drops direct illumination on a rough conductor.** Under one distant light at depth four and 32 samples, the 64 × 64 rough-metal sphere returned no lit pixels. Wavefront returned 2,322. The SPPM camera pass estimates direct lighting inside the condition that stores diffuse or terminal glossy photon-gather points. A first glossy bounce that escapes skips the light. Estimate direct lighting at eligible non-delta camera vertices and keep the photon gather at the selected endpoint. [Camera pass](../Sources/mac_pbrt/Shaders/Kernels.metal#L5667) · [Endpoint selection](../Sources/mac_pbrt/Shaders/KernelsSPPMBDPTHelpers.metalh#L453)

2. **P1. Multiple infinite lights share one map and mismatched sampling tables.** Two constant image environments should sum to mean linear RGB 1.2455, the sum of their individual renders. With the dim map first, the mean was 0.4982. Reversing the declarations gave 1.9929. For the dim map and a uniform light, the two single-light controls predict 1.2455 and the combined render gave 0.4982. The GPU keeps the first map, replaces the shared CDF buffers for every image light, and samples the same map for every infinite light on escape. Bind matching map and sampling data per light and select the constant-radiance path for uniform lights. [Map upload](../Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift#L391) · [Shared distributions](../Sources/mac_pbrt/Core/Metal/WavefrontLightUpload.swift#L493) · [Camera misses](../Sources/mac_pbrt/Shaders/Kernels.metal#L394)

3. **P2. Unused glTF texture bindings still copy their embedded image.** A one-triangle import referencing the same 3.0 MiB buffer-view PNG from zero, one and twelve unused texture bindings had median peak process footprints of 3.1, 6.1 and 39.5 MiB. The mesh selection optimization runs after texture creation, and taking a buffer view makes a fresh `Data` copy per binding. Resolve embedded images lazily and share their payload by source image. [Texture construction](../Sources/mac_pbrt/Core/Import/GltfImporter.swift#L245) · [Buffer view](../Sources/mac_pbrt/Core/Import/BufferResolver.swift#L126) · [Import measurements](benchmarks/review-2026-12-08-followup/unused-texture-bindings.json)

[Lighting control measurements](benchmarks/review-2026-12-08-followup/lighting-controls.json) · [Portable reproduction scenes](benchmarks/review-2026-12-08-followup/review-lighting-fixtures.zip)

## Correctness fixes

| Finding | Resolution and evidence |
|---|---|
| Distinct object definitions rendered as one mesh | Each instance retains its definition. The GPU and Loom writer use the same stable identity. The triangle and quad scene now uploads seven vertices and nine indices. A round-trip test distinguishes same-size definitions and checks repeated references share their prototype. |
| NanoVDB densities and temperatures sampled from the wrong voxels | Float leaf data begins at byte 96. Leaf coordinates are aligned to the 8³ block. Tests verify all 64 values of a known gradient, two adjacent positive voxels, and a pair crossing a negative block boundary. |
| A finite film clamp changed brightness at higher sample counts | Wavefront clamps individual sample contributions. The 32 × 32 uniform field now has mean linear RGB 0.007959 at 8 spp and 0.007959 at 128 spp. The affected 128-sample image previously averaged 0.001569. |
| glTF camera pointed away from the scene | The camera conversion maps glTF −Z to the renderer’s forward axis and preserves screen-right. The unrotated camera sees 18,488 lit pixels, and its 180° control sees none. |
| Uniform environment was black in photon and bidirectional rendering | A white fallback texture and the uniform directional PDF restore radiance. Separate Release checks verify nonzero background in both SPPM and experimental BDPT. The camera path also handles a null material boundary before looking up its material. |
| glTF base-color images had no effect | The importer binds external or embedded sRGB images, multiplies by the material factor, and maps the first two glTF UV sets and their authored transforms into the renderer’s UV convention. Separate green and red images produce the corresponding dominant channel on both dielectric and metal materials. |
| Ninth volume texture or a missing required mesh silently removed content | Volume setup counts texture slots before allocation and propagates upload failures. A scene using eight grid textures succeeds and nine returns an error. A required PLY missing from an otherwise valid scene returns a failure with its filename. |
| Auxiliary PLY face lists generated extra triangles | Both readers use the named connectivity property and validate indices. ASCII and binary tests pass with a floating-point attribute list on either side of the vertex list. |

[Targeted Release results](benchmarks/review-2026-12-08-followup/targeted-checks.json) · [Original reproduction scenes](benchmarks/review-2026-12-08/regression-inputs.zip)

## CPU and memory

SPPM and experimental BDPT reuse the existing film and sampler, and compile only their own dispatch pipelines. This removes a 221.5 MiB film payload at 3840 × 2160. In SPPM, two GPU reductions supply grid bounds directly to the photon pass in one command buffer. The previous loop synchronized after the camera pass and scanned a 256-byte record per pixel on the CPU. An empty camera pass skips photon tracing because it has no points to receive a deposit. The GPU output matched a CPU oracle on empty, sparse, and dense inputs spanning partial blocks.

Wavefront prepares and dispatches shading pipelines only for material types in the uploaded scene, including mix children. Scenes without participating media also skip both medium dispatches. Film stores all four floating-point components in 16 bytes per pixel, with optional spectral metadata stored separately only for pixels that supply it. glTF decodes reachable meshes before building normals and tangents, and shares converted materials across instances. Meshes cache their local bounds, so top-level BVH construction transforms eight corners per instance. Rotated, sheared and negatively scaled bounds have a vertex-containment test.

With one active triangle and 524,288 triangles only in an inactive glTF scene, median peak import footprint fell from 33.7 to 2.4 MiB. The revised one-triangle control used 2.4 MiB. On the CPU traversal check with eight transformed grid instances, median CPU time was 0.15 s before and 0.13 s after. The images had maximum absolute RGB difference 0.

The Release app rendered the 3840 × 2160 volume caustic at depth five and one sample. Measured peak footprint changed from 1,976.9 to 1,627.1 MiB against the preceding reviewed build. Relative RMSE was 4.31e-08. On this supplemental run, logged render time changed from 12.56 to 11.79 s and total process CPU from 4.25 to 3.67 s. A separate 64 × 64 warmup before measuring 4K took 14.40 s for the packaged app and 0.12 s for the previously exercised command-line build. The fresh app spent 14.30 s of the warmup in setup. Driver-cache state was uncontrolled for this first-use comparison. [Supplemental measurements](benchmarks/review-2026-12-08-followup/supplemental-runs.json)

## Native Ganesha

At the authored 1440 × 1440 resolution and one sample, the original and revised SwiftPM Release executables took 13.34 and 3.33 s. Process CPU time fell from 12.12 to 2.24 s. Peak process footprint changed from 2,640.5 to 2,578.8 MiB. Relative RMSE was 0.

| Phase | Wall seconds before → after | Peak footprint before → after (MiB) |
|---|---:|---:|
| parse | 10.528 → 0.822 | 195.6 → 195.7 |
| setup | 0.063 → 0.034 | 309.0 → 255.6 |
| scene-build | 1.180 → 1.083 | 2,090.4 → 2,049.4 |
| render | 0.430 → 0.380 | 2,616.3 → 2,578.8 |
| output | 1.100 → 0.918 | 2,640.5 → 2,578.8 |


The Xcode Release app used 2,524.7 MiB at peak, 2.34 CPU seconds and 3.48 wall seconds. The previously shipped local RayLoom app and the revised app produced a maximum absolute RGB difference of 0 with the app’s existing 1024-pixel texture limit. Peak footprint in that pair was 2,837.5 → 2,525.3 MiB, CPU time 12.27 → 2.31 s and elapsed time 14.17 → 3.20 s. These releases also differ in changes made before this review. Switching only the Metal library in the same CLI changed zero pixels. Comparing the SwiftPM and Xcode executables with the same Metal library produced relative RMSE 0.0060361. [Build comparison and phase data](benchmarks/review-2026-12-08-followup/ganesha-build-comparisons.json)

The app preference resized the 3280 × 3458 source image to 971 × 1024. The default CLI retained full resolution. With both builds limited to 1024, relative RMSE was 0. With both using full-resolution textures it was 0. [Matched texture policies](benchmarks/review-2026-12-08-followup/ganesha-texture-policy.json)

## Representative Release workloads

The timing and memory baseline is the local renderer at the start of the 8 December review. It includes the [earlier memory optimizations](MEMORY_OPTIMIZATION_REPORT.md). Each case used one warmup and six measured baseline/candidate pairs in alternating order on the same Apple M2. Startup includes parsing, setup and scene building. The 3% limit applies separately to the median paired change in startup and steady rendering. CPU time is child-process user plus system time. Footprint is the sampled physical footprint. Metal allocations overlap physical memory on this machine.

| Workload | Peak footprint before → after (MiB) | Total CPU before → after (s) | Startup change | Render change |
|---|---:|---:|---:|---:|
| Fast BDPT glass | 302.8 → 261.4 | 0.35 → 0.31 | -5.95% | -3.01% |
| Fast BDPT volume caustic | 131.8 → 90.0 | 0.47 → 0.42 | -16.81% | -3.68% |
| Ganesha geometry | 2,098.3 → 2,075.0 | 10.95 → 1.31 | -85.06% | -6.44% |
| Experimental BDPT glass | 219.3 → 178.1 | 1.16 → 0.98 | -22.00% | -21.03% |
| Experimental BDPT volume caustic | 177.8 → 132.0 | 0.24 → 0.19 | -19.93% | -15.01% |
| Ganesha compressed import | 195.7 → 195.6 | 10.33 → 0.74 | -92.56% | — |
| 24 shared glTF instances | 100.5 → 60.4 | 0.05 → 0.04 | -20.35% | — |
| SPPM glass | 210.1 → 168.3 | 2.79 → 2.34 | -2.44% | -47.36% |
| SPPM volume caustic | 111.0 → 65.4 | 0.19 → 0.15 | -21.14% | -15.97% |
| 20 textures | 743.7 → 711.6 | 1.29 → 1.17 | -1.56% | -7.69% |
| Bunny-cloud volume | 828.8 → 699.9 | 1.48 → 1.22 | -18.46% | -14.36% |
| Wavefront glass | 700.5 → 659.5 | 1.10 → 0.95 | +5.13% | -2.43% |

Stages exceeding the 3% timing limit were Wavefront glass startup (+5.13%). [All paired measurements](benchmarks/review-2026-12-08-followup/measurements.json) · [Phase medians and image errors](benchmarks/review-2026-12-08-followup/summary.json)

For each case that missed the initial six-pair gate, an independent run added one warmup and 12 alternating pairs with the same resolution, sample count, executables and libraries. Pooling all 18 measured pairs gave wavefront startup -12.05%, rendering -2.81%. The initial gate result above remains recorded. [All additional timing blocks](benchmarks/review-2026-12-08-followup/expanded-timings.json)

## Render quality and coverage

The matrix compares all 60 measured EXR pairs for matching dimensions and finite RGB. The SPPM glass, experimental BDPT glass and bunny volume cases use a reference executable with the light and voxel fixes, captured before changing the SPPM reduction or material dispatches. Timing for those cases still uses the original baseline. The other seven render workloads compare directly to the original images. Maximum relative RMSE across these comparisons was 1.053e-06. The threshold is the greater of 10⁻⁶ and 1.01 times the reference’s measured repeat variation.

Of 18 additional small scenes, 18 were pixel-identical to the original. Their maximum relative RMSE was 0. Release XCTest ran 279 tests with zero failures and two skips for the external Matchbulb asset. The separate ArchitectKit run passed 148 tests. [Small images comparison](benchmarks/review-2026-12-08-followup/small-fixtures.json) · [Executable and shader hashes](benchmarks/review-2026-12-08-followup/builds.json) · [Corrected reference image hashes](benchmarks/review-2026-12-08-followup/image-references.json)

The first candidate exceeded the gate for wavefront startup (+21.79%) and SPPM glass rendering (+18.35%). It still dispatched photons when the camera produced no visible points. The revised code skips that work, packs the film and avoids dispatching medium kernels in empty scenes. A subsequent build still slowed SPPM and experimental BDPT caustic rendering by 30.62% and 16.19%. Moving textured-metal sampling into the conductor branches and limiting three large Metal kernels to 128 threads per threadgroup addressed those regressions. [Earlier timing pairs](benchmarks/review-2026-12-08-followup/interim-timings.json)

## Coverage limits

The GPU has eight volume texture bindings. A ninth produces a setup error. glTF samplers with mirrored or independent axis wrapping still use a common wrap mode and emit an import warning. The mixed-environment control covers camera misses. Direct-light sampling and photon emission with multiple maps need additional coverage when the shared bindings are corrected. Peak samples can miss short-lived allocations.

[Second candidate measurements](benchmarks/review-2026-12-08-followup/second-candidate-timing.json) · [Threadgroup trials](benchmarks/review-2026-12-08-followup/caustic-threadgroups.json) · [Textured-conductor channel checks](benchmarks/review-2026-12-08-followup/textured-conductor.json)
