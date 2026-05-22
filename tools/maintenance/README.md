# Maintenance Scripts

This folder contains one-off project maintenance helpers that used to live in the repository root. Most of them mutate the Xcode project, regenerate spectral tables, or patch shader/source payloads.

Treat these as manual tools, not part of the normal build or test path. Prefer SwiftPM/Xcode project configuration changes in source when possible.

Release-oriented checks:

- `check_git_submodules.sh`: verifies every gitlink has a `.gitmodules` entry and no stray nested Git repository is sitting inside the source tree.
- `check_draco_bootstrap_policy.sh`: verifies the current local Draco bootstrap policy is consistently represented in `Package.swift`, `.gitmodules`, dependency docs, maintenance scripts, and CI.
- `check_draco_dependency.sh`: verifies the local Draco install expected by `Package.swift`.
- `check_maintenance_script_modes.sh`: verifies maintenance shell checks are executable so preflight and CI can invoke them directly.
- `check_maintenance_shell_syntax.sh`: runs `bash -n` across maintenance shell scripts so syntax errors fail before longer checks start.
- `check_maintenance_shell_contracts.sh`: verifies maintenance shell scripts use the standard bash shebang and `set -euo pipefail`.
- `check_maintenance_docs.sh`: verifies every `check_*.sh` maintenance script is listed here so release checks stay discoverable.
- `check_legacy_tmp_policy.sh`: acknowledges the existing tracked legacy `tmp/` payload but fails if ignored/untracked files are added under `tmp/`; durable fixtures should move to `Tests/Fixtures`.
- `check_docs_personal_paths.sh`: rejects this machine's absolute home path in docs/policy files so checked-in instructions stay portable.
- `check_portable_test_fixtures.sh`: rejects personal absolute paths and XCTest external-fixture skips under production sources, tests, package/project config, and CI config.
- `check_no_core_prints.sh`: rejects direct Swift `print(` calls in app/library code except the CLI entrypoint and the diagnostics sink.
- `check_metal_shaders.sh`: compiles the Metal shader entry point into AIR and a metallib outside the repo.
- `check_shader_contracts.sh`: runs the Swift/Metal binding-contract tests that pin kernel names, buffer indices, texture indices, and representative parsed Metal signatures.
- `check_scene_fixtures.sh`: builds the CLI once, then imports representative PBRT fixture scenes without rendering.
- `check_render_fixture_metrics.sh`: validates render fixture scene/metrics pairing and required metric metadata, builds the CLI once, compiles a temporary Metal shader library for GPU `path` fixtures, then renders fixtures from `Tests/Fixtures/render` or an absolute/relative `RENDER_FIXTURE_DIR` override and compares decoded PNG luminance/channel metrics against checked-in bounds. Warning-only scenes listed in `Tests/Fixtures/render/warning_fixtures.tsv` are intentionally owned by the warning check instead.
- `check_measured_bsdf_render.sh`: generates minimal, multi-angle, and larger angular measured-BSDF tensor files in a temporary directory, renders them through the GPU Wavefront measured-material path, and validates bounded PNG metrics. This keeps the measured path covered without checking in opaque binary `.bsdf` fixtures.
- `check_render_warnings.sh`: validates the warning-fixture manifest before building the release CLI, then renders warning fixtures declared in `Tests/Fixtures/render/warning_fixtures.tsv`, currently covering deliberately missing albedo, bump, and normal image textures plus unsupported film output.
- `check_smoke_render.sh`: renders a generated 16x16 CPU smoke scene and validates PNG dimensions plus bounded image-content metrics.
- `check_xcode_release.sh`: builds the `RayLoom_Architect` Xcode Release app with signing disabled and DerivedData outside the repo.
- `check_repo_hygiene.sh`: rejects generated artifacts such as logs, `.DS_Store`, local build output, Metal intermediates, and Draco build trees.
- `preflight.sh --strict-hygiene`: runs the submodule check, Draco bootstrap-policy/dependency checks, maintenance script mode check, maintenance shell syntax/contract checks, maintenance docs check, legacy tmp policy check, docs personal-path check, portable fixture check, core print check, whitespace check, SwiftPM build/test, and repository hygiene gate.

The GitHub Actions workflow at `.github/workflows/preflight.yml` runs the strict preflight gate and the Xcode Release app build on `macos-26` after rebuilding Draco from the checked-out submodule.
It also runs separate Metal shader compile, shader-contract, scene fixture import, smoke-render, render fixture metric, and render-warning jobs so shader syntax/header drift, Swift/Metal binding drift, basic parser/import regressions, GPU fixture output regressions, and missing user-facing warnings are caught before app runtime.

Renderer parity tools:

- `compare_cloud_pbrt_v4.sh`: renders a tiny PBRT-v4-compatible `clouds.pbrt` variant with local PBRT v4 and RayLoom, writes RGB-only comparison artifacts to a temp directory, and reports channel statistics plus RGB RMSE. It compiles a fresh temporary `default.metallib` from `Sources/mac_pbrt/Shaders/Kernels.metal` and runs RayLoom with `RAYLOOM_METALLIB_PATH` so comparisons do not accidentally use stale bundled shader code. Set `CLOUD_SCENE=...` to target other full cloud scenes such as Disney cloud, `SPP=... WIDTH=... HEIGHT=...` for tiny parity probes, `RAYLOOM_NANOVDB_MAX_DENSE_VOXELS=...` to probe NanoVDB dense-import resolution tradeoffs, and `RAYLOOM_METALLIB_PATH=...` to provide a prebuilt library. This is a manual renderer-internals tool, not a CI gate, because it depends on a locally built `pbrt-v4/build/pbrt`.
