# Experimental GPU BDPT brightness verification

## Uniform sky

At 4,096 samples per pixel, the previous Release returned 0.560271 for the central 16 × 16 pixels of a 32 × 32 diffuse sphere. The rebuilt macOS app returned 0.699897, compared with 0.699984 from PBRT-v4 BDPT and 0.700198 from PBRT-v4 path tracing. These are averages of linear RGB in the center region. Across the entire image, relative RGB RMSE against PBRT-v4 BDPT was 0.96%. A diffuse reflectance of 0.7 under unit radiance gives an analytic value of 0.7. [Release EXR](benchmarks/gpu-bdpt-brightness-2026-12-08/release.exr) · [Previous EXR](benchmarks/gpu-bdpt-brightness-2026-12-08/previous.exr) · [PBRT-v4 EXR](benchmarks/gpu-bdpt-brightness-2026-12-08/pbrt-v4-bdpt.exr)

The GPU used an unset reverse probability density at a camera ray’s escape and treated the launch disk of an infinite emitter as a finite light when walking back along the light path. The correction uses the disk’s projected area density at the receiving vertex and a directional density at the infinite endpoint. Emission and weighting use the same disk radius. At the final scattering vertex, the direct environment sample also estimates the share of the BSDF or phase-function escape that the depth limit omits.

| Control | GPU BDPT | PBRT-v4 BDPT | Center error |
|---|---:|---:|---:|
| Uniform sky, depth 2 | 0.699897 | 0.699984 | -0.012% |
| Uniform sky, depth 1 | 0.700008 | 0.700041 | -0.005% |
| Uniform sky, depth 6 | 0.699897 | 0.699984 | -0.012% |
| Quarter-scale scene | 0.699897 | 0.699984 | -0.012% |
| Quadruple-scale scene | 0.699897 | 0.699984 | -0.012% |
| Diffuse reflectance 0.2 | 0.199970 | 0.199998 | -0.014% |
| Gradient environment map | 0.697329 | 0.699018 | -0.242% |
| Gradient map plus uniform sky | 1.397718 | 1.399883 | -0.155% |

[Measured RGB and full-frame error](benchmarks/gpu-bdpt-brightness-2026-12-08/uniform-sky.json) · [Release control scene](benchmarks/gpu-bdpt-brightness-2026-12-08/diffuse-sphere.pbrt) · [PBRT-v4 control scene](benchmarks/gpu-bdpt-brightness-2026-12-08/pbrt-v4-sphere.pbrt)

## Release performance

Both signed macOS Release apps ran headless on an Apple M2 with 8 GiB of unified memory. Each used its own bundled Metal library. The final app was rebuilt in Xcode Release. Scenes using experimental GPU BDPT with only finite lights can determine their Metal pipeline configuration before texture upload. The app now prepares those pipelines concurrently with acceleration-structure construction and joins the compilation before use. Of 30 Metal kernels, the recorded hashes changed only for the shared visible-point camera kernel and the experimental BDPT connection kernel. Each workload used one warmup and six alternating before/after pairs. The experimental GPU BDPT caustic workload received a second warmup and twelve additional pairs, pooled with the first six. It was the only workload over the limit after six pairs. The table uses all measured pairs and excludes warmups. Startup sums parsing, setup and scene construction. Render is the time recorded for the render phase. Peak footprint is the median sampled process footprint. [Build identities](benchmarks/gpu-bdpt-brightness-2026-12-08/builds.json) · [Phase measurements](benchmarks/gpu-bdpt-brightness-2026-12-08/measurements.json) · [Additional pairs](benchmarks/gpu-bdpt-brightness-2026-12-08/additional-measurements.json)

| Workload | Pairs | Startup | Render | Peak before → after (MiB) |
|---|---:|---:|---:|---:|
| Fast BDPT, glass | 6 | -1.10% | -0.16% | 247.0 → 247.0 |
| Fast BDPT, caustic | 6 | -3.82% | -3.37% | 73.6 → 73.6 |
| Ganesha geometry | 6 | -1.08% | -3.44% | 2009.5 → 2014.4 |
| Experimental GPU BDPT, glass | 6 | +2.26% | +0.51% | 160.2 → 161.1 |
| Experimental GPU BDPT, caustic | 18 | +2.51% | -0.72% | 115.5 → 115.6 |
| Ganesha gzip import | 6 | -6.41% | — | 196.0 → 196.0 |
| glTF instance build | 6 | -4.60% | — | 44.1 → 44.1 |
| SPPM, glass | 6 | -0.81% | -0.47% | 151.8 → 151.0 |
| SPPM, caustic | 6 | -2.78% | -1.40% | 48.7 → 48.8 |
| Texture-heavy scene | 6 | -4.58% | -0.85% | 372.5 → 370.9 |
| NanoVDB volume | 6 | +1.45% | +0.86% | 683.1 → 683.0 |
| Wavefront path tracing | 6 | -1.59% | +0.78% | 629.1 → 634.3 |

All paired median startup and render changes met the 3% limit. [Timing results](benchmarks/gpu-bdpt-brightness-2026-12-08/timing.json)

The six-pair benchmark checked all 60 EXR pairs for matching dimensions and finite linear RGB. The experimental GPU BDPT glass benchmark was also compared with PBRT-v4. Its median full-frame relative RMSE against a separate 256-sample PBRT-v4 BDPT render was 0.24010 before and 0.24010 after. All ten render workloads matched the previous release within measured repeat variation or the 10⁻⁶ tolerance. [Image comparisons](benchmarks/gpu-bdpt-brightness-2026-12-08/image-comparisons.json)

The Release suite ran 283 XCTest cases with two external-fixture skips and zero failures, including the depth-one and depth-two GPU diffuse-reflectance regression.

## Earlier builds

Before the concurrent preparation change, all steady-render medians met the limit in the relinked SwiftPM comparison. Startup exceeded 3% on wavefront (+5.49%), SPPM caustic (+3.51%) and experimental GPU BDPT caustic (+12.73%) after 18 pairs. Swapping both shader libraries across both host executables isolated the shader change. With the previous executable and the corrected shader, the eight-pair diagnostic median startup was 64.1 ms for wavefront, 60.8 ms for SPPM caustic and 66.7 ms for GPU BDPT caustic. The previous executable and shader measured 63.9, 65.6 and 69.7 ms respectively. The diagnostic used one sample per pixel. Packaging the new shader with the unchanged native executable then met every steady-render threshold, but experimental GPU BDPT caustic startup remained 6.29% slower over 18 pairs. That result prompted the concurrent preparation change. The final acceptance table above uses the original workload settings. [SwiftPM timing](benchmarks/gpu-bdpt-brightness-2026-12-08/swiftpm-timing.json) · [SwiftPM measurements](benchmarks/gpu-bdpt-brightness-2026-12-08/swiftpm-measurements.json) · [Additional SwiftPM pairs](benchmarks/gpu-bdpt-brightness-2026-12-08/swiftpm-additional-measurements.json) · [Executable and shader crossover](benchmarks/gpu-bdpt-brightness-2026-12-08/startup-crossover.json) · [Shader-only native timings](benchmarks/gpu-bdpt-brightness-2026-12-08/shader-only-native-timing.json) · [Shader-only native code hashes](benchmarks/gpu-bdpt-brightness-2026-12-08/shader-only-native-host.json) · [Native Metal kernel hashes](benchmarks/gpu-bdpt-brightness-2026-12-08/native-kernels.json)
