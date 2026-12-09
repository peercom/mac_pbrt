# Manual Swift Test Scripts

These scripts are not part of the Xcode target build.
They are kept here for ad-hoc CLI validation and debugging.
Scripts that need external scenes or images take explicit environment variables such as
`RAYLOOM_MANUAL_SCENE`, `RAYLOOM_MANUAL_EXR`, or `RAYLOOM_MANUAL_BMW_SCENE`.

Examples in this folder:
- renderer and scene smoke checks
- EXR read/write probes
- math/fresnel/transform sanity checks

## Memory and performance comparison

`memory_benchmark.py` compares two Release executables and their matching Metal
libraries. It requires Python packages `numpy` and `OpenEXR` for image comparison.
The default workloads cover large compressed geometry, repeated glTF instances,
textures, a dense volume, Wavefront, SPPM, and BDPT, including volumetric caustics.
The large scenes must be present under `test_scenes`; the instance scene is generated.

Build and preserve both revisions before timing. Use identical resource bundles
and freshly compiled shaders (`METAL_BUILD_DIR=... tools/maintenance/check_metal_shaders.sh`).
Run `swift build -c release --product mac_pbrt` after any `swift test` command and
benchmark that production executable: Release test builds enable testability and
are not a matching performance baseline for a production build.
A stale `Contents/Resources` directory inside a SwiftPM resource bundle can hide
the resources at its root; regenerate the bundle if resource tests fail.

```sh
python3 tools/manual-tests/memory_benchmark.py --output /tmp/memory-comparison --prepare
python3 tools/manual-tests/memory_benchmark.py --output /tmp/memory-comparison \
  --baseline /absolute/baseline/mac_pbrt --baseline-metal /absolute/baseline/default.metallib \
  --candidate /absolute/candidate/mac_pbrt --candidate-metal /absolute/candidate/default.metallib \
  --repetitions 6
python3 tools/manual-tests/memory_benchmark.py --output /tmp/memory-comparison --summarize
```

To benchmark two macOS app bundles, pass their `Contents/MacOS/mac_pbrt`
executables and use `--bundled-metal` in place of the two shader paths. Each
app then loads its own signed resources through the normal Release entry point.

Do not compile, run tests, or summarize images while timing. Each workload has an
excluded warmup and alternating baseline/candidate order. Use an even repetition
count to balance which executable runs first. `--cases` selects a
comma-separated subset; `--append` adds previously unmeasured cases. Use a new
output directory for reruns. Generated scenes, logs, raw EXRs, phase measurements,
and summaries remain under `--output`.

The `bdpt` setting currently resolves to the stable Wavefront implementation.
The separate `gpubdpt` workloads exercise the experimental bidirectional engine;
both are included, along with SPPM.

Compare the median paired percentage change separately for startup and rendering;
both must be below 3%. The summary retains every paired change to expose noise.
Image checks cover every measured pair and report baseline repeat variation as
well as candidate differences. Inspect differences beyond floating-point noise
before accepting a change. Import/build-only cases do not have image comparisons.

Each new measurement also includes child-process user plus system CPU seconds.
For an intentional image correction, first render the same cases and repetitions
with a Release reference containing the correctness fix before the performance
changes. Pass `--corrected-reference CASE=/path/to/reference/results/baseline`
to the summary for each affected case. It requires the numbered reference EXRs,
applies the same finite-value, shape and relative-RMSE checks, and records the
difference from the original baseline. The original executable still supplies
all timing and memory baselines.

`PBRT_MEMORY_BENCHMARK=1` enables 20 ms phase sampling in the headless renderer.
It records process physical footprint and Metal allocated bytes separately: these
overlap on unified memory and must not be added. Mapped file pages may be reclaimable
without reducing virtual address space; short peaks between samples can be missed.
