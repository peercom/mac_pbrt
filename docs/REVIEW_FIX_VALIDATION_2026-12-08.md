# Release validation of the renderer fixes

The [resolution report and current findings](RENDERER_REVIEW_RESOLUTION_2026-12-08.md) cover subsequent fixes and measurements.

The baseline is the local working tree reviewed on 8 December, including the earlier memory optimizations. All comparisons use production Swift executables and their matching compiled Metal libraries. The [follow-up code review](RENDERER_REVIEW_FOLLOWUP_2026-12-08.md) lists the remaining defects found on this build. The [November report](MEMORY_OPTIMIZATION_REPORT.md) used a different baseline.

## Native Ganesha

The final paired run used the authored 1440 × 1440 film, wavefront rendering and one sample per pixel. The two EXRs were finite, with maximum absolute RGB difference 0. Wall time changed from 14.44 s to 3.40 s, user CPU from 11.88 s to 2.02 s, and system CPU from 0.82 s to 0.39 s. Parse time fell 92.5%. One sample measures startup and footprint. The sustained timing results follow below.

| Phase | Wall seconds before → after | Peak process footprint, MiB before → after | Peak Metal allocation, MiB before → after |
|---|---:|---:|---:|
| Parse | 11.248 → 0.841 | 195.5 → 195.5 | 0.0 → 0.0 |
| Setup | 0.126 → 0.111 | 308.8 → 272.5 | 0.0 → 0.0 |
| Scene build | 1.297 → 0.832 | 2,025.4 → 2,130.5 | 2,127.2 → 2,125.2 |
| Render | 0.473 → 0.462 | 2,616.1 → 2,595.3 | 2,127.2 → 2,125.2 |
| Export | 1.220 → 1.075 | 2,640.3 → 2,595.3 | 2,127.2 → 946.6 |

Export-phase Metal allocations fell 1,180.7 MiB in the final pair. Across the process, peak sampled physical footprint changed from 2,640.3 to 2,595.3 MiB. On unified memory the footprint and Metal totals overlap. The earlier native pair is preserved alongside the final measurements. [Native phase measurements](benchmarks/review-2026-12-08/native.json)

## Original review findings

| Area | Implemented change | Evidence |
|---|---|---|
| GPU geometry budget and build failure | Check the unique mesh before appending vertices. Fail the complete build if geometry or its acceleration structure cannot be represented. | A forced small budget returns a failure for the two-object fixture. A different prototype identity defect also affects one-shape objects and is covered in the follow-up review. |
| Measured-material wavefront paths | Include the measured BSDF queue in bounce continuation. | On the measured-sphere fixture the baseline returned the same image at depths one and three. The new build preserves depth one, and mean RGB at depth three rises from 0.2700 to 0.5036. |
| Experimental BDPT depth and visible-point memory | Process full-depth camera paths in horizontal bands within the Metal buffer limit. Keep the global sampling index and full-film light splats. | Forced bands versus one band at 64 × 64 give relative RMSE 1.23 × 10⁻⁷ on the nonblack caustic. The Release app also completed 3840 × 2160 at the requested depth five. |
| glTF selected scene and edited GUI state | Select reachable geometry, lights and cameras. On a film-resolution override reuse the edited scene and rebuild its camera projection. | A two-scene file built one GPU instance. Targeted tests check descendant cameras, cached scene identity and edited projection at the requested resolution. |
| Multi-grid NanoVDB, temperature and redundant decompression | Index interleaved metadata and names once, inflate requested payloads, preserve an independent thermal transform and remove implicit density-driven heating for a missing grid. | Tests read both reference-written grid streams, exercise a shifted thermal grid and round-trip the mapping through Loom. The follow-up review found a separate error in leaf payload decoding. |
| SPPM counter and equal-centroid BVH | Accumulate lifetime photons in UInt64. Split oversized coincident ranges before storing a UInt16 leaf count. | Regression test with 65,536 coincident primitives. Counter width verified from the accumulation and normalization paths. A 2,072-iteration full-HD photon render was outside the measured workload. |
| Metal errors, gzip and CLI status | Inspect command-buffer completion. Check zlib stream termination and return failure from the headless entry point. | Completion error mapping unit test. Release CLI returns nonzero for missing input, missing gzip trailer, unwritable output and a geometry setup failure. |
| Texture policy and solid colors | Key image textures by configured maximum resolution. Encode constant matte reflectance in the GPU material. | One-process test changes the image size policy 32 → 64 → 32. The plain matte glTF build stopped creating a 256 × 256 RGBA32Float texture. |
| Mesh upload and one-shot output | Extract emissive faces before freeing each Swift staging array after upload. Release the transient wavefront pool before one-shot export. | Native Ganesha phase table above. Pool reuse remains available to repeated calls on the integrator. |
| Binary PLY, OBJ and CPU triangle traversal | Borrow raw PLY data for checked unaligned endian loads. Mutate the OBJ preview bucket in place. Lazily share a mesh-level BVH for CPU intersections. | Binary endian/truncation tests. Single-object OBJ took 0.406 → 0.0158 s for 8,000 faces and 1.579 → 0.0317 s for 16,000. A transformed CPU mesh test checked the hit and UV against direct intersection and visited at most 8 of 128 triangles. |
| Benchmark and GUI instrumentation | Fail the comparison on missing pairs or phases, timing violations and image errors. Display process footprint in the app and label the wavefront BDPT fallback. | Checked incomplete, slow and passing gate inputs. Runtime metrics use physical footprint and the Metal device allocation total. |

A separate CPU ambient-occlusion render of a flat 4,608-triangle mesh at 32 × 32 and two samples took 0.84–0.85 s before and 0.02–0.03 s after the mesh BVH change. Reported user CPU was 0.79 s before and 0.01 s after, at the timer’s 0.01 s precision. The four images matched exactly. The scene exercises sparse ray/triangle candidates and does not predict speedup on overlapping geometry. [CPU measurements](benchmarks/review-2026-12-08/cpu-grid.json)

During validation, the initial wavefront BDPT fallback missed the startup target (+3.95%, six pairs). Its setup copied two 9 MiB spectral tables into temporary storage and copied them again into a shared Metal buffer. The revised path maps the tables and writes directly into the final buffer. SPPM and experimental BDPT also used to copy those tables back into Swift for film output. They now read the small sensor parameter block once, and BDPT reuses the color matrix and its inverse. The initial benchmark was stopped after the failure and the revised build was benchmarked from the beginning. [Spectral table upload](../Sources/mac_pbrt/Core/Metal/WavefrontTextureUpload.swift#L367) · [Film parameters](../Sources/mac_pbrt/Core/Metal/SPPMIntegrator.swift#L492)

## Representative workloads

Apple M2, 8 GiB. One warmup and six measured baseline/candidate pairs ran per workload, alternating process order. Peak footprint is the median sampled whole-process peak. Percent time changes are medians of paired ratios. Negative time changes mean faster execution. The image comparison uses finite linear RGB and allows a maximum relative RMSE of the larger of 10⁻⁶ and 1.01 times the largest baseline repeat difference.

| Workload | Peak footprint before → after, MiB | Startup change | Render change |
|---|---:|---:|---:|
| Wavefront BDPT fallback, glass | 302.9 → 266.6 | +0.05% | -0.31% |
| Wavefront BDPT fallback, caustic | 131.9 → 91.5 | -11.07% | -1.26% |
| Ganesha geometry (256 × 256) | 2,036.0 → 2,018.7 | -83.56% | +1.18% |
| Experimental BDPT, glass | 219.3 → 189.1 | -0.50% | -8.87% |
| Experimental BDPT, caustic | 177.9 → 137.1 | -2.69% | -1.87% |
| Ganesha gzip import | 195.4 → 195.7 | -92.45% | — |
| 24 shared glTF instances, build only | 100.5 → 64.3 | -8.43% | — |
| SPPM, glass | 210.4 → 180.1 | +32.60% | +1.07% |
| SPPM, volumetric caustic | 111.8 → 71.4 | -9.08% | -1.19% |
| 20 textures | 744.0 → 713.3 | +4.71% | +0.53% |
| Bunny-cloud volume | 829.4 → 700.8 | -16.82% | -0.99% |
| Wavefront, glass | 700.6 → 661.6 | -2.99% | +0.15% |

The final comparison exceeded its gate for SPPM, glass startup (+32.60%), 20 textures startup (+4.71%). All 60 measured EXR pairs had finite RGB values. The maximum relative RMSE was 1.0533e-06 on Ganesha geometry (256 × 256). 18 of 18 small fixture pairs were pixel-identical. The experimental BDPT glass case was black in both builds. The nonblack caustic exercised its light contributions.

A separate startup diagnostic used the same two scenes at one sample, with 12 randomized blocks after warmup. Each block launched the baseline twice and the candidate once. SPPM candidate startup was 5.86% faster than the first baseline, and the second baseline was 0.57% faster. The texture candidate was 2.10% faster, and the second baseline was 0.36% slower. The two slowdowns did not reproduce in this short-run check. The full-workload gate remains failed. [SPPM startup measurements](benchmarks/review-2026-12-08/sppm-startup.json) · [Texture startup measurements](benchmarks/review-2026-12-08/textures-startup.json)

[Per-phase summary](benchmarks/review-2026-12-08/summary.json) · [Raw paired measurements](benchmarks/review-2026-12-08/measurements.json) · [Small fixture results](benchmarks/review-2026-12-08/small-fixtures.json) · [Build identities](benchmarks/review-2026-12-08/builds.json) · [Superseded partial run](benchmarks/review-2026-12-08/initial-incomplete-run.json)
