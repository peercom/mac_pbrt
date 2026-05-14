# Dependencies

## Draco

`RayLoom_DracoBridge` currently links against a local Draco install at `ThirdParty/draco-install`. This is still not as clean as a SwiftPM binary target or a source-package dependency, but the local build is now reproducible from the vendored `ThirdParty/draco-src` tree.

Bootstrap or refresh Draco with:

```sh
tools/maintenance/bootstrap_draco.sh --clean
```

Validate the expected headers and static library with:

```sh
tools/maintenance/check_draco_dependency.sh
```

`ThirdParty/draco-build` is a disposable CMake build tree and must not be committed. `ThirdParty/draco-install` is the local install consumed by `Package.swift` until the dependency policy is replaced with a proper SwiftPM binary target, submodule workflow, or external package.
