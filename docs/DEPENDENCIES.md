# Dependencies

## Draco

`RayLoom_DracoBridge` currently links against a local Draco install at `ThirdParty/draco-install`. This is still not as clean as a SwiftPM binary target or a source-package dependency, but the local build is now reproducible from the `ThirdParty/draco-src` submodule.

From a fresh checkout, initialize the root submodules first:

```sh
git submodule update --init --recursive ThirdParty/draco-src
```

Bootstrap or refresh Draco with:

```sh
tools/maintenance/bootstrap_draco.sh --clean
```

Validate the expected headers and static library with:

```sh
tools/maintenance/check_draco_dependency.sh
```

`ThirdParty/draco-build` is a disposable CMake build tree and must not be committed. `ThirdParty/draco-install` is the local install consumed by `Package.swift` until the dependency policy is replaced with a proper SwiftPM binary target, submodule workflow, or external package.

## Git Submodules

The root repository intentionally tracks three gitlinks:

- `ThirdParty/draco-src`: source used to rebuild the local Draco install.
- `pbrt-v4`: upstream PBRT reference checkout.
- `tungsten_clone`: upstream Tungsten reference checkout.

Keep `.gitmodules` in sync with those gitlinks. Run:

```sh
tools/maintenance/check_git_submodules.sh
```

`tools/maintenance/preflight.sh` runs this check before dependency validation, build, and tests.
