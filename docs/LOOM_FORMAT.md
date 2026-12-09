# Loom Binary Scene Format (.loom)

**Version:** 24
**Byte order:** Little-endian
**Status:** Stable (v21)

## Overview

Loom is a binary scene file format designed for fast serialization and deserialization of mac_pbrt scene data. It captures the complete state of a parsed PBRT scene — settings, camera, textures, materials, lights, geometry, and instances — in a single self-contained file with embedded image data.

The primary use case is caching: parse a `.pbrt` scene file once (which may involve reading PLY meshes, loading textures from disk, and resolving texture/material references), then save the fully resolved scene as `.loom` for near-instant reload on subsequent runs.

### Design goals

- **Fast load**: Sequential reads, no back-patching, no external file dependencies
- **Self-contained**: All image texture data is embedded as raw float blobs
- **Topologically sorted**: Textures and materials are written in dependency order so the reader can reconstruct them in a single forward pass
- **Compact representation**: Object references use array indices (UInt32) rather than strings

## File Layout

```
┌─────────────────────────────────────────┐
│  Header (16 bytes)                      │
├─────────────────────────────────────────┤
│  Table of Contents (N × 20 bytes)       │
├─────────────────────────────────────────┤
│  Section 0 data                         │
│  Section 1 data                         │
│  ...                                    │
│  Section N-1 data                       │
└─────────────────────────────────────────┘
```

## Header

| Offset | Size | Type   | Description                          |
|--------|------|--------|--------------------------------------|
| 0      | 4    | UInt32 | Magic number: `0x4D4F4F4C` ("LOOM") |
| 4      | 4    | UInt32 | Version (currently `24`)             |
| 8      | 4    | UInt32 | Flags (reserved, must be `0`)        |
| 12     | 4    | UInt32 | Section count (N)                    |

## Table of Contents

Immediately follows the header. Each entry is 20 bytes:

| Offset | Size | Type   | Description                                |
|--------|------|--------|--------------------------------------------|
| 0      | 4    | UInt32 | Section type ID                            |
| 4      | 8    | UInt64 | Byte offset from start of file             |
| 12     | 8    | UInt64 | Section size in bytes                      |

Sections can appear in any order in the TOC, though the canonical write order is by section ID. The reader uses the TOC to seek to each section and processes them in dependency order.

## Primitive Types

All multi-byte values are little-endian.

| Type        | Size    | Description                                       |
|-------------|---------|---------------------------------------------------|
| UInt8       | 1       | Unsigned byte                                     |
| UInt32      | 4       | Unsigned 32-bit integer                           |
| UInt64      | 8       | Unsigned 64-bit integer                           |
| Int32       | 4       | Signed 32-bit integer                             |
| Float       | 4       | IEEE 754 single-precision float (stored as UInt32 bit pattern) |
| Bool        | 1       | `0` = false, non-zero = true                      |
| String      | 4 + len | UInt32 byte length, followed by UTF-8 bytes (no null terminator) |
| Spectrumf   | 16      | 4 × Float (4-wavelength spectral packet)          |
| Transform   | 64      | 4×4 Float matrix, row-major order                 |
| Point3f     | 12      | 3 × Float (x, y, z)                               |
| Normal3f    | 12      | 3 × Float (x, y, z)                               |
| Vector3f    | 12      | 3 × Float (x, y, z)                               |
| SIMD4x4     | 64      | 4×4 Float matrix, column-major order (simd layout) |
| FloatArray  | 4 + N×4 | UInt32 count, followed by count × Float            |
| OptionalU32 | 4       | UInt32; value `0xFFFFFFFF` represents nil          |

### Nil Sentinel

The value `0xFFFFFFFF` is reserved as the nil sentinel for optional UInt32 fields (texture references, material references). Any index field with this value means "not present."

## Sections

### Section 0: Settings

| Field                 | Type   | Description                        |
|-----------------------|--------|------------------------------------|
| integratorName        | String | e.g. `"volpath"`, `"path"`         |
| maxDepth              | UInt32 | Maximum path bounces               |
| filmResolutionX       | UInt32 | Image width in pixels              |
| filmResolutionY       | UInt32 | Image height in pixels             |
| iso                   | Float  | Film sensor ISO                    |
| whiteBalance          | Float  | White balance temperature           |
| sensorName            | String | Sensor model name                  |
| outputColorSpaceName  | String | e.g. `"srgb"`, `"dci-p3"`         |
| maxComponentValue     | Float  | Maximum component value for film   |
| simplePathSampleLights | Bool  | SimplePath direct-light sampling toggle |
| simplePathSampleBSDF   | Bool  | SimplePath BSDF-sampling toggle         |
| aoCosSample            | Bool  | Ambient Occlusion cosine-hemisphere sampling toggle |
| aoMaxDistance          | Float | Ambient Occlusion occlusion ray distance limit |
| lightSamplerStrategy   | String | Integrator light sampler strategy in v8+: `"uniform"`, `"power"`, `"bvh"`, or `"exhaustive"` |
| sppmPhotonsPerIteration | Int32 | SPPM photon count in v14+ (`-1` means PBRT default) |
| sppmInitialRadius      | Float | SPPM initial radius in v14+ (`-1` means PBRT default) |
| sppmAlpha              | Float | SPPM radius update alpha in v14+ |
| sppmSeed               | Int32 | SPPM RNG seed in v14+ |
| functionName           | String | Function integrator function in v14+ |
| functionFilename       | String | Function integrator MSE output path in v14+ |
| functionImageFilename  | String | Function integrator reference image path in v14+ |
| functionSkipBad        | Bool  | Function integrator bad-sample handling in v14+ |

### Section 1: Camera

| Field            | Type      | Description                            |
|------------------|-----------|----------------------------------------|
| cameraType       | String    | `"perspective"`, `"orthographic"`, `"spherical"`, or `"realistic"` |
| cameraTransform  | Transform | World-to-camera transform (row-major)  |
| fov              | Float     | Field of view in degrees               |
| shutterOpen      | Float     | Shutter open time                      |
| shutterClose     | Float     | Shutter close time                     |
| cameraMediumName | String    | Name of participating medium (or `""`) |
| eye              | Point3f   | LookAt eye position                    |
| look             | Point3f   | LookAt target position                 |
| up               | Vector3f  | LookAt up vector                       |
| sphericalMapping | String    | `"equalarea"` or `"equirectangular"` for spherical cameras |
| hasFrameAspectRatio | Bool | Whether `frameAspectRatio` follows |
| frameAspectRatio | Float | Version 5+, if hasFrameAspectRatio |
| hasRealisticLensFile | Bool | Version 15+, whether realistic lens metadata follows |
| realisticLensFile | String | Version 15+, if hasRealisticLensFile |
| realisticApertureDiameterMM | Float | Version 15+, realistic camera aperture diameter |
| realisticFocusDistance | Float | Version 15+, realistic camera focus distance |
| hasRealisticFallbackFocalLength | Bool | Version 15+, whether a fallback focal length follows |
| realisticFallbackFocalLengthMM | Float | Version 15+, if hasRealisticFallbackFocalLength |
| hasScreenWindow | Bool | Version 16+, whether an explicit projective camera screen window follows |
| screenWindowXMin | Float | Version 16+, if hasScreenWindow |
| screenWindowXMax | Float | Version 16+, if hasScreenWindow |
| screenWindowYMin | Float | Version 16+, if hasScreenWindow |
| screenWindowYMax | Float | Version 16+, if hasScreenWindow |

### Section 2: Sampler

| Field | Type   | Description                                                                 |
|-------|--------|-----------------------------------------------------------------------------|
| type  | UInt32 | `0` = independent, `1` = halton, `2` = sobol, `3` = paddedsobol, `4` = zsobol, `5` = pmj02bn, `6` = stratified |
| spp   | UInt32 | Samples per pixel                                                           |

Additional fields by type:
- **Independent** (`0`): `seed: UInt32`
- **Halton** (`1`): `randomization: String`, `seed: UInt32` in v7+ (omitted in v6 and older)
- **Sobol** (`2`): `randomization: String`, `seed: UInt32` in v7+ (omitted in v6 and older)
- **PaddedSobol** (`3`): `randomization: String`, `seed: UInt32`
- **ZSobol** (`4`): `randomization: String`, `seed: UInt32`
- **PMJ02BN** (`5`): `seed: UInt32`
- **Stratified** (`6`): `xSamples: UInt32`, `ySamples: UInt32`, `jitter: Bool`, `seed: UInt32` in v6+ (`seed` omitted in v5 and older)

### Section 3: Filter

| Field  | Type   | Description                                             |
|--------|--------|---------------------------------------------------------|
| type   | UInt32 | `0` = gaussian, `1` = triangle, `2` = box, `3` = mitchell, `4` = lanczos, `0xFF` = none |
| radiusX | Float | X radius                                                |
| radiusY | Float | Y radius                                                |

Additional fields by type:
- **Gaussian** (`0`): `sigma: Float` in v6+ (`alpha: Float` in v5 and older)
- **Mitchell** (`3`): `B: Float`, `C: Float`
- **Lanczos** (`4`): `tau: Float`

### Section 4: Media

| Field | Type   | Description          |
|-------|--------|----------------------|
| count | UInt32 | Number of named media |

Each medium entry:

| Field | Type   | Description        |
|-------|--------|--------------------|
| name  | String | Medium name        |
| type  | UInt32 | `0` = homogeneous, `1` = grid |

**Homogeneous** (`type=0`):

| Field   | Type      | Description                |
|---------|-----------|----------------------------|
| sigma_a | Spectrumf | Absorption coefficient     |
| sigma_s | Spectrumf | Scattering coefficient     |
| Le      | Spectrumf | Version 2+, medium emission |
| Lescale | Float     | Version 2+, emission scale |
| g       | Float     | Henyey-Greenstein asymmetry |

**Grid** (`type=1`):

| Field         | Type       | Description                     |
|---------------|------------|---------------------------------|
| sigma_a       | Spectrumf  | Absorption coefficient          |
| sigma_s       | Spectrumf  | Scattering coefficient          |
| Le            | Spectrumf  | Version 2+, constant medium emission |
| Lescale       | Float      | Version 2+, constant emission scale |
| LescaleGrid   | FloatArray | Version 2+, optional per-voxel emission scale |
| temperatureGrid | FloatArray | Version 2+, optional per-voxel blackbody temperature |
| temperatureScale | Float   | Version 2+, blackbody temperature scale |
| temperatureOffset | Float  | Version 2+, blackbody temperature offset/cutoff |
| g             | Float      | Henyey-Greenstein asymmetry     |
| scale         | Float      | Density scale factor            |
| hasHomogeneousMajorant | Bool | Version 20+, whether a homogeneous majorant density follows |
| homogeneousMajorantDensity | Float | Version 20+, if `hasHomogeneousMajorant` |
| nx            | UInt32     | Grid X resolution               |
| ny            | UInt32     | Grid Y resolution               |
| nz            | UInt32     | Grid Z resolution               |
| densityGrid   | FloatArray | nx × ny × nz density values     |
| mediumToWorld  | SIMD4x4   | Medium-to-world transform       |
| worldToMedium  | SIMD4x4   | World-to-medium transform       |

Version 22 appends the density texture coordinate offset. Version 23 stores whether density also supplies the temperature field alongside the temperature array. Version 24 appends a Boolean after the density coordinate offset. When true, three UInt32 dimensions and a SIMD4x4 transform follow. These map normalized density coordinates to the independently positioned temperature texture. Older files use the density lattice for both fields.

### Section 5: Image Blobs

Pre-decoded image texture data, stored as raw floats. Textures reference blobs by index.

| Field | Type   | Description       |
|-------|--------|-------------------|
| count | UInt32 | Number of blobs   |

Each blob:

| Field    | Type              | Description                              |
|----------|-------------------|------------------------------------------|
| filename | String            | Original source filename (for diagnostics) |
| width    | UInt32            | Image width in pixels                    |
| height   | UInt32            | Image height in pixels                   |
| format   | UInt8             | `0` = 1 channel (grayscale), `1` = 4 channels (RGBA spectral) |
| reserved | UInt8             | Must be `0`                              |
| data     | Float × (W×H×C)  | Raw float pixel data, row-major          |

### Section 6: Float Textures

Topologically sorted — textures appear after their dependencies.

| Field | Type   | Description            |
|-------|--------|------------------------|
| count | UInt32 | Number of float textures |

Each texture:

| Field | Type   | Description      |
|-------|--------|------------------|
| name  | String | Texture name (anonymous textures use `__anon_float_N` prefix) |

Followed by a type-discriminated payload:

#### Type 0: Constant
| Field | Type  |
|-------|-------|
| value | Float |

#### Type 1: Image
| Field    | Type          | Description                |
|----------|---------------|----------------------------|
| blobIdx  | UInt32        | Index into image blobs     |
| filename | String        | Original filename          |
| su       | Float         | UV scale U                 |
| sv       | Float         | UV scale V                 |
| du       | Float         | UV offset U                |
| dv       | Float         | UV offset V                |
| wrapMode | UInt8         | `0` = repeat, `1` = black, `2` = clamp |
| scale    | Float         | MIPMap scale factor        |

#### Type 2: Scale
| Field    | Type   | Description               |
|----------|--------|---------------------------|
| texIdx   | UInt32 | Float texture index       |
| scaleIdx | UInt32 | Float texture index (scale factor) |

#### Type 3: Mix
| Field     | Type   | Description              |
|-----------|--------|--------------------------|
| tex1Idx   | UInt32 | Float texture index      |
| tex2Idx   | UInt32 | Float texture index      |
| amountIdx | UInt32 | Float texture index (mix amount) |

#### Type 4: Checkerboard
| Field    | Type   | Description              |
|----------|--------|--------------------------|
| tex1Idx  | UInt32 | Float texture index      |
| tex2Idx  | UInt32 | Float texture index      |
| su, sv, du, dv | 4 × Float | UV mapping     |

#### Type 5: Wrinkled
| Field          | Type      | Description              |
|----------------|-----------|--------------------------|
| textureToWorld | Transform | 3D mapping transform     |
| octaves        | UInt32    | Number of octaves        |
| omega          | Float     | Roughness parameter      |

#### Type 6: FBm
| Field          | Type      | Description              |
|----------------|-----------|--------------------------|
| textureToWorld | Transform | 3D mapping transform     |
| octaves        | UInt32    | Number of octaves        |
| omega          | Float     | Roughness parameter      |

#### Type 7: Invert (v9+)
| Field  | Type   | Description         |
|--------|--------|---------------------|
| texIdx | UInt32 | Float texture index |

#### Type 8: Checkerboard3D (v19+)
| Field          | Type      | Description          |
|----------------|-----------|----------------------|
| tex1Idx        | UInt32    | Float texture index  |
| tex2Idx        | UInt32    | Float texture index  |
| textureToWorld | Transform | 3D mapping transform |

#### Type 9: Dots (v19+)
| Field    | Type        | Description         |
|----------|-------------|---------------------|
| insideIdx | UInt32     | Float texture index |
| outsideIdx | UInt32    | Float texture index |
| su, sv, du, dv | 4 × Float | UV mapping      |

#### Type 10: Bilerp (v19+)
| Field | Type        | Description |
|-------|-------------|-------------|
| su, sv, du, dv | 4 × Float | UV mapping |
| v00, v01, v10, v11 | 4 × Float | Corner values |

#### Type 11: DirectionMix (v19+)
| Field  | Type     | Description         |
|--------|----------|---------------------|
| tex1Idx | UInt32  | Float texture index |
| tex2Idx | UInt32  | Float texture index |
| dir    | Vector3f | Blend direction     |

#### Type 12: Windy (v19+)
| Field          | Type      | Description          |
|----------------|-----------|----------------------|
| textureToWorld | Transform | 3D mapping transform |

### Section 7: Spectrum Textures

Same structure as float textures, but values are `Spectrumf` (4 × Float) instead of `Float`.

| Field | Type   | Description                  |
|-------|--------|------------------------------|
| count | UInt32 | Number of spectrum textures  |

Each texture:

| Field | Type   | Description      |
|-------|--------|------------------|
| name  | String | Texture name (anonymous textures use `__anon_spectrum_N`) |

Type IDs and layouts mirror float textures where applicable (0=constant, 1=image, 2=scale, 3=mix, 4=checkerboard), with `Spectrumf` in place of `Float` for value fields. Note: mix texture's `amount` is still a float texture reference.

Additional spectrum-only or spectrum-specific type IDs:

| Type | Version | Payload |
|------|---------|---------|
| 5 | v9+ | Invert: one spectrum texture index |
| 6 | v19+ | Checkerboard3D: two spectrum texture indices and `textureToWorld` |
| 7 | v19+ | Dots: inside/outside spectrum texture indices and UV mapping |
| 8 | v19+ | Bilerp: UV mapping and four `Spectrumf` corner values |
| 9 | v19+ | DirectionMix: two spectrum texture indices and `Vector3f dir` |
| 10 | v19+ | Marble: `textureToWorld`, `octaves`, `omega`, `scale`, `variation` |
| 11 | v19+ | FloatToSpectrum: one float texture index |
| 12 | v19+ | ConductorKFromReflectance: one spectrum reflectance texture index |

### Section 8: Materials

Topologically sorted (MixMaterial children appear before the parent).

| Field | Type   | Description            |
|-------|--------|------------------------|
| count | UInt32 | Number of materials    |

Each material:

| Field         | Type        | Description                          |
|---------------|-------------|--------------------------------------|
| name          | String      | Material name (`__anon_mat_N` for anonymous) |
| displacementIdx | OptionalU32 | Float texture index, or nil        |
| alphaIdx      | OptionalU32 | Float texture index, or nil          |
| normalIdx     | OptionalU32 | Spectrum texture index for material normal map in v11+, or nil |
| type          | UInt32      | Material type discriminator          |

Material type payloads:

#### Type 0: Matte
| Field    | Type   | Description          |
|----------|--------|----------------------|
| kdIdx    | UInt32 | Spectrum texture (diffuse reflectance) |
| sigmaIdx | UInt32 | Float texture (sigma) |

#### Type 1: Mirror
| Field  | Type   | Description          |
|--------|--------|----------------------|
| krIdx  | UInt32 | Spectrum texture (reflectance) |

#### Type 2: Metal
| Field       | Type   | Description                |
|-------------|--------|----------------------------|
| etaIdx      | UInt32 | Spectrum texture (eta)     |
| kIdx        | UInt32 | Spectrum texture (k)       |
| uRoughIdx   | UInt32 | Float texture              |
| vRoughIdx   | UInt32 | Float texture              |
| remapRoughness | Bool | Roughness remapping flag  |

#### Type 3: Glass
| Field       | Type   | Description                |
|-------------|--------|----------------------------|
| krIdx       | UInt32 | Spectrum texture           |
| ktIdx       | UInt32 | Spectrum texture           |
| uRoughIdx   | UInt32 | Float texture              |
| vRoughIdx   | UInt32 | Float texture              |
| indexIdx    | UInt32 | Float texture (IOR)        |
| hasEtaSpec  | Bool   | Has spectral IOR?          |
| etaSpecIdx  | UInt32 | Spectrum texture (only if hasEtaSpec) |
| remapRoughness | Bool | Roughness remapping flag  |

#### Type 4: Plastic
| Field      | Type   | Description          |
|------------|--------|----------------------|
| kdIdx      | UInt32 | Spectrum texture     |
| ksIdx      | UInt32 | Spectrum texture     |
| roughIdx   | UInt32 | Float texture        |
| remapRoughness | Bool | Roughness remapping flag in v10+; older files default to true |

#### Type 5: ThinDielectric
| Field    | Type   | Description          |
|----------|--------|----------------------|
| indexIdx | UInt32 | Float texture (IOR)  |

#### Type 6: CoatedDiffuse
| Field       | Type   | Description          |
|-------------|--------|----------------------|
| refIdx      | UInt32 | Spectrum texture (reflectance) |
| uRoughIdx   | UInt32 | Float texture        |
| vRoughIdx   | UInt32 | Float texture        |
| thickIdx    | UInt32 | Float texture        |
| etaIdx      | UInt32 | Float texture        |
| albIdx      | UInt32 | Spectrum texture (albedo) |
| gIdx        | UInt32 | Float texture        |
| maxDepth    | UInt32 | LayeredBxDF max depth |
| nSamples    | UInt32 | LayeredBxDF samples  |
| remapRoughness | Bool |                     |

#### Type 7: CoatedConductor
| Field            | Type   | Description          |
|------------------|--------|----------------------|
| conductorEtaIdx  | UInt32 | Spectrum texture     |
| conductorKIdx    | UInt32 | Spectrum texture     |
| conductorURoughIdx | UInt32 | Float texture      |
| conductorVRoughIdx | UInt32 | Float texture      |
| interfaceURoughIdx | UInt32 | Float texture      |
| interfaceVRoughIdx | UInt32 | Float texture      |
| thickIdx         | UInt32 | Float texture        |
| interfaceEtaIdx  | UInt32 | Float texture        |
| albIdx           | UInt32 | Spectrum texture     |
| gIdx             | UInt32 | Float texture        |
| maxDepth         | UInt32 |                      |
| nSamples         | UInt32 |                      |
| remapRoughness   | Bool   |                      |

#### Type 8: Mix
| Field    | Type   | Description          |
|----------|--------|----------------------|
| m1Idx    | UInt32 | Material index       |
| m2Idx    | UInt32 | Material index       |
| amountIdx | UInt32 | Float texture index |

#### Type 9: Hair
| Field         | Type   | Description                    |
|---------------|--------|--------------------------------|
| hasSigmaA     | Bool   |                                |
| sigmaAIdx     | UInt32 | Spectrum texture (if present)  |
| hasColor      | Bool   |                                |
| colorIdx      | UInt32 | Spectrum texture (if present)  |
| hasEumelanin  | Bool   |                                |
| eumelaninIdx  | UInt32 | Float texture (if present)     |
| hasPheomelanin | Bool  |                                |
| pheomelaninIdx | UInt32 | Float texture (if present)    |
| etaIdx        | UInt32 | Float texture                  |
| betaMIdx      | UInt32 | Float texture                  |
| betaNIdx      | UInt32 | Float texture                  |
| alphaIdx      | UInt32 | Float texture                  |

Note: For hair optional fields, the UInt32 index is only present when the preceding Bool is `true`.

#### Type 10: Subsurface
| Field    | Type   | Description |
|----------|--------|-------------|
| refIdx   | UInt32 | Spectrum texture (reflectance) |
| mfpIdx   | UInt32 | Spectrum texture (mean free path) |
| etaIdx   | UInt32 | Float texture |
| uRoughIdx | UInt32 | Float texture |
| vRoughIdx | UInt32 | Float texture |
| remapRoughness | Bool | Roughness remapping flag |
| scale    | Float  | Mean-free-path scale |

#### Type 11: DiffuseTransmission
| Field    | Type   | Description |
|----------|--------|-------------|
| refIdx   | UInt32 | Spectrum texture (reflectance) |
| transIdx | UInt32 | Spectrum texture (transmittance) |
| scaleIdx | UInt32 | Float texture |

#### Type 12: Measured
| Field    | Type   | Description |
|----------|--------|-------------|
| filename | String | Original `.bsdf` filename |
| phiI | FloatArray | Version 21+, measured-BSDF incoming azimuth samples |
| thetaI | FloatArray | Version 21+, measured-BSDF incoming elevation samples |
| wavelengths | FloatArray | Version 21+, spectral wavelength samples, empty for RGB files |
| ndf / sigma / vndf / luminance / rgb / spectra | FloatArray groups | Version 21+, embedded measured-BSDF tensor payloads |
| *_XSize / *_YSize | UInt32 pairs | Version 21+, tensor grid dimensions for each payload |

### Section 9: Lights

Standalone lights only — `DiffuseAreaLight` instances are stored inline on their primitives.

| Field | Type   | Description       |
|-------|--------|-------------------|
| count | UInt32 | Number of lights  |

Each light has a type discriminator UInt32 followed by type-specific data:

#### Type 0: Point
| Field | Type      | Description    |
|-------|-----------|----------------|
| pLight | Point3f  | Position       |
| I     | Spectrumf | Intensity      |
| blackbodyTemperature | Float | PBRT blackbody metadata in v12+ |
| blackbodyScale | Float | PBRT blackbody scale metadata in v12+ |

#### Type 1: Distant
| Field  | Type      | Description    |
|--------|-----------|----------------|
| wLight | Vector3f  | Direction      |
| L      | Spectrumf | Radiance       |
| blackbodyTemperature | Float | PBRT blackbody metadata in v12+ |
| blackbodyScale | Float | PBRT blackbody scale metadata in v12+ |

#### Type 2: Spot
| Field          | Type      | Description              |
|----------------|-----------|--------------------------|
| I              | Spectrumf | Intensity                |
| pLight         | Point3f   | Position (informational) |
| wLight         | Vector3f  | Direction (informational) |
| cosTotalWidth  | Float     | Cosine of outer cone angle |
| cosFalloffStart | Float    | Cosine of inner cone angle |
| objToWorld     | Transform | Object-to-world transform |
| blackbodyTemperature | Float | PBRT blackbody metadata in v12+ |
| blackbodyScale | Float | PBRT blackbody scale metadata in v12+ |

#### Type 3: Goniometric
| Field      | Type      | Description              |
|------------|-----------|--------------------------|
| I          | Spectrumf | Intensity                |
| pLight     | Point3f   | Position                 |
| texMapName | String    | Distribution texture file |
| objToWorld | Transform | Object-to-world transform |

#### Type 4: Projection
| Field      | Type      | Description              |
|------------|-----------|--------------------------|
| I          | Spectrumf | Intensity                |
| pLight     | Point3f   | Position                 |
| texMapName | String    | Projection texture file  |
| fov        | Float     | Projection FOV (degrees) |
| objToWorld | Transform | Object-to-world transform (v3+) |

#### Type 5: InfiniteArea
| Field        | Type      | Description              |
|--------------|-----------|--------------------------|
| L            | Spectrumf | Scale factor             |
| lightToWorld | Transform | Light-to-world transform |
| filename     | String    | HDR environment map (or `""`) |
| blackbodyTemperature | Float | PBRT blackbody metadata in v12+ |
| blackbodyScale | Float | PBRT blackbody scale metadata in v12+ |

#### Type 6: ImageInfinite
| Field        | Type      | Description              |
|--------------|-----------|--------------------------|
| L            | Spectrumf | Scale factor             |
| filename     | String    | HDR environment map      |
| lightToWorld | Transform | Light-to-world transform |
| hasPortal    | Bool      | Version 13+, whether a portal quad follows |
| portalVertex0..3 | Point3f | Version 13+, if hasPortal |

### Section 10: Instances

Named prototype groups. Each group contains the primitives that make up an instanced object definition.

| Field | Type   | Description              |
|-------|--------|--------------------------|
| count | UInt32 | Number of instance groups |

Each group:

| Field     | Type   | Description                       |
|-----------|--------|-----------------------------------|
| name      | String | Instance group name               |
| primCount | UInt32 | Number of primitives in prototype |
| prims     | ...    | primCount × Primitive records     |

### Section 11: Primitives

The top-level scene primitive list.

| Field | Type   | Description           |
|-------|--------|-----------------------|
| count | UInt32 | Number of primitives  |

Each primitive has a type discriminator:

#### Type 0: Geometric Primitive
| Field         | Type      | Description                    |
|---------------|-----------|--------------------------------|
| shape         | Shape     | Inline shape data (see below) |
| materialIdx   | UInt32    | Material index                 |
| insideMedium  | String    | Named medium (or `""`)         |
| outsideMedium | String    | Named medium (or `""`)         |
| hasAreaLight  | Bool      |                                |
| Lemit         | Spectrumf | Emission (if hasAreaLight)     |
| twoSided      | Bool      | Two-sided emission (if hasAreaLight) |
| hasImage      | Bool      | Version 5+, if hasAreaLight    |
| imageWidth    | UInt32    | Version 5+, if hasImage        |
| imageHeight   | UInt32    | Version 5+, if hasImage        |
| imageScale    | Spectrumf | Version 5+, if hasImage        |
| imagePixels   | Float RGB | Version 5+, `width*height*3` floats |
| blackbodyTemperature | Float | Version 12+, if hasAreaLight |
| blackbodyScale | Float | Version 12+, if hasAreaLight |

#### Type 1: Mesh Primitive
| Field         | Type         | Description                    |
|---------------|--------------|--------------------------------|
| mesh          | TriangleMesh | Inline mesh data (see below)  |
| materialIdx   | UInt32       | Material index                 |
| objectToWorld | Transform    | Object-to-world transform      |
| insideMedium  | String       | Named medium (or `""`)         |
| outsideMedium | String       | Named medium (or `""`)         |
| hasEmission   | Bool         |                                |
| emission      | Spectrumf    | (if hasEmission)               |
| twoSided      | Bool         | (if hasEmission)               |
| hasImage      | Bool         | Version 5+, if hasEmission     |
| imageWidth    | UInt32       | Version 5+, if hasImage        |
| imageHeight   | UInt32       | Version 5+, if hasImage        |
| imageScale    | Spectrumf    | Version 5+, if hasImage        |
| imagePixels   | Float RGB    | Version 5+, `width*height*3` floats |
| blackbodyTemperature | Float | Version 12+, if hasEmission |
| blackbodyScale | Float | Version 12+, if hasEmission |

#### Type 2: Instance Primitive
| Field           | Type      | Description                     |
|-----------------|-----------|---------------------------------|
| name            | String    | Instance group name (from Section 10) |
| instanceToWorld | Transform | Per-instance transform          |

When an instance prototype contains emissive geometry, readers re-register placed area-light
sampling entries using `instanceToWorld`, matching PBRT text-scene loading behavior.

## Shape Encoding

Each shape starts with a UInt32 type discriminator:

In `.loom` v4 and newer, revolved-shape `phiMax` fields are stored in PBRT scene units
(degrees). Older v3 files stored the internal radian value for cylinder/disk/cone; the reader
converts those legacy values during load.

#### Type 0: Sphere
| Field        | Type      |
|--------------|-----------|
| objectToWorld | Transform |
| reverseOrientation | Bool |
| radius       | Float     |
| zMin         | Float     |
| zMax         | Float     |
| phiMax       | Float     | Degrees in version 4+ |

#### Type 1: Cylinder
Same layout as Sphere.

#### Type 2: Disk
| Field        | Type      |
|--------------|-----------|
| objectToWorld | Transform |
| reverseOrientation | Bool |
| height       | Float     |
| radius       | Float     |
| innerRadius  | Float     |
| phiMax       | Float     | Degrees in version 4+ |

#### Type 3: Cone
| Field        | Type      |
|--------------|-----------|
| objectToWorld | Transform |
| reverseOrientation | Bool |
| radius       | Float     |
| height       | Float     |
| phiMax       | Float     | Degrees in version 4+ |

#### Type 4: Curve
| Field        | Type      | Description |
|--------------|-----------|-------------|
| objectToWorld | Transform | Object-to-world transform |
| reverseOrientation | Bool | PBRT orientation flag |
| type         | String    | Curve type, for example `"cylinder"` |
| basis        | String    | Curve basis, for example `"bezier"` |
| pointCount   | UInt32    | Number of control points |
| p            | Point3f[] | Control points |
| width        | Float[]   | Width values |

#### Type 5: Paraboloid
| Field        | Type      |
|--------------|-----------|
| objectToWorld | Transform |
| reverseOrientation | Bool |
| radius       | Float     |
| zMin         | Float     |
| zMax         | Float     |
| phiMax       | Float     | Degrees |

#### Type 6: Hyperboloid
| Field        | Type      |
|--------------|-----------|
| objectToWorld | Transform |
| reverseOrientation | Bool |
| p1           | Point3f   |
| p2           | Point3f   |
| phiMax       | Float     | Degrees |

## Triangle Mesh Encoding

| Field         | Type                   | Description                      |
|---------------|------------------------|----------------------------------|
| nTriangles    | UInt32                 | Number of triangles              |
| nVertices     | UInt32                 | Number of vertices               |
| indexCount    | UInt32                 | Length of index array (= nTriangles × 3) |
| vertexIndices | UInt32 × indexCount    | Triangle vertex indices          |
| positions     | Point3f × nVertices    | Vertex positions                 |
| hasNormals    | Bool                   |                                  |
| normals       | Normal3f × nVertices   | Per-vertex normals (if present)  |
| hasUVs        | Bool                   |                                  |
| uvs           | (Float, Float) × nVertices | Per-vertex UV coordinates (if present) |

## Read Order

The reader processes sections in dependency order, regardless of file order:

1. **Settings** — integrator config, film resolution
2. **Camera** — camera parameters
3. **Sampler** — sampling strategy
4. **Filter** — pixel reconstruction filter
5. **Media** — participating media definitions
6. **Image Blobs** — raw texture data (must precede textures)
7. **Float Textures** — topological order ensures dependencies resolve
8. **Spectrum Textures** — may reference float textures for mix amounts
9. **Materials** — reference textures and (for MixMaterial) other materials
10. **Instances** — prototype primitive groups (must precede top-level primitives)
11. **Primitives** — top-level scene primitives, may reference instances
12. **Lights** — standalone lights

## Conventions

- **Anonymous objects**: Textures and materials not explicitly named in the PBRT source receive generated names (`__anon_float_N`, `__anon_spectrum_N`, `__anon_mat_N`). These are written to the file but filtered out when populating the named dictionaries on read.
- **Image deduplication**: Image blobs are deduplicated by original filename. Multiple textures referencing the same source image share one blob.
- **Topological sort**: The writer performs a depth-first traversal of texture and material dependency graphs, writing leaves first. This guarantees that when the reader encounters a reference index, the referenced object has already been constructed.
- **Unknown types**: Unknown shapes fall back to a unit sphere. Unknown materials fall back to matte gray (0.5). Unknown textures fall back to constant zero.
- **Transform conventions**: `Transform` fields use row-major 4×4 storage. `SIMD4x4` fields (used only for grid media) use column-major storage matching `simd_float4x4` memory layout.

## Implementation

The format is implemented in `Sources/mac_pbrt/Core/LoomFormat.swift`:

- `LoomBinaryWriter` / `LoomBinaryReader` — Low-level read/write primitives
- `LoomWriter` — Serializes a `SceneBuilder` + `ParserState` to binary
- `LoomReader` — Deserializes binary back to `SceneBuilder` + `ParserState` + `Camera`
- `writeLoomFile(builder:state:to:)` — Public write API
- `readLoomFile(from:)` — Public read API, returns `(PBRTScene, Camera, resolution)`
