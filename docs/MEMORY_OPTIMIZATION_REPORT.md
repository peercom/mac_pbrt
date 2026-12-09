# Renderer memory optimization — 2026-11-24

This change reduces parsing, scene construction, and rendering memory without
changing texture resolution, numerical precision, sample counts, path depth, or
the transport algorithms. The baseline includes the working-tree changes that
were already present when this task started.

## Results

All 12 workloads pass the 3% timing gate. The largest median startup slowdown is
**2.03%** (gzip import); the largest median render slowdown is **0.87%**
(experimental GPU BDPT caustics). Negative timing changes mean faster execution.

| Workload | Peak MiB, before → after | Saved | Startup change | Render change |
|---|---:|---:|---:|---:|
| Wavefront, glass | 744.5 → 700.4 | 5.9% | -4.61% | -2.55% |
| SPPM, glass | 210.0 → 210.2 | -0.1% | -0.96% | -0.48% |
| Stable BDPT, glass | 313.7 → 302.6 | 3.5% | -0.46% | +0.49% |
| Experimental GPU BDPT, glass | 219.2 → 219.1 | 0.0% | +0.07% | -0.40% |
| 20-texture scene | 754.6 → 743.4 | 1.5% | +0.56% | -0.18% |
| Bunny-cloud NanoVDB | 1,075.5 → 828.9 | 22.9% | -6.29% | -0.04% |
| Ganesha geometry | 2,225.7 → 2,098.1 | 5.7% | +0.37% | -1.69% |
| SPPM, volumetric caustic | 111.4 → 111.2 | 0.1% | -2.40% | -0.38% |
| Stable BDPT, volumetric caustic | 133.8 → 131.6 | 1.6% | +1.52% | -0.46% |
| Experimental GPU BDPT, volumetric caustic | 177.4 → 176.3 | 0.6% | +0.34% | +0.87% |
| Ganesha gzip import | 323.3 → 195.7 | 39.5% | +2.03% | — |
| 24 shared glTF mesh instances (build only) | 559.5 → 100.5 | 82.0% | -70.61% | — |

Ganesha's render-phase footprint falls from **1,644.8 to 1,439.2 MiB** (12.5%),
and its render-phase Metal allocations fall from **1,082.3 to 1,004.3 MiB**.
The table above reports the overall peak, which is dominated by construction.
The simple SPPM and experimental-BDPT scenes have essentially unchanged peaks;
sub-MiB differences are allocation/sampling variation, not substantive savings.

The 18 small fixtures are **pixel-identical**. Across the 60 measured render
pairs, every EXR is finite. Worst relative RMSE is **1.05333 × 10⁻⁶** on Ganesha,
matching its baseline repeat variation (**1.05332 × 10⁻⁶**). The two photon/
bidirectional caustic cases likewise stay within baseline repeat variation.
Other differences are below **9 × 10⁻⁹** relative RMSE.

These figures describe six paired runs on this machine, not a bound on every
individual run or on other hardware. Individual paired timing variation is retained
in the raw summary instead of being discarded.

- [Per-workload and per-phase summary](benchmarks/memory-2026-11-24/summary.json)
- [All phase measurements, including warmups](benchmarks/memory-2026-11-24/measurements.json)
- [Small-fixture image comparisons](benchmarks/memory-2026-11-24/quality.json)
- [Hardware, compiler, executable/shader hashes, and baseline identity](benchmarks/memory-2026-11-24/builds.json)

Raw scene variants, logs, and EXRs remain in `/tmp/rayloom-memory-audit/release-final`
and `/tmp/rayloom-memory-audit/quality`. Paths in the measurement JSON refer to those
local artifacts; the harness regenerates them on another machine.

## Implementation

- Gzip input is inflated through a 64 KiB buffer into a temporary file and mapped.
  Unlinking the file after mapping leaves the returned data valid and lets the OS
  reclaim file-backed input pages while the parsed scene remains alive. This uses
  temporary disk space up to the inflated input size; timings use the local SSD.
- Unterminated parameter arrays stop at EOF and fail parsing, including through
  `Include`, instead of appending values until memory is exhausted.
- NanoVDB input is mapped when possible. Zlib writes directly into its final
  `Data` allocation, eliminating the intermediate byte array and subsequent copy.
- glTF nodes reuse one converted `TriangleMesh` per mesh primitive. GPU scene
  construction reuses that mesh's acceleration structure and geometry ranges.
  Transforms and materials remain per instance. Emissive meshes retain separate
  triangle ranges because emissive-hit light weighting indexes lights by that range.
- Acceleration-structure build input buffers are no longer retained for the whole
  render. The builder waits for completion before returning; Metal embeds the
  triangle data in the acceleration structure. See Apple's
  [Metal ray-tracing session](https://developer.apple.com/videos/play/wwdc2020/10012/?time=736).
- Material categories absent from the uploaded scene use minimal placeholder
  queues. The medium queue does likewise for scenes without media. Mix-material
  children are included when determining which full-size queues are needed.
- Unclamped, undenoised film readback copies the GPU accumulation directly, without
  two full-frame CPU history arrays. Finite clamping and denoising retain their
  original history path. The ordinary readback loop skips trace-only statistics.
- Density/temperature and RGB volume conversions use a reusable slab capped at
  4 MiB or one XY plane, whichever is larger, instead of a whole-volume staging copy.

GPU ray, shadow-ray, and visible-point layouts remain unchanged. The experimental
eight-entry SPPM hash grid was removed after changing caustic output. The final
implementation retains the original grid and traversal behavior.
Borrowing the SPPM/experimental-BDPT spectral table was also excluded: it did not
reduce measured footprint here, and the experimental-BDPT timing exceeded the gate.

## Measurement protocol

The benchmark uses Apple M2 hardware with 8 GiB unified memory, macOS 26.2, and
production executables built with `swift build -c release --product mac_pbrt`.
Both revisions use identical resources, matching freshly compiled Metal libraries,
and identical opt-in measurement code. Production builds are made after tests;
Release test builds enable testability and must not be compared to production builds.

Each workload has one excluded warmup followed by six paired runs, alternating
baseline/candidate order. Startup is parsing + setup + scene construction;
steady rendering is measured separately. The acceptance statistic is the median
of the six paired percentage changes for each phase, with a maximum 3% slowdown.
No builds, tests, or image analysis run alongside timed renders. Individual timings
remain noisy on a shared desktop; the raw paired values are retained in the summary.

Memory is the median of each run's sampled peak process physical footprint, in MiB.
Sampling runs every 20 ms and at phase boundaries. Metal allocated bytes are also
recorded, but overlap physical footprint on unified memory and must not be added.
Mapped input can reduce nonreclaimable footprint without reducing virtual address
space. Very short peaks between samples may be missed.

The workload generator and reproduction instructions are in
[the manual-test README](../tools/manual-tests/README.md).
`bdpt` currently selects the stable Wavefront renderer; `gpubdpt` explicitly tests
the separate experimental bidirectional renderer.

Resolution/sample presets: Wavefront uses 1024²/128; SPPM, stable BDPT, and textures
use 512²/128; experimental GPU BDPT uses 512²/32; NanoVDB uses 256²/4; Ganesha uses
256²/128. Caustics use 256² with 16 samples for SPPM/experimental BDPT and 256
samples for stable BDPT. The SPPM caustic radius is 0.03 in both revisions. Gzip
and instancing cases stop after import and scene construction respectively.

## Validation

- Release XCTest suite: 265 tests, two skipped, zero failures. The skips require
  the unavailable Matchbulb temperature-volume asset. The bunny-cloud NanoVDB
  benchmark exercises real volume loading and rendering.
- New tests check Swift/Metal field offsets on the GPU, malformed array rejection,
  mapped gzip lifetime, every voxel across slab boundaries, shared mesh transforms,
  and separate emissive triangle ranges.
- Raw linear EXR comparisons check finite output and every measured pair, alongside
  baseline-to-baseline variation. Small fixtures additionally cover finite film
  clamping, curves, hair, image lighting, and scalar/RGB participating media.

The reductions do not address all remaining peaks. A large unique mesh still needs
acceleration-structure build scratch and combined CPU/GPU geometry staging. Texture
payloads remain at their original format, resolution, and mip levels. Further
compaction needs its own performance and image-quality validation.
