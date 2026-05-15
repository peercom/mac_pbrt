# Manual Swift Test Scripts

These scripts are not part of the Xcode target build.
They are kept here for ad-hoc CLI validation and debugging.
Scripts that need external scenes or images take explicit environment variables such as
`RAYLOOM_MANUAL_SCENE`, `RAYLOOM_MANUAL_EXR`, or `RAYLOOM_MANUAL_BMW_SCENE`.

Examples in this folder:
- renderer and scene smoke checks
- EXR read/write probes
- math/fresnel/transform sanity checks
