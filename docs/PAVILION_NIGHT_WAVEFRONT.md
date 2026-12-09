# Pavilion Night lantern lighting

## Release render

Pavilion Night requests `bdpt`, which the app renders with its Wavefront camera path tracer. The table compares it with both PBRT-v4 path tracing and the scene’s authored PBRT-v4 BDPT integrator. Each image uses 320 × 170 pixels, 512 samples per pixel, ISO 250, the original lighting and a film maximum component of 50. The Release app used its 1,024-pixel texture limit and its GPU approximation of the scene’s Halton sampler. PBRT-v4 used its own Halton implementation. The candle-off control keeps the flame geometry and sets only its emission scale to zero.

| Renderer | Mean luminance, candle on | Mean luminance, candle off | Candle contribution | Median luminance, candle on |
|---|---:|---:|---:|---:|
| Previous Wavefront | 0.010567 | 0.009322 | 0.001245 | 0.003188 |
| Updated Wavefront | 0.017564 | 0.010180 | 0.007384 | 0.004884 |
| PBRT-v4 path | 0.019675 | 0.010711 | 0.008964 | 0.005131 |
| PBRT-v4 BDPT | 0.026848 | 0.014192 | 0.012655 | 0.007171 |

The candle’s contribution rose 5.93× and reached 82.4% of PBRT-v4 path tracing. Full-frame mean absolute luminance error against that reference fell from 0.01096 to 0.00517. The lantern itself remains dimmer. Its 16 × 16 pixel region averaged 0.628 in Wavefront and 0.847 in PBRT-v4 path tracing. The authored BDPT reference also includes light paths the fallback samples differently. All metrics use linear RGB before display processing. The comparison image uses the same exposure and tone curve throughout. [Comparison image](benchmarks/pavilion-night-2026-12-08/comparison.png) · [Measured regions](benchmarks/pavilion-night-2026-12-08/quality.json) · [Release EXR](benchmarks/pavilion-night-2026-12-08/wavefront-on-512.exr) · [PBRT-v4 path EXR](benchmarks/pavilion-night-2026-12-08/path-on-512.exr) · [PBRT-v4 BDPT EXR](benchmarks/pavilion-night-2026-12-08/reference-on-512.exr)

## Lighting corrections

Wavefront now samples the selected sphere or mesh emitter and evaluates the candle’s blackbody spectrum for direct lighting. The fallback selects local lights using the shading position and normal. Mesh light sampling uses independent dimensions for the triangle choice and surface point. Each emitter stores cumulative triangle areas in existing record padding, so selecting one of the flame’s 1,984 triangles takes a binary search.

Smooth coated diffuse surfaces now transmit radiance through the dielectric interface with the refractive-index factor and include internal reflections from the diffuse base. Rough coatings evaluate Fresnel from the side of incidence. In a separate scene using the Pavilion’s candle mesh above a smooth coated plane, mean linear luminance was 0.03560 in Release and 0.03525 in PBRT-v4 path tracing. A second test illuminates diffuse and coated surfaces with a 2,500 K mesh and a 3,500 K sphere. [Control measurements](benchmarks/pavilion-night-2026-12-08/controls.json)

A direct-light control isolates one source of the remaining gap. With only the candle and foreground geometry, all surfaces set to diffuse and the original film clamp, Wavefront averaged 0.02341. PBRT-v4 with power-weighted triangle selection averaged 0.02335. Its default BVH sampler, which can select individual faces by position and orientation, averaged 0.02759. As a diagnostic, grouping the candle faces by normal into separate emitters raised Wavefront to 0.02750. The shipped scene keeps its original single mesh emitter. [Sampling control](benchmarks/pavilion-night-2026-12-08/sampling-control.json)

## Release performance

The signed Release apps ran headless on an Apple M2 with 8 GiB of unified memory. Each loaded its bundled Metal library and used the same 1,024-pixel texture limit. Pavilion Night used the full 320 × 170 image at 64 samples per pixel for timing. The other cases used the representative benchmark fixtures. Each case used fresh processes, one warmup pair and six measured pairs with alternating run order. Startup includes parsing, setup and scene construction. Render measures the steady render phase. The table gives the median of the per-pair percentage changes and the median peak process footprint for each binary. A negative percentage indicates a speedup. [Benchmark driver](../tools/manual-tests/memory_benchmark.py) · [Build identities](benchmarks/pavilion-night-2026-12-08/builds.json) · [Phase measurements](benchmarks/pavilion-night-2026-12-08/measurements.json) · [Additional pairs](benchmarks/pavilion-night-2026-12-08/additional-measurements.json)

Eleven of thirteen workloads met the 3% limit in every measured phase. Each workload that reached the limit in the initial six pairs received another warmup and twelve additional measured pairs. The table pools all eighteen pairs for Ganesha geometry, experimental GPU BDPT glass, SPPM caustic, experimental GPU BDPT caustic and the glTF instance build.

| Workload | Pairs | Startup | Render | Peak before → after (MiB) |
|---|---:|---:|---:|---:|
| Pavilion Night, Wavefront fallback | 6 | -12.36% | -13.17% | 2262.9 → 2239.9 |
| Wavefront BDPT fallback, glass | 6 | +1.51% | -7.87% | 243.9 → 134.9 |
| Wavefront BDPT fallback, caustic | 6 | +0.17% | +2.96% | 73.4 → 73.5 |
| Wavefront path tracing | 6 | +0.06% | -13.59% | 631.6 → 482.6 |
| SPPM, glass | 6 | -19.40% | -12.63% | 150.6 → 151.0 |
| Experimental GPU BDPT, glass | 18 | -5.37% | +0.64% | 162.2 → 161.4 |
| Texture-heavy scene | 6 | +1.83% | -13.05% | 372.3 → 261.3 |
| NanoVDB volume | 6 | -10.62% | -0.74% | 682.2 → 682.3 |
| Ganesha geometry | 18 | -9.25% | +3.31% | 2042.7 → 1925.1 |
| SPPM, caustic | 18 | -6.54% | -0.33% | 48.6 → 49.0 |
| Experimental GPU BDPT, caustic | 18 | +7.66% | -0.39% | 115.4 → 115.8 |
| Ganesha gzip import | 6 | -21.80% | — | 195.9 → 195.9 |
| glTF instance build | 18 | +2.26% | — | 44.0 → 43.5 |

[Paired timing results](benchmarks/pavilion-night-2026-12-08/timing.json) · [Image comparisons](benchmarks/pavilion-night-2026-12-08/images.json)

The Release XCTest suite ran 286 cases with zero failures and two external NanoVDB fixture skips. The mixed-emitter regression checks the RGB means of both diffuse and smooth coated surfaces against PBRT-v4.

## Additional checks

The two misses persisted across eighteen pairs. Ganesha render time had a paired median slowdown of 3.31%, with median times of 2.041 s before and 2.140 s after. Experimental GPU BDPT caustic startup had a paired median slowdown of 7.66%, with medians of 81.1 ms before and 91.0 ms after. In a separate eight-pair control using the same signed app on both sides, the corresponding differences were −6.18% and −6.10%. That variation limits attribution of the slowdowns to the code. The Release build still falls short of the requested benchmark gate. [All paired changes](benchmarks/pavilion-night-2026-12-08/timing.json) · [Identical-binary control](benchmarks/pavilion-night-2026-12-08/same-binary-control.json)

Two additional shader variants were timed separately from the reported Release app. Reusing the light-selection weights gave a Ganesha render slowdown of 8.40% across eight pairs. Specializing the isotropic GGX evaluation gave a 7.08% Ganesha render slowdown and a 3.53% experimental GPU BDPT caustic startup speedup across eight pairs each. Both variants missed the Ganesha limit and were discarded. [Light-selection trial](benchmarks/pavilion-night-2026-12-08/light-selection-trial.json) · [Isotropic shading trial](benchmarks/pavilion-night-2026-12-08/isotropic-shading-trial.json)

An intermediate build exceeded the timing limit on Ganesha geometry, experimental GPU BDPT glass and SPPM caustics after 18 pairs. The final build decodes packed binary PLY vertex layouts once per block, skips the null-boundary kernel when every GPU instance has a material, and submits primary rays and the first bounce in one Metal command buffer. Scenes with uniform or finite lights prepare the SPPM or experimental BDPT pipelines concurrently with geometry construction. [Intermediate timings](benchmarks/pavilion-night-2026-12-08/before-startup-optimization.json)

All 66 image pairs in the final six-pair matrix had matching dimensions and finite RGB values. A separate comparison with the corrected build before the startup and submission changes measured a maximum relative RGB RMSE of 1.147644e-06 on Ganesha geometry. [Optimization image comparison](benchmarks/pavilion-night-2026-12-08/optimization-parity.json)

The coating correction also affects the smooth floor beneath the NanoVDB bunny. Its full-frame mean RGB at four samples rose from 0.390 to 0.463. The 64-sample PBRT-v4 volume reference averaged 0.454. Ganesha’s relative RGB RMSE against its 256-sample PBRT-v4 path reference was 0.01972 before and 0.01961 after. The three caustic benchmarks changed in mean RGB by less than 0.03%. [Benchmark image comparisons](benchmarks/pavilion-night-2026-12-08/images.json)

## Shadow queue and volume setup

The surface-only path needs one shadow slot per pixel because each live path selects one direct light and enters one material queue. The Release app allocates and dispatches that bound. The medium path retains its existing allowance. Scenes without emissive materials skip the surface-emission pass. Build-only mode also skips compilation of the Wavefront rendering pipelines. Named sensors reuse their decoded curves during film setup. NanoVDB borrows the source bytes once for its leaf loop and uses the grid’s power-of-two factor to downsample voxel coordinates. [Timings before these changes](benchmarks/pavilion-night-2026-12-08/before-shadow-queue-optimization.json)

Across six measured pairs, median peak Metal allocation for Pavilion Night was 1319.0 MiB before and 1296.0 MiB after. For the texture workload it was 348.9 and 237.9 MiB. The process-footprint table above includes CPU and GPU memory charged to the process. [Metal allocation measurements](benchmarks/pavilion-night-2026-12-08/metal-memory.json)

The timing records contain 114 complete rendering pairs and 24 complete import or build pairs. Every pair contains its requested phases. All render outputs had equal dimensions and finite RGB values. [Validation](benchmarks/pavilion-night-2026-12-08/validation.json)
