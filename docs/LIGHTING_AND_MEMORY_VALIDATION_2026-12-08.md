# Release lighting and memory verification

The macOS Release app rendered the 1440 × 1440 Ganesha scene at one sample per pixel after the Metal pipeline fix. The comparison used the same texture limit as the earlier app render. The relative RGB RMSE was 1.43e-14. The renderer suite executed 282 Release tests with zero failures and two external-fixture skips. [App image comparisons](benchmarks/lighting-2026-12-08/release-app-controls.json)

## Lighting and import fixes

- SPPM uses the direction toward distant lights on camera paths. Only emission uses the opposite direction. A rough conductor lit from the camera side produced 2,323 lit pixels and its reverse-light control produced 0. The terminal photon-gather estimate uses its full direct-light contribution, and continuing camera paths use the complementary escape weight where applicable.
- Image environments keep their own Metal map and original and compensated CDF offsets. Uniform lights retain their own radiance and sampling power in mixed scenes. Reversing two different-sized gradient maps or an image and a uniform light gave maximum relative RGB RMSE 0 on camera misses. The diffuse sphere under two maps had SPPM center mean 0.90586, compared with 0.90961 from the independent PBRT-v4 path tracer. Under a map and a uniform light the two figures were 0.91178 and 0.91136. GPU tests also compare every uploaded CDF with its source. [Lighting control scenes](benchmarks/lighting-2026-12-08/lighting-fixtures.zip) · [Measured backgrounds](benchmarks/lighting-2026-12-08/background-and-distant-light.json) · [Reflected light](benchmarks/lighting-2026-12-08/diffuse-light.json) · [PBRT-v4 reference](benchmarks/lighting-2026-12-08/pbrt-v4-reference.json)
- The glTF importer resolves selected mesh and material references before extracting embedded images and shares each active image payload across bindings. Twelve unused references to a single 3 MiB embedded image went from 39.62 to 3.24 MiB in median peak footprint. Twelve active bindings went from 39.95 to 6.58 MiB. Per-binding sampler settings and indices are preserved. [Individual glTF imports](benchmarks/lighting-2026-12-08/gltf-embedded-images.json)
- Both build systems ship the same 18 MiB spectral lookup data as one resource. Each render maps the immutable tables directly into a Metal buffer and writes its sensor parameters into private copy-on-write pages. A regression test creates simultaneous buffers with different film clamps. The twelve-pair fast BDPT trial reduced median footprint by 17.8 MiB and startup time by 7.12%. [Spectral table trial](benchmarks/lighting-2026-12-08/spectral-table-trial.json) · [Packed byte layout and original hashes](benchmarks/lighting-2026-12-08/spectral-layout.json)
- Metal reported a fatal validation assertion when an unspecialized wavefront function with optional constants was used as a compute pipeline. The renderer now specializes functions with explicit values or an empty constant set for defaults. Both the CLI and the macOS app rendered the failing configuration.

## Experimental GPU BDPT reference difference in the earlier build

A subsequent Release corrected this brightness difference and verified it against PBRT-v4. [Fix and final Release benchmarks](GPU_BDPT_BRIGHTNESS_2026-12-08.md)

On a diffuse sphere under a uniform sky, experimental GPU BDPT returned a center mean of 0.56066 in both the previous and rebuilt production binaries. That is about 20% below the independent PBRT-v4 path tracer’s 0.70014. The two single-map controls also reproduced the previous renderer within 5.2 × 10⁻⁷ relative RGB RMSE. The ordering controls and regression thresholds pass for this integrator, with this pre-existing difference in absolute brightness. [Previous and rebuilt GPU BDPT](benchmarks/lighting-2026-12-08/experimental-bdpt-diffuse-control.json) · [PBRT-v4 reference](benchmarks/lighting-2026-12-08/pbrt-v4-reference.json)

## Release measurements

The baseline is the previously validated December 8 production renderer, which already includes an earlier round of memory reductions. [Earlier memory measurements](MEMORY_OPTIMIZATION_REPORT.md) Both SwiftPM executables were built for production. The baseline uses its original four spectral resources preserved beside the executable. The native app was built with Xcode Release. Measurements used an Apple M2 with 8 GiB of unified memory. Each case used a warmup and six alternating pairs. Startup sums parse, setup and scene build. The table gives median paired changes for startup and steady rendering after the driver warmup. First-use shader compilation and individual runs can take longer. CPU time is total child user and system time. Physical footprint and Metal allocation overlap. [Build identities](benchmarks/lighting-2026-12-08/builds.json) · [Raw phases](benchmarks/lighting-2026-12-08/measurements.json) · [Six-pair summaries](benchmarks/lighting-2026-12-08/summary.json)

| Workload | Peak footprint before → after (MiB) | CPU before → after (s) | Pairs | Startup | Render |
|---|---:|---:|---:|---:|---:|
| Fast BDPT, glass | 263.8 → 242.8 | 0.49 → 0.47 | 6 | -6.55% | -27.39% |
| Fast BDPT, caustic | 90.3 → 72.2 | 0.95 → 0.92 | 6 | -15.94% | -2.74% |
| Ganesha geometry | 2,060.8 → 2,019.7 | 1.62 → 1.49 | 6 | -6.68% | -7.57% |
| Experimental GPU BDPT, glass | 175.4 → 159.4 | 1.06 → 1.05 | 6 | -19.30% | -27.89% |
| Experimental GPU BDPT, caustic | 132.6 → 114.4 | 0.33 → 0.28 | 6 | -12.12% | -6.07% |
| Ganesha gzip import | 195.6 → 195.7 | 0.77 → 0.76 | 6 | -0.66% | — |
| glTF instance build | 60.5 → 42.4 | 0.04 → 0.04 | 6 | -1.73% | — |
| SPPM, glass | 167.3 → 149.5 | 2.54 → 2.43 | 6 | -40.87% | -21.67% |
| SPPM, caustic | 65.9 → 47.7 | 0.17 → 0.20 | 6 | +2.53% | +0.67% |
| Texture-heavy scene | 710.8 → 694.6 | 1.51 → 1.47 | 6 | -2.55% | -15.80% |
| NanoVDB volume | 701.0 → 682.1 | 1.42 → 1.42 | 6 | -2.68% | +1.56% |
| Wavefront path tracing | 651.2 → 634.8 | 1.39 → 1.28 | 6 | -30.70% | -22.44% |

The median timing threshold was met on all 12 workloads. The SPPM caustic used 0.030 s more total CPU time per run despite staying within the elapsed-time limit. [Acceptance results](benchmarks/lighting-2026-12-08/acceptance.json)

All 60 measured EXR pairs were checked for dimensions and finite linear RGB. For scenes affected by lighting corrections, image error was also measured against the previous single-map shader with only the estimator corrections. The physical lighting evidence comes from the controlled front/back, image-order and PBRT-v4 comparisons above. Performance always uses the unmodified production baseline. Every image met the reference error limit. [Comparisons with the unmodified renderer](benchmarks/lighting-2026-12-08/against-previous-renderer.json)
