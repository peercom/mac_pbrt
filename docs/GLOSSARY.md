# mac_pbrt Glossary

Quick reference for domain-specific abbreviations, variable names, and rendering terms used throughout the codebase.

---

## 1. Renderer Architecture

| Term | Definition |
|------|-----------|
| **PBRT** | Physically Based Rendering Toolkit — the reference book and system this renderer implements (v4). |
| **Wavefront path tracing** | GPU rendering architecture where each path-tracing stage (ray generation, intersection, shading, shadow rays) runs as a separate compute kernel, with queues between stages. See `WavefrontIntegrator.swift`. |
| **volpath** | Volumetric path tracing integrator — extends path tracing with participating media support. The GPU integrator implements this. |
| **NEE** | Next-Event Estimation — at each path vertex, explicitly sample a light source for direct illumination rather than waiting for a path to randomly hit one. Implemented in all `shade_surface_*` kernels in `Kernels.metal`. |
| **MIS** | Multiple Importance Sampling — combines BSDF sampling and light sampling using power-heuristic weights to reduce variance. See `PowerHeuristic()` in `LayeredBxDF.swift` and kernel MIS weight computation. |
| **r_u / r_l** | Spectral MIS resampling weights carried per ray. `r_u` tracks the BSDF-sampling probability product; `r_l` tracks the light-sampling probability product. Stored in `GPU_Ray.prevRU` / `prevRL` and `GPU_ShadowRay.r_u` / `r_l`. |
| **Russian roulette** | Probabilistic path termination: after a minimum depth, terminate paths with probability proportional to inverse throughput. Saves work on low-contribution paths without introducing bias. |
| **Path regularization** | Roughen near-delta BSDFs after the first non-specular bounce to reduce fireflies. Applied in shade kernels when `anyNonSpecularBounces` is true. |
| **throughput** | Cumulative product of BSDF values divided by PDFs along a path. Stored as a `GPU_SampledSpectrum` in `GPU_Ray.throughput`. |
| **maxDepth** | Maximum number of bounces a path can take before forced termination. Passed as a kernel parameter. |
| **spp** | Samples per pixel — total number of camera rays generated per pixel. Set via scene sampler configuration. |

## 2. BxDF / Material Scattering

| Term | Definition |
|------|-----------|
| **BxDF** | Generic bidirectional scattering distribution function — base protocol in `Material.swift` with flags for reflection, transmission, diffuse, specular, glossy. |
| **BSDF** | Bidirectional Scattering Distribution Function — container holding one or more BxDFs in a local shading coordinate frame. Defined in `Material.swift`. |
| **BRDF** | Bidirectional Reflectance Distribution Function — a BxDF that only models reflection (flag `.reflection`). |
| **BTDF** | Bidirectional Transmittance Distribution Function — a BxDF that only models transmission (flag `.transmission`). E.g. `SpecularTransmission` in `AdvancedMaterials.swift`. |
| **kd** | Diffuse reflectivity texture. `MatteMaterial.kd` in `Material.swift`, `GPU_Material.albedo` on GPU. |
| **ks** | Specular reflectivity texture. `PlasticMaterial.ks` in `Material.swift`. |
| **kr** | Specular/mirror reflectance tint. Used by `MirrorMaterial.kr` and `GlassMaterial.kr`. |
| **kt** | Transmittance tint. `GlassMaterial.kt` in `AdvancedMaterials.swift`. |
| **eta** | Index of refraction (real part of complex IOR for conductors). `MetalMaterial.eta`, `CoatedConductorMaterial.conductorEta`. For dielectrics, a scalar `Texture<Float>`. |
| **k** | Extinction coefficient — imaginary part of the complex IOR for conductors. `MetalMaterial.k`, `GPU_Material.k`. |
| **IOR** | Index of Refraction — ratio of light speed in vacuum to speed in the medium. |
| **sigma** | Roughness parameter for Oren-Nayar diffuse model (in degrees). `MatteMaterial.sigma`. |
| **roughness** | Surface micro-roughness controlling glossy highlight width. Stored as `GPU_Material.roughness` (float2: u, v). |
| **alphax / alphay** | Microfacet roughness parameters after `roughnessToAlpha` mapping. The squared roughness values used by GGX/Trowbridge-Reitz NDF. |
| **uRoughness / vRoughness** | Per-axis roughness textures for anisotropic materials. `MetalMaterial.uRoughness`, `MetalMaterial.vRoughness`. |
| **remapRoughness** | Boolean flag — when true, applies `roughnessToAlpha` conversion (roughness² mapping) before use in microfacet models. |
| **albedo** | Reflectance color or scattering albedo. `GPU_Material.albedo` (float3), also medium scattering albedo in `CoatedDiffuseMaterial.albedo`. |
| **reflectance** | Bottom-layer Lambertian color in `CoatedDiffuseMaterial.reflectance`. |
| **thickness** | Optical thickness of a coating layer in `CoatedDiffuseMaterial` and `LayeredBxDF`. Controls how much light is absorbed/scattered traversing the layer. |
| **betaM** | Longitudinal (M-lobe) roughness for hair fiber scattering. `HairMaterial.betaM`, `GPU_Material.betaM`. |
| **betaN** | Azimuthal (N-lobe) roughness for hair. `HairMaterial.betaN`, `GPU_Material.betaN`. |
| **eumelanin** | Brown/black melanin pigment concentration in hair. `HairMaterial.eumelanin`. Converted to `sigmaA` via `sigmaAFromConcentration`. |
| **pheomelanin** | Red/yellow melanin pigment concentration in hair. `HairMaterial.pheomelanin`. |
| **sigmaA** | Absorption cross-section of hair fiber. `HairMaterial.sigmaA`, `GPU_Material.sigmaA`. |
| **LayeredBxDF** | Multi-layer BSDF evaluator — stochastically traces sub-paths between a dielectric top layer and a diffuse/conductor bottom layer. Defined in `LayeredBxDF.swift`, used by CoatedDiffuse and CoatedConductor materials. |

## 3. Fresnel / Microfacet

| Term | Definition |
|------|-----------|
| **Fresnel** | Fraction of light reflected vs transmitted at a surface boundary. Depends on angle and IOR. Functions: `fresnel_dielectric`, `fresnel_conductor` in `Kernels.metal`. |
| **GGX** | Ground Glass X — common microfacet normal distribution; same as Trowbridge-Reitz. |
| **Trowbridge-Reitz** | Microfacet normal distribution function (NDF) for rough surfaces. `trowbridge_reitz_D()` in `Kernels.metal`. |
| **NDF** | Normal Distribution Function — statistical distribution of microfacet orientations on a rough surface. |
| **G / G1** | Geometric attenuation / masking-shadowing function for microfacets. Accounts for self-occlusion among micro-surfaces. |
| **Lambda** | Smith's Lambda function — auxiliary function used to compute G1 masking for Trowbridge-Reitz. |
| **wh** | Half-vector (microsurface normal) — bisector of wo and wi. Used in microfacet BRDF evaluation and sampling. |
| **wo** | Outgoing direction (toward camera) in local shading coordinates. |
| **wi** | Incoming direction (toward light) in local shading coordinates. |
| **roughnessToAlpha** | Mapping from artist-friendly roughness (0–1) to microfacet alpha parameter. Typically `roughness²`. |

## 4. Spectral Rendering

| Term | Definition |
|------|-----------|
| **Spectrumf** | Typealias for `SampledSpectrum<Float>` — a 4-wavelength spectral value. Defined in `Spectrum.swift`. |
| **SampledSpectrum** | Four-wavelength spectral type (`nSpectralSamples = 4`). Each ray carries a packet of 4 wavelengths sampled from the visible range. |
| **lambda** | Wavelength in nanometers. `GPU_SampledWavelengths.lambda` is a `simd_float4` of 4 hero wavelengths. |
| **CIE** | Commission Internationale de l'Eclairage — standards body. CIE 1931 XYZ color matching functions (`CIE_X`, `CIE_Y`, `CIE_Z` in `Color.swift`, 471 samples, 360–830 nm). |
| **XYZ** | CIE 1931 XYZ perceptual color space used as intermediate between spectral and RGB. |
| **D65** | CIE Standard Illuminant D65 — daylight reference white point (~6500K CCT). SPD stored as `CIE_Illum_D6500` in `CIETables.metalh`. Photometric integral = 106.856895 (used for light normalization). |
| **sRGB** | Standard RGB color space; default output space. |
| **DCI-P3** | Wide-gamut cinema color space. Supported output via `outputColorSpaceName`. |
| **Rec2020** | ITU-R BT.2020 ultra-wide gamut color space. Supported output. |
| **ACES** | Academy Color Encoding System (ACES 2065-1). Supported output. |
| **SPD** | Spectral Power Distribution — power of a light source as a function of wavelength. Loaded via `loadSPDSpectrum(from:)`. |
| **RGB2Spec** | Algorithm converting RGB colors to smooth spectral curves via sigmoid polynomials. Precomputed 3D lookup table `RGBToSpectrumTable` (64³×3 coefficients) in `RGBSigmoidPolynomial.swift`, uploaded as `rgb2specDataBuffer`. |
| **RGBSigmoidPolynomial** | Continuous spectrum representation: `sigmoid(c0·λ² + c1·λ + c2)`. Three coefficients per color. Defined in `RGBSigmoidPolynomial.swift`. |
| **imagingRatio** | PBRT PixelSensor scaling: `exposure × iso / 100.0`. Normalizes absolute radiometric values to displayable range. Set in `WavefrontIntegrator.swift`. |
| **white balance** | Color temperature adaptation. `FilmSensorSettings.whiteBalance` in Kelvin (0 = auto D65). |
| **CCT** | Correlated Color Temperature — temperature (Kelvin) of the nearest Planckian radiator matching a given chromaticity. |

## 5. Lights

| Term | Definition |
|------|-----------|
| **pLight** | Light position in world space. `PointLight.pLight`, `SpotLight.pLight`. |
| **wLight** | Light direction vector. `DistantLight.wLight` (incoming direction), `SpotLight.wLight` (spot axis). |
| **I** | Radiant intensity (power per steradian). `SpotLight.I`. |
| **L / l** | Radiance. `DistantLight.l`. |
| **Le / Lemit** | Emitted radiance from a surface. `DiffuseAreaLight.Lemit`. |
| **phi / flux** | Total emitted power. `GPU_Light.phi`, `LightBVHNode.flux`. Used for importance-based light selection. |
| **cosTotalWidth** | Cosine of spotlight total cone half-angle (hard cutoff). `SpotLight.cosTotalWidth`, `GPU_Light.coneAngles.x`. |
| **cosFalloffStart** | Cosine of spotlight inner cone angle where falloff begins. `SpotLight.cosFalloffStart`, `GPU_Light.coneAngles.y`. |
| **cosTheta_o** | Cosine of emission cone half-angle for BVH light bounds. `GPU_Light.cosTheta_o`, `DirectionCone.cosTheta`. |
| **cosTheta_e** | Cosine of emission falloff angle. `GPU_Light.cosTheta_e`, `DirectionCone.cosThetaW`. |
| **PMF** | Probability Mass Function — discrete probability for selecting each light. Stored in `lightPMFBuffer`. |
| **CDF** | Cumulative Distribution Function — running sum of PMF for O(log n) sampling. `lightCDFBuffer`, `emissiveTriangleCDFBuffer`, `envMapMarginalCDF`, `envMapConditionalCDF`. |
| **LightBVH** | Bounding Volume Hierarchy over lights for importance-sampled light selection. Built in `LightBVH.swift`, flattened to `GPU_LightBVHNode` array. Uses flux + emission-cone clustering. |
| **envMap** | Environment map — HDR image representing infinite-distance illumination (ImageInfiniteLight). Importance-sampled via 2D marginal/conditional CDFs. |
| **twoSided** | `DiffuseAreaLight.twoSided` / `GPU_Light.twoSided` — emit from both sides of the surface. |

## 6. Camera / Film

| Term | Definition |
|------|-----------|
| **perspective** | Perspective projection camera (`GPU_Camera.type = 0`). Defined in `PerspectiveCamera.swift`. |
| **orthographic** | Parallel projection camera (`GPU_Camera.type = 1`). |
| **spherical** | PBRT v4 spherical camera. `mapping "equalarea"` uses `GPU_Camera.type = 3`; `mapping "equirectangular"` uses `GPU_Camera.type = 2`. |
| **DoF** | Depth of Field — defocus blur from finite aperture. Controlled by `lensRadius` and `focalDistance`. |
| **lensRadius** | Aperture radius; 0 = pinhole (no DoF). `GPU_Camera.lensRadius`. |
| **focalDistance** | Distance to the focal plane (sharp focus). `GPU_Camera.focalDistance`. |
| **shutterOpen / shutterClose** | Shutter time interval for motion blur. `Camera.shutterOpen`, `Camera.shutterClose`. |
| **fov** | Horizontal field of view in degrees. `PerspectiveCamera.fov`. |
| **rasterToCamera** | Transform from pixel (raster) coordinates to camera-space ray directions. `GPU_Camera.rasterToCamera`. |
| **cameraToWorld** | Transform placing the camera in world space. `GPU_Camera.cameraToWorld`. |
| **pFilm** | Sample position on the film plane. `CameraSample.pFilm`. |
| **pLens** | Sample position on the lens aperture (for DoF). `CameraSample.pLens`. |
| **HDR** | High Dynamic Range — linear floating-point film output. `Film.makeHDRImage()`. |
| **LDR** | Low Dynamic Range — tone-mapped 8-bit output. `Film.makeImage(exposure:)`. |
| **tone mapping** | Mapping HDR radiance values to displayable LDR range. |
| **exposure** | Film exposure time (seconds). Part of `imagingRatio` calculation. |
| **ISO** | Film speed / sensitivity. `FilmSensorSettings.iso`. |
| **OETF** | Opto-Electronic Transfer Function — gamma curve (e.g. sRGB gamma) applied when converting linear to display values. |

## 7. Samplers

| Term | Definition |
|------|-----------|
| **Halton** | Low-discrepancy quasi-random sequence using radical-inverse functions in prime bases. `HaltonSampler.swift` handles scene declarations and render overrides. |
| **Sobol** | Sobol' quasi-random digital-net sequence. `SobolSampler` handles `Sampler "sobol"` declarations with per-pixel scrambling. |
| **paddedsobol** | PBRT Sobol-family sampler. `PaddedSobolSampler` preserves scene declarations and render overrides with Sobol-backed sample generation. |
| **zsobol** | PBRT default sampler family using Morton/Z-order pixel indexing. `ZSobolSampler` is the default when no `Sampler` directive is present. |
| **pmj02bn** | Progressive multi-jittered blue-noise sampler. `PMJ02BNSampler` handles scene declarations and render overrides with deterministic PMJ-style strata. |
| **stratified** | Stratified (jittered grid) sampler. `StratifiedSampler` supports `xsamples`, `ysamples`, optional jitter, and render overrides. |
| **low-discrepancy** | Sequences that fill the sample space more uniformly than pure random. Halton and Sobol are examples. |
| **radical inverse** | Core operation for Halton sequences: reverses the digits of an integer in a given base to produce a [0,1) value. `RadicalInverse(baseIndex:a:)` in `HaltonSampler.swift`. |
| **PCG32** | Permuted Congruential Generator — fast 32-bit RNG used on GPU. `struct RNG { state, inc }`, `pcg32_random_r()`, `init_rng()` in `Kernels.metal`. |
| **RNG** | Random Number Generator. GPU-side PCG-32 state struct in `Kernels.metal`. |

## 8. BVH / Acceleration

| Term | Definition |
|------|-----------|
| **BVH** | Bounding Volume Hierarchy — spatial acceleration structure for ray-geometry intersection. `BVHAccel` in `BVHAccel.swift`. |
| **SAH** | Surface Area Heuristic — cost model for choosing BVH split planes. Current implementation uses equal-counts splitting. |
| **barycentrics** | Barycentric coordinates of a ray-triangle hit (u, v). `GPU_Intersection.barycentrics`. Used to interpolate vertex attributes. |
| **Metal acceleration structure** | Apple's hardware-accelerated ray-tracing structure (`MTLAccelerationStructure`). Built from triangle geometry and used by `intersect_rays_queued` via Metal ray-tracing API. |
| **LinearBVHNode** | Cache-friendly flattened BVH node: `bounds`, `primitivesOffset`, `nPrimitives`, `axis`. In `BVHAccel.swift`. |

## 9. Media / Volumes

| Term | Definition |
|------|-----------|
| **sigma_a** | Absorption coefficient — rate at which light is absorbed per unit distance. `HomogeneousMedium.sigma_a`, `GPU_Medium.sigma_a`. |
| **sigma_s** | Scattering coefficient — rate at which light is scattered per unit distance. `HomogeneousMedium.sigma_s`, `GPU_Medium.sigma_s`. |
| **sigma_t** | Total extinction coefficient = sigma_a + sigma_s. Determines how quickly light is attenuated in a medium. |
| **g** | Henyey-Greenstein asymmetry parameter (−1 to +1). 0 = isotropic, positive = forward scattering, negative = backward. `HomogeneousMedium.g`, `GPU_Medium.g`. |
| **Henyey-Greenstein** | Phase function modeling angular distribution of scattered light. `hg_p()` (evaluate) and `hg_sample_p()` (sample) in `Kernels.metal`. |
| **phase function** | Probability distribution for scattering direction in a participating medium. Henyey-Greenstein is the implementation used. |
| **delta tracking** | Stochastic method for sampling free-flight distances in heterogeneous media using a majorant (upper bound) on extinction. Implemented in `process_medium_rays_queued`. |
| **null collision** | Virtual interaction in delta tracking — when the sampled extinction exceeds the local value, treat as a "null" event and continue. Ensures unbiased sampling despite using a majorant. |
| **ratio tracking** | Unbiased transmittance estimator: accumulates `(1 - sigma_t_local/majorant)` at each null collision. `Tr_ratio` in `Kernels.metal`. |
| **majorant** | Upper bound on extinction coefficient across a medium region. PBRT treats it as a sampled spectrum; the Metal medium queue uses lane 0 for free-flight sampling and carries per-wavelength ratio terms. `GPU_Medium.maxDensity` stores the density side of the bound for scalar grids/clouds. |
| **DenselySampledSpectrum** | PBRT spectral storage for media and other spectra over integer wavelengths 360...830 nm. GPU medium spectral coefficients are packed into matching dense tables and sampled after rounding each active wavelength. |
| **transmittance** | Fraction of light surviving passage through a medium segment. Estimated via ratio tracking or Beer-Lambert. |
| **Beer-Lambert** | Exponential attenuation law: `T = exp(-sigma_t × distance)`. Exact for homogeneous media. Used in `LayeredBxDF.Tr()`. |
| **free flight** | Distance a photon travels before its next interaction in a medium. Sampled exponentially from the majorant. |
| **HomogeneousMedium** | Uniform-density participating medium. `Medium.swift`. GPU type 0. |
| **GridMedium** | Heterogeneous voxel-grid medium with per-voxel density. `Medium.swift`. GPU type 1. Density stored as 3D Metal texture. |
| **NanoVDB** | Sparse volumetric data format from OpenVDB. Not yet implemented; `GridMedium` uses dense grids. |
| **p_real** | Real collision probability at a sample point: `sigma_t_local / majorant`. Used in delta tracking accept/reject. |
| **albedo_local** | Local single-scattering albedo = `sigma_s_local / sigma_t_local`. Determines scatter vs absorb at a collision. |

## 10. Textures

| Term | Definition |
|------|-----------|
| **MIPMap** | Multi-resolution image pyramid for texture filtering. `MIPMap.swift`. Supports bilinear, trilinear, and anisotropic filtering. |
| **ImageTexture** | File-backed texture using a MIPMap. `Texture.swift`. GPU textures are uploaded to a Metal texture array (768 MB cache). |
| **wrap mode** | Texture edge behavior: `.repeatMode`, `.black`, `.clamp`. `ImageWrapMode` in `MIPMap.swift`. |
| **su / sv / du / dv** | UV texture mapping parameters: scale (su, sv) and offset (du, dv). `UVMapping2D` in `Texture.swift`. |
| **checkerboard** | Procedural alternating-cell texture. `CheckerboardTexture` handles 2D UV mapping; `Checkerboard3DTexture` handles PBRT `integer dimension [3]` declarations. |
| **directionmix** | Procedural texture that interpolates between two child textures using `abs(dot(surfaceNormal, dir))`. `DirectionMixTexture` in `Texture.swift`. |
| **dots** | 2D procedural polka-dot texture with noise-gated dot cells and jittered dot centers. `DotsTexture` in `Texture.swift`. |
| **windy** | Float-only 3D procedural texture using PBRT's FBm wind-strength and wave-height product. `WindyTexture` in `Texture.swift`. |
| **marble** | Spectrum-only 3D procedural texture using PBRT's scaled FBm/sine marble spline. `MarbleTexture` in `Texture.swift`. |
| **bilinear** | 2×2 weighted average interpolation between texels. |
| **trilinear** | Bilinear interpolation on two adjacent MIP levels, then linearly blended by level. |
| **anisotropic** | Texture filtering that accounts for elongated pixel footprints (non-square projected texels). |

## 11. Geometry / Shapes

| Term | Definition |
|------|-----------|
| **PLY** | Polygon File Format — common mesh file format. Parsed in `SceneBuilder`. |
| **bilinearmesh** | Bilinear patch mesh — tessellated to triangles during scene building. |
| **tessellation** | Subdividing curved/patch geometry such as curves, bilinear patches, loop subdivision, NURBS, and legacy quadrics into triangle meshes for GPU ray tracing. |
| **bump map** | Height-map texture used to perturb surface normals for apparent detail without changing geometry. `GPU_Material.bumpTexIndex`, `bumpScale`. Applied in Metal material shade queues and GPU SPPM visible-point/photon passes via finite-difference normal perturbation. |
| **normal map** | Tangent-space RGB texture used to perturb the shading normal directly. PBRT `normalmap` material parameters upload to `GPU_Material.normalTexIndex` and are applied before height-map bump mapping in Metal material shade queues and GPU SPPM visible-point/photon passes. |
| **cropwindow** | PBRT film parameter with normalized `[xMin xMax yMin yMax]` bounds. The app stores cropped output while offsetting CPU/GPU camera samples into the full camera raster. |
| **diagonal** | PBRT film parameter for the physical film diagonal, in millimeters. Parsed into `FilmSettings.diagonal` and passed to runtime `Film` construction. |
| **screenwindow** | PBRT projective-camera parameter `[xMin xMax yMin yMax]` that maps raster coordinates to screen space before camera projection. Perspective and orthographic cameras parse it; omitted values use PBRT's aspect-ratio default. |
| **CoordinateSystem / CoordSysTransform** | PBRT directives for saving and restoring named transforms. The parser stores user-defined coordinate systems plus built-in `world` and `camera` transforms. |
| **ActiveTransform** | PBRT directive selecting whether following transform operations edit the start-time transform, end-time transform, or both. Parser state tracks both; current static render paths use the start-time transform. |
| **medium queue** | GPU wavefront stage that processes rays traveling through participating media before surface or escaped-ray shading. It samples transmittance/scatter events, updates throughput, emits phase-scattered continuation rays, accumulates sampled `Le`/`Lescale` medium emission for homogeneous, uniform-grid, and RGB-grid media, supports uniform-grid temperature blackbody emission, binds up to eight 3D medium-grid textures, carries finite homogeneous transmittance into queued surface shadow accumulation, and uses dense PBRT-style spectral coefficient tables for raw medium spectra. |
| **rgbgrid** | PBRT medium with RGB-valued sigma grids. GPU wavefront and SPPM paths support `sigma_a`/`sigma_s` grids via 3D RGB textures plus `Le`/`Lescale` emission data. Emission is accumulated at sampled real medium events; exact PBRT absorption/null-event estimator parity remains open. |
| **displacement** | Actual geometric deformation by a texture. `Material.displacement` — not yet implemented on GPU. |
| **NURBS** | Non-Uniform Rational B-Splines — tessellated to triangle meshes at scene build time, including PBRT `point4 Pw` homogeneous control points. |
| **phiMax** | Maximum azimuthal sweep angle for revolution surfaces (sphere, cylinder, disk, cone, etc.). `GPU_AnalyticShape.phiMax`. |
| **zMin / zMax** | Axial extent clipping for revolution surfaces. `GPU_AnalyticShape.zMin`, `zMax`. |
| **dpdu / dpdv** | Partial derivatives of surface position with respect to UV parameters. Used for shading frame construction and bump mapping. |
| **ns** | Shading normal — potentially perturbed by bump mapping or interpolated vertex normals. |
| **ng** | Geometric normal — true flat normal of the surface. |

## 12. Filters

| Term | Definition |
|------|-----------|
| **Gaussian** | `GaussianFilter` — bell-curve reconstruction filter. Parameter `alpha` controls falloff. `Filter.swift`. |
| **Triangle** | `TriangleFilter` — linear tent function. `Filter.swift`. |
| **Box** | `BoxFilter` — constant weight within the filter radius. `Filter.swift`. |
| **Mitchell (B, C)** | `MitchellFilter` — Mitchell-Netravali bicubic filter parameterized by `B` and `C`. Classic choice: B=1/3, C=1/3. |
| **Lanczos (tau)** | `LanczosSincFilter` — windowed sinc filter. `tau` = number of sinc lobes. |
| **radius** | Filter support extent in pixels. `GPU_FilterConfig.radiusX`, `radiusY`. |

## 13. Scene Formats

| Term | Definition |
|------|-----------|
| **LOOM** | Binary scene file format custom to this renderer. Magic `0x4D4F4F4C` ("LOOM"), version 1. Sections for camera, sampler, filter, media, textures, materials, lights, instances, primitives. See `LoomFormat.swift` and `docs/LOOM_FORMAT.md`. |
| **PBRT scene file** | Text-based scene description format from PBRT v4. Parsed by `Parser.swift` / `SceneBuilder.swift`. |
| **GLB / GLTF** | GL Transmission Format — 3D model format. Not natively supported; mentioned for context. |

## 14. GPU Wavefront Kernels

| Term | Definition |
|------|-----------|
| **generate_rays** | Kernel that creates primary camera rays for each pixel sample. `generateRaysPipeline`. |
| **intersect_rays_queued** | Kernel that traces rays against Metal acceleration structures. `intersectRaysPipeline`. |
| **shade_surface_matte** | Shade kernel for Matte/Lambertian materials (GPU type 0). |
| **shade_surface_mirror** | Shade kernel for Mirror materials (GPU type 1). |
| **shade_surface_glass** | Shade kernel for Glass/Dielectric/ThinDielectric (GPU types 2, 5). |
| **shade_surface_metal** | Shade kernel for Metal/CoatedConductor (GPU types 3, 8). |
| **shade_surface_plastic_coated** | Shade kernel for Plastic/CoatedDiffuse (GPU types 4, 7). |
| **shade_surface_hair** | Shade kernel for Hair material (GPU type 6). |
| **handle_escaped_rays_queued** | Process rays that miss all geometry — add environment light contribution. |
| **handle_emissive_hits_queued** | Process rays hitting emissive surfaces — add area light emission with MIS weight. |
| **compact_active_rays** | Remove terminated rays from the active queue. |
| **compact_surface_hits** | Sort surface hits by material type for coherent shading dispatch. |
| **compact_medium_rays** | Compact rays currently inside a participating medium. |
| **process_medium_rays_queued** | Delta tracking, scattering/absorption, and volumetric NEE inside media. |
| **trace_shadow_rays_queued** | Test shadow ray visibility against acceleration structures, including triangle alpha-cutout texture checks and analytic-shape candidate tests for queued direct-light shadows. |
| **accumulate_shadow_contributions_queued** | Add unblocked shadow ray lighting contributions to the film. |
| **GPU_Ray** | Per-ray state struct: origin, direction, throughput, wavelengths, medium index, MIS weights, flags. `ShaderTypes.h` / `GPUTypes.swift`. |
| **GPU_Material** | Packed material descriptor: type, albedo, roughness, eta, k, emission, bump/alpha texture indices. |
| **GPU_Light** | Packed light descriptor: type, position, direction, color, cone angles, flux, emission bounds. |
| **GPU_Medium** | Packed medium descriptor: type (0=homogeneous, 1=grid, 2=rgbgrid), sigma_a, sigma_s, g, maxDensity, density/sigma/emission texture indices, constant emission fields, temperature controls, and world-to-medium transform. |
| **GPU_Intersection** | Ray hit record: position, normal, UVs, barycentrics, distance, material/primitive index. |
| **GPU_SampledWavelengths** | Four hero wavelengths (`lambda`) and their PDFs (`pdf`). Carried per ray. |
| **GPU_SampledSpectrum** | Four spectral values (`values`) aligned to the ray's wavelength packet. |

## 15. Radiometric / Photometric

| Term | Definition |
|------|-----------|
| **radiance** | Power per unit area per unit solid angle (W/m²/sr). The fundamental quantity computed by path tracing — what `Li` represents. |
| **irradiance** | Incident power per unit area (W/m²). Integral of radiance over the hemisphere. |
| **luminance** | Perceptually-weighted brightness (cd/m²). The Y component of CIE XYZ. |
| **flux** | Total radiated power (W or lm). `GPU_Light.phi`, `LightBVHNode.flux`. |
| **Li** | Incident radiance at a point — the quantity returned by integrator `Li()` methods. |
| **Le** | Emitted radiance from a surface. `DiffuseAreaLight.Lemit`. |
| **sampleLi** | Method on lights that samples incident radiance and returns a direction + PDF. `Light.sampleLi(si:u:)`. |
