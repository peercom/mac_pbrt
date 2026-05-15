# Maintenance Scripts

This folder contains one-off project maintenance helpers that used to live in the repository root. Most of them mutate the Xcode project, regenerate spectral tables, or patch shader/source payloads.

Treat these as manual tools, not part of the normal build or test path. Prefer SwiftPM/Xcode project configuration changes in source when possible.

Release-oriented checks:

- `check_git_submodules.sh`: verifies every gitlink has a `.gitmodules` entry and no stray nested Git repository is sitting inside the source tree.
- `check_draco_dependency.sh`: verifies the local Draco install expected by `Package.swift`.
- `check_portable_test_fixtures.sh`: rejects personal absolute paths and XCTest external-fixture skips under production sources, tests, package/project config, and CI config.
- `check_metal_shaders.sh`: compiles the Metal shader entry point into AIR and a metallib outside the repo.
- `check_shader_contracts.sh`: runs the Swift/Metal binding-contract tests that pin kernel names, buffer indices, texture indices, and representative parsed Metal signatures.
- `check_scene_fixtures.sh`: builds the CLI once, then imports representative PBRT fixture scenes without rendering.
- `check_render_fixture_metrics.sh`: builds the CLI once, compiles a temporary Metal shader library for GPU `path` fixtures, then renders fixtures from `Tests/Fixtures/render` or an absolute/relative `RENDER_FIXTURE_DIR` override and compares decoded PNG luminance/channel metrics against checked-in bounds.
- `check_render_warnings.sh`: builds the release CLI once, then renders a Wavefront fixture with a deliberately missing image texture and verifies a user-facing render warning is printed with the missing filename.
- `check_smoke_render.sh`: renders a generated 16x16 CPU smoke scene and validates PNG dimensions plus bounded image-content metrics.
- `check_xcode_release.sh`: builds the `RayLoom_Architect` Xcode Release app with signing disabled and DerivedData outside the repo.
- `check_repo_hygiene.sh`: rejects generated artifacts such as logs, `.DS_Store`, local build output, Metal intermediates, and Draco build trees.
- `preflight.sh --strict-hygiene`: runs the submodule check, Draco check, portable fixture check, whitespace check, SwiftPM build/test, and repository hygiene gate.

The GitHub Actions workflow at `.github/workflows/preflight.yml` runs the strict preflight gate and the Xcode Release app build on `macos-26` after rebuilding Draco from the checked-out submodule.
It also runs separate Metal shader compile, shader-contract, scene fixture import, smoke-render, render fixture metric, and render-warning jobs so shader syntax/header drift, Swift/Metal binding drift, basic parser/import regressions, GPU fixture output regressions, and missing user-facing warnings are caught before app runtime.
