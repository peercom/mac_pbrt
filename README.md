# mac_pbrt

`mac_pbrt` is a Native Swift & Metal implementation of the rendering algorithms described in **[Physically Based Rendering: From Theory To Implementation (4th Edition)](https://pbr-book.org/4ed/contents)**. 

The goal of this project is to create a fully-featured, physically-based path tracer that runs efficiently on Apple Silicon hardware (CPU & GPU) utilizing macOS-native APIs.

---

## 📖 PBRT v4 Implementation Status

The following checklist maps the `mac_pbrt` codebase directly to the chapters in the PBRT v4 book, indicating what has been successfully implemented and what remains to be built.

### 1. Introduction
- [x] 1.1 Literate Programming (Using Swift & Protocol-Oriented Design)
- [x] 1.2 Photorealistic Rendering and the Ray-Tracing Algorithm
- [x] 1.3 pbrt: System Overview
- [x] 1.5 Using and Understanding the Code (Command Line vs App Lifecycle)

### 2. Monte Carlo Integration
- [x] 2.1 Monte Carlo: Basics
- [x] 2.2 Improving Efficiency (Basic Russian Roulette)
- [x] 2.3 Sampling Using the Inversion Method
- [x] 2.4 Transforming between Distributions

### 3. Geometry and Transformations
- [x] 3.1 Coordinate Systems
- [x] 3.3 Vectors (`Vector2f`, `Vector3f`)
- [x] 3.4 Points (`Point2f`, `Point3f`)
- [x] 3.5 Normals (`Normal3f`)
- [x] 3.6 Rays (`Ray`)
- [x] 3.7 Bounding Boxes (`Bounds2f`, `Bounds3f`)
- [x] 3.8 Spherical Geometry
- [x] 3.9 Transformations (`Transform` Matrix4x4)
- [x] 3.10 Applying Transformations
- [x] 3.11 Interactions (`SurfaceInteraction`)

### 4. Radiometry, Spectra, and Color
- [x] 4.1 Radiometry
- [x] 4.3 Surface Reflection (BRDF & BTDF Interfaces)
- [x] 4.4 Light Emission
- [x] 4.5 Representing Spectral Distributions (`Spectrumf` - RGB implementation)
- [ ] 4.5 Representing Spectral Distributions (Full Sampled Spectrum)
- [x] 4.6 Color

### 5. Cameras and Film
- [x] 5.1 Camera Interface
- [x] 5.2 Projective Camera Models
- [x] 5.2.2 Perspective Camera
- [ ] 5.2.1 Orthographic Camera
- [ ] 5.3 Spherical Camera
- [x] 5.4 Film and Imaging (`Film` with Box filter)

### 6. Shapes
- [x] 6.1 Basic Shape Interface (`Shape` protocol)
- [x] 6.2 Spheres
- [x] 6.3 Cylinders
- [x] 6.4 Disks
- [x] 6.5 Triangle Meshes (`Triangle`, `TriangleMesh`)
- [ ] 6.6 Bilinear Patches
- [ ] 6.7 Curves
- [x] 6.8 Managing Rounding Error (EFloat, Ray Epsilon math)

### 7. Primitives and Intersection Acceleration
- [x] 7.1 Primitive Interface and Geometric Primitives (`GeometricPrimitive`)
- [ ] 7.1 Transformed Primitives
- [x] 7.2 Aggregates
- [x] 7.3 Bounding Volume Hierarchies (`BVHAccel`)
- [x] 7.3.2 SAH Split Heuristic

### 8. Sampling and Reconstruction
- [x] 8.1 Sampling Theory
- [x] 8.3 Sampling Interface (`Sampler` protocol)
- [x] 8.4 Independent Sampler (`IndependentSampler`)
- [ ] 8.5 Stratified Sampler
- [x] 8.6 Halton Sampler
- [x] 8.7 Sobol’ Samplers (Basic GPU representation)
- [x] 8.8 Image Reconstruction

### 9. Reflection Models
- [x] 9.1 BSDF Representation
- [x] 9.2 Diffuse Reflection (`LambertianReflection`)
- [x] 9.3 Specular Reflection and Transmission (`SpecularReflection`, `SpecularTransmission`)
- [x] 9.4 Conductor BRDF
- [x] 9.5 Dielectric BSDF
- [x] 9.6 Roughness Using Microfacet Theory (`TrowbridgeReitzDistribution`)
- [x] 9.7 Rough Dielectric BSDF (`MicrofacetTransmission`)
- [ ] 9.8 Measured BSDFs
- [ ] 9.9 Scattering from Hair

### 10. Textures and Materials
- [x] 10.1 Texture Sampling and Antialiasing
- [x] 10.2 Texture Coordinate Generation (2D UV Mapping)
- [x] 10.3 Texture Interface and Basic Texts (`ConstantTexture`, `BilerpTexture`)
- [x] 10.4 Image Texture (`ImageTexture`, `MIPMap`)
- [x] 10.5 Material Interface and Implementations
- [x] 10.5 Matte, Plastic, Metal, Glass, Mirror Materials
- [ ] 10.5 Subsurface Materials

### 11. Volume Scattering
- [ ] 11.1 Volume Scattering Processes
- [ ] 11.2 Transmittance
- [ ] 11.3 Phase Functions
- [ ] 11.4 Media

### 12. Light Sources
- [x] 12.1 Light Interface
- [x] 12.2 Point Lights
- [x] 12.3 Distant Lights (Directional)
- [x] 12.4 Area Lights (`DiffuseAreaLight`)
- [x] 12.5 Infinite Area Lights (Environment Maps / HDR)
- [x] 12.6 Light Sampling

### 13. Light Transport I: Surface Reflection
- [x] 13.1 The Light Transport Equation
- [x] 13.2 Path Tracing
- [x] 13.3 A Simple Path Tracer (`VolPathIntegrator` CPU baseline)
- [x] 13.4 A Better Path Tracer (Multiple Importance Sampling - MIS)

### 14. Light Transport II: Volume Rendering
- [ ] 14.1 The Equation of Transfer
- [ ] 14.2 Volume Scattering Integrators
- [ ] 14.3 Scattering from Layered Materials

### 15. Wavefront Rendering on GPUs
- [x] 15.1 Mapping Path Tracing to the GPU
- [x] 15.2 Implementation Foundations (Metal Compute Shaders)
- [x] 15.3 Path Tracer Implementation (`WavefrontIntegrator`)
- [x] Hardware Ray Tracing (`MTLAccelerationStructure`, `MetalFX`)

### Appendix C: Processing the Scene Description
- [x] C.1 Tokenizing and Parsing (`Lexer`, `.pbrt` directives)
- [x] C.2 Managing the Scene Description (`SceneBuilder`, `GraphicsState`)
- [x] C.3 BasicScene and Final Object Creation
- [x] External PLY Parsing (`PLYParser`)
