import Metal
import MetalKit
import MetalPerformanceShaders
import Foundation
import Darwin
import simd

extension WavefrontIntegrator {
    func recordTextureUploadIssue(_ issue: TextureUploadIssue) {
        textureUploadIssues.append(issue)
        diagnostics.log("[Texture] \(issue.errorDescription ?? "Texture upload issue.")")
    }

    /// pbrt-v4 PixelSensor: the sensor white is `SpectrumToXYZ(Spectra::D(T)).xy()`,
    /// the chromaticity of the D(T) spectrum itself (a blackbody below 4000 K).
    static func daylightWhitePointXY(temperature: Float) -> simd_float2 {
        if let cie = SampledSpectrum<Float>.cieTables, cie.x.count >= 471 {
            let spectrum = daylightSpectrumSamples(temperature: temperature)
            var X: Double = 0, Y: Double = 0, Z: Double = 0
            for i in 0..<471 {
                let v = Double(spectrum[i])
                X += v * Double(cie.x[i]); Y += v * Double(cie.y[i]); Z += v * Double(cie.z[i])
            }
            let sum = X + Y + Z
            if sum > 0, sum.isFinite {
                return simd_float2(Float(X / sum), Float(Y / sum))
            }
        }
        let t = max(4000.0, temperature * (1.4388 / 1.4380))
        let x: Float
        if t <= 7000.0 {
            x = Float((-4.6070e9 / pow(Double(t), 3.0)) +
                      (2.9678e6 / pow(Double(t), 2.0)) +
                      (0.09911e3 / Double(t)) +
                      0.244063)
        } else {
            x = Float((-2.0064e9 / pow(Double(t), 3.0)) +
                      (1.9018e6 / pow(Double(t), 2.0)) +
                      (0.24748e3 / Double(t)) +
                      0.237040)
        }
        let y = (-3.0 * x * x) + (2.87 * x) - 0.275
        return simd_float2(x, y)
    }

    static func daylightSpectrumSamples(temperature: Float) -> [Float] {
        let cieS0: [Float] = [
            0.040000,3.020000,6.000000,17.800000,29.600000,42.450000,55.300000,
            56.300000,57.300000,59.550000,61.800000,61.650000,61.500000,65.150000,
            68.800000,66.100000,63.400000,64.600000,65.800000,80.300000,94.800000,
            99.800000,104.800000,105.350000,105.900000,101.350000,96.800000,105.350000,
            113.900000,119.750000,125.600000,125.550000,125.500000,123.400000,121.300000,
            121.300000,121.300000,117.400000,113.500000,113.300000,113.100000,111.950000,
            110.800000,108.650000,106.500000,107.650000,108.800000,107.050000,105.300000,
            104.850000,104.400000,102.200000,100.000000,98.000000,96.000000,95.550000,
            95.100000,92.100000,89.100000,89.800000,90.500000,90.400000,90.300000,
            89.350000,88.400000,86.200000,84.000000,84.550000,85.100000,83.500000,
            81.900000,82.250000,82.600000,83.750000,84.900000,83.100000,81.300000,
            76.600000,71.900000,73.100000,74.300000,75.350000,76.400000,69.850000,
            63.300000,67.500000,71.700000,74.350000,77.000000,71.100000,65.200000,
            56.450000,47.700000,58.150000,68.600000,66.800000,65.000000,65.500000,
            66.000000,63.500000,61.000000,57.150000,53.300000,56.100000,58.900000,
            60.400000,61.900000
        ]
        let cieS1: [Float] = [
            0.020000,2.260000,4.500000,13.450000,22.400000,32.200000,42.000000,
            41.300000,40.600000,41.100000,41.600000,39.800000,38.000000,40.200000,
            42.400000,40.450000,38.500000,36.750000,35.000000,39.200000,43.400000,
            44.850000,46.300000,45.100000,43.900000,40.500000,37.100000,36.900000,
            36.700000,36.300000,35.900000,34.250000,32.600000,30.250000,27.900000,
            26.100000,24.300000,22.200000,20.100000,18.150000,16.200000,14.700000,
            13.200000,10.900000,8.600000,7.350000,6.100000,5.150000,4.200000,
            3.050000,1.900000,0.950000,-0.000000,-0.800000,-1.600000,-2.550000,
            -3.500000,-3.500000,-3.500000,-4.650000,-5.800000,-6.500000,-7.200000,
            -7.900000,-8.600000,-9.050000,-9.500000,-10.200000,-10.900000,-10.800000,
            -10.700000,-11.350000,-12.000000,-13.000000,-14.000000,-13.800000,-13.600000,
            -12.800000,-12.000000,-12.650000,-13.300000,-13.100000,-12.900000,-11.750000,
            -10.600000,-11.100000,-11.600000,-11.900000,-12.200000,-11.200000,-10.200000,
            -9.000000,-7.800000,-9.500000,-11.200000,-10.800000,-10.400000,-10.500000,
            -10.600000,-10.150000,-9.700000,-9.000000,-8.300000,-8.800000,-9.300000,
            -9.550000,-9.800000
        ]
        let cieS2: [Float] = [
            0.000000,1.000000,2.000000,3.000000,4.000000,6.250000,8.500000,
            8.150000,7.800000,7.250000,6.700000,6.000000,5.300000,5.700000,
            6.100000,4.550000,3.000000,2.100000,1.200000,0.050000,-1.100000,
            -0.800000,-0.500000,-0.600000,-0.700000,-0.950000,-1.200000,-1.900000,
            -2.600000,-2.750000,-2.900000,-2.850000,-2.800000,-2.700000,-2.600000,
            -2.600000,-2.600000,-2.200000,-1.800000,-1.650000,-1.500000,-1.400000,
            -1.300000,-1.250000,-1.200000,-1.100000,-1.000000,-0.750000,-0.500000,
            -0.400000,-0.300000,-0.150000,0.000000,0.100000,0.200000,0.350000,
            0.500000,1.300000,2.100000,2.650000,3.200000,3.650000,4.100000,
            4.400000,4.700000,4.900000,5.100000,5.900000,6.700000,7.000000,
            7.300000,7.950000,8.600000,9.200000,9.800000,10.000000,10.200000,
            9.250000,8.300000,8.950000,9.600000,9.050000,8.500000,7.750000,
            7.000000,7.300000,7.600000,7.800000,8.000000,7.350000,6.700000,
            5.950000,5.200000,6.300000,7.400000,7.100000,6.800000,6.900000,
            7.000000,6.700000,6.400000,5.950000,5.500000,5.800000,6.100000,
            6.300000,6.500000
        ]

        let cct = temperature * (1.4388 / 1.4380)
        if cct < 4000.0 {
            // pbrt-v4 Spectra::D: the CIE D series is ill-defined below 4000 K, so a
            // blackbody at the correlated colour temperature stands in (peak normalised).
            let c1 = 3.741771852e-16, c2 = 1.438776877e-2
            let T = Double(max(cct, 1.0))
            func planck(_ lambdaNm: Double) -> Double {
                let l = lambdaNm * 1e-9
                return c1 / (pow(l, 5.0) * (exp(c2 / (l * T)) - 1.0))
            }
            let peak = planck(2.8977721e6 / T)
            return (0..<471).map { Float(planck(Double(360 + $0)) / peak) }
        }
        let x: Float
        if cct <= 7000.0 {
            x = Float((-4.6070e9 / pow(Double(cct), 3.0)) +
                      (2.9678e6 / pow(Double(cct), 2.0)) +
                      (0.09911e3 / Double(cct)) +
                      0.244063)
        } else {
            x = Float((-2.0064e9 / pow(Double(cct), 3.0)) +
                      (1.9018e6 / pow(Double(cct), 2.0)) +
                      (0.24748e3 / Double(cct)) +
                      0.237040)
        }
        let y = (-3.0 * x * x) + (2.87 * x) - 0.275
        let m = 0.0241 + 0.2562 * x - 0.7341 * y
        let m1 = (-1.3515 - 1.7703 * x + 5.9114 * y) / m
        let m2 = (0.0300 - 31.4424 * x + 30.0717 * y) / m

        var samples = [Float](repeating: 0, count: 471)
        for i in 0..<471 {
            let lambda = Float(360 + i)
            let f = (lambda - 300.0) / 5.0
            let i0 = max(0, min(Int(floor(f)), 105))
            let i1 = min(i0 + 1, 106)
            let t = f - Float(i0)
            let v0 = (cieS0[i0] + cieS1[i0] * m1 + cieS2[i0] * m2) * 0.01
            let v1 = (cieS0[i1] + cieS1[i1] * m1 + cieS2[i1] * m2) * 0.01
            samples[i] = v0 + t * (v1 - v0)
        }
        return samples
    }

    static func xyToXYZ(_ xy: simd_float2) -> simd_float3 {
        let y = max(1e-6 as Float, xy.y)
        return simd_float3(xy.x / y, 1.0, (1.0 - xy.x - xy.y) / y)
    }

    static func whiteBalanceMatrix(sourceWhiteXY: simd_float2,
                                           targetWhiteXY: simd_float2) -> simd_float3x3 {
        let bradford = simd_float3x3(rows: [
            simd_float3(0.8951, 0.2664, -0.1614),
            simd_float3(-0.7502, 1.7135, 0.0367),
            simd_float3(0.0389, -0.0685, 1.0296)
        ])
        let invBradford = bradford.inverse
        let sourceXYZ = xyToXYZ(sourceWhiteXY)
        let targetXYZ = xyToXYZ(targetWhiteXY)
        let sourceCone = bradford * sourceXYZ
        let targetCone = bradford * targetXYZ
        let scale = simd_float3(targetCone.x / max(1e-6 as Float, sourceCone.x),
                                targetCone.y / max(1e-6 as Float, sourceCone.y),
                                targetCone.z / max(1e-6 as Float, sourceCone.z))
        let diag = simd_float3x3(diagonal: scale)
        return invBradford * diag * bradford
    }

    static func outputColorSpaceRGBFromXYZ(named nameIn: String) -> (matrix: simd_float3x3, white: simd_float2, canonicalName: String) {
        RGBColorSpaceConversion.rgbFromXYZMatrix(named: nameIn)
    }

    static func loadRGB2SpecBuffer(device: MTLDevice,
                                    cameraExposureTime: Float?,
                                    sensorSettings: FilmSensorSettings,
                                    writeDiagnostics: Bool = true) -> MTLBuffer? {
        let diagnostics = DiagnosticsLogger()
        let sensorCurveCount = 471 // 360...830 inclusive
        let sensorParamCount = 16 + 3 * sensorCurveCount

        let sensorName = sensorSettings.sensorName.lowercased()
        var whiteBalance = sensorSettings.whiteBalance
        // PBRT-v4 PixelSensor::Create leaves the default cie1931 sensor un-white-balanced
        // unless "whitebalance" is explicitly provided. Named camera sensors default to D65.
        if sensorName != "cie1931" && whiteBalance == 0 {
            whiteBalance = 6500.0
        }
        let isoFromScene = sensorSettings.iso > 0 ? sensorSettings.iso : 100.0
        let (baseRGBFromXYZ, outputWhite, outputColorSpaceName) =
            outputColorSpaceRGBFromXYZ(named: sensorSettings.outputColorSpaceName)
        if outputColorSpaceName != sensorSettings.outputColorSpaceName.lowercased() &&
           sensorSettings.outputColorSpaceName.lowercased() != "srgb" {
            diagnostics.log("Warning: Unknown Film colorspace '\(sensorSettings.outputColorSpaceName)'; using sRGB.")
        }

        var imagingRatio: Float = 1.0
        if let v = ProcessInfo.processInfo.environment["PBRT_SENSOR_IMAGING_RATIO"].flatMap(Float.init), v > 0 {
            imagingRatio = v
        } else {
            let exposure = ProcessInfo.processInfo.environment["PBRT_SENSOR_EXPOSURE_TIME"].flatMap(Float.init) ??
                           cameraExposureTime ??
                           1.0
            let iso = ProcessInfo.processInfo.environment["PBRT_SENSOR_ISO"].flatMap(Float.init) ?? isoFromScene
            imagingRatio = max(1e-6, exposure * iso / 100.0)
        }

        // Default PBRT-like output matrix for RGBFilm with cie1931 sensor:
        // outputRGBFromSensorRGB = RGBFromXYZ * XYZFromSensorRGB.
        // For cie1931, XYZFromSensorRGB = whiteBalance matrix (identity when D65→D65).
        // For named sensors (canon, nikon, etc.), compute projection matrix via ColorChecker training.
        let namedSensorCurves = sensorName == "cie1931" ? nil : loadPBRTNamedSensorCurves(sensorName: sensorName)
        var xyzFromSensorRGB: simd_float3x3
        if let sensorCurves = namedSensorCurves,
           let projMatrix = computeXYZFromSensorRGB(
               sensorR: sensorCurves.r, sensorG: sensorCurves.g, sensorB: sensorCurves.b,
               illuminantWhiteBalance: whiteBalance) {
            // PBRT-v4's named-camera PixelSensor folds the requested sensor illuminant
            // into this ColorChecker solve; it does not apply an additional
            // WhiteBalance matrix as the cie1931 path does.
            xyzFromSensorRGB = projMatrix
            diagnostics.log(.debug, "[SENSOR] Using ColorChecker projection matrix for sensor '\(sensorName)'")
            diagnostics.log(.debug, "[SENSOR] projMatrix=\(projMatrix)")
            diagnostics.log(.debug, "[SENSOR] xyzFromSensorRGB=\(xyzFromSensorRGB)")
        } else if sensorName != "cie1931" {
            var failDiag = "SENSOR LOAD FAILURE for '\(sensorName)'\n"
            failDiag += "curvesLoaded=\(namedSensorCurves != nil)\n"
            if let sc = namedSensorCurves {
                failDiag += "curveR.count=\(sc.r.count), curveG.count=\(sc.g.count), curveB.count=\(sc.b.count)\n"
                let pm = computeXYZFromSensorRGB(sensorR: sc.r, sensorG: sc.g, sensorB: sc.b, illuminantWhiteBalance: whiteBalance)
                failDiag += "projMatrixComputed=\(pm != nil)\n"
                if let m = pm { failDiag += "projMatrix=\(m)\n" }
            }
            if writeDiagnostics, let url = diagnostics.debugArtifactURL(named: "mac_pbrt_sensor_fail.txt") {
                try? failDiag.write(to: url, atomically: true, encoding: .utf8)
            }
            diagnostics.log("[SENSOR] WARNING: \(failDiag)")
            if whiteBalance > 0 {
                let sourceWhite = daylightWhitePointXY(temperature: whiteBalance)
                xyzFromSensorRGB = whiteBalanceMatrix(sourceWhiteXY: sourceWhite, targetWhiteXY: outputWhite)
            } else {
                xyzFromSensorRGB = matrix_identity_float3x3
            }
        } else if whiteBalance > 0 {
            let sourceWhite = daylightWhitePointXY(temperature: whiteBalance)
            xyzFromSensorRGB = whiteBalanceMatrix(sourceWhiteXY: sourceWhite, targetWhiteXY: outputWhite)
        } else {
            xyzFromSensorRGB = matrix_identity_float3x3
        }
        if writeDiagnostics, let url = diagnostics.debugArtifactURL(named: "mac_pbrt_xyz_sensor.txt") {
            try? "xyzFromSensorRGB=\(xyzFromSensorRGB)\n".write(to: url, atomically: true, encoding: .utf8)
        }
        let outputMatrixRGBFromXYZ = baseRGBFromXYZ * xyzFromSensorRGB

        // simd matrices are column-major; shader expects row-major m00..m22.
        let c0 = outputMatrixRGBFromXYZ.columns.0
        let c1 = outputMatrixRGBFromXYZ.columns.1
        let c2 = outputMatrixRGBFromXYZ.columns.2
        var outputMatrix: [Float] = [
            c0.x, c1.x, c2.x,
            c0.y, c1.y, c2.y,
            c0.z, c1.z, c2.z
        ]
        if let mStr = ProcessInfo.processInfo.environment["PBRT_SENSOR_OUTPUT_MATRIX"] {
            let vals = mStr
                .split { $0 == "," || $0 == " " || $0 == ";" || $0 == "\t" || $0 == "\n" }
                .compactMap { Float($0) }
            if vals.count >= 9 {
                outputMatrix = Array(vals.prefix(9))
            }
        }

        let sourceWhiteDescription = whiteBalance != 0
            ? "\(daylightWhitePointXY(temperature: whiteBalance))"
            : "none"
        diagnostics.log(.debug, "[SENSOR DEBUG] imagingRatio=\(imagingRatio), whiteBalance=\(whiteBalance)")
        diagnostics.log(.debug, "[SENSOR DEBUG] sourceWhite=\(sourceWhiteDescription), outputWhite=\(outputWhite)")
        diagnostics.log(.debug, "[SENSOR DEBUG] baseRGBFromXYZ=\(baseRGBFromXYZ)")
        diagnostics.log(.debug, "[SENSOR DEBUG] outputMatrixRGBFromXYZ=\(outputMatrixRGBFromXYZ)")
        diagnostics.log(.debug, "[SENSOR DEBUG] outputMatrix (row-major)=\(outputMatrix)")
        if writeDiagnostics, let url = diagnostics.debugArtifactURL(named: "mac_pbrt_sensor_diag.txt") {
            do {
                let diag = """
                sensor_name=\(sensorName)
                imagingRatio=\(imagingRatio)
                whiteBalance=\(whiteBalance)
                sourceWhite=\(sourceWhiteDescription)
                xyzFromSensorRGB=\(xyzFromSensorRGB)
                outputMatrix=\(outputMatrix)
                baseRGBFromXYZ=\(baseRGBFromXYZ)
                outputMatrixRGBFromXYZ=\(outputMatrixRGBFromXYZ)
                """
                try diag.write(to: url, atomically: true, encoding: .utf8)
            } catch {}
        }

        var sensorTail = [Float](repeating: 0, count: sensorParamCount)
        sensorTail[0] = imagingRatio
        for i in 0..<9 { sensorTail[1 + i] = outputMatrix[i] }
        sensorTail[10] = 0.0 // sensor mode: 0 = cie1931 XYZ, 1 = custom curves
        sensorTail[11] = 360.0
        sensorTail[12] = 830.0
        sensorTail[13] = Float(sensorCurveCount)
        let maxComponentOverride = ProcessInfo.processInfo.environment["PBRT_SENSOR_MAX_COMPONENT"].flatMap(Float.init)
        let maxComponent = maxComponentOverride ?? sensorSettings.maxComponentValue
        // Treat greatestFiniteMagnitude (the default) and infinity as "no clamping" → send 0 to GPU
        sensorTail[14] = (maxComponent < 1e30 && maxComponent > 0) ? maxComponent : 0.0

        if sensorName != "cie1931" {
            if let sensorCurves = namedSensorCurves {
                sensorTail[10] = 1.0
                let base = 16
                for i in 0..<sensorCurveCount {
                    sensorTail[base + i] = sensorCurves.r[i]
                    sensorTail[base + sensorCurveCount + i] = sensorCurves.g[i]
                    sensorTail[base + 2 * sensorCurveCount + i] = sensorCurves.b[i]
                }
            } else {
                // Named sensor curves not bundled; CIE 1931 fallback is visually equivalent.
            }
        }

        if let curvesPath = ProcessInfo.processInfo.environment["PBRT_SENSOR_CURVES_CSV"],
           let curveData = try? String(contentsOfFile: curvesPath, encoding: .utf8) {
            var r = [Float](repeating: 0, count: sensorCurveCount)
            var g = [Float](repeating: 0, count: sensorCurveCount)
            var b = [Float](repeating: 0, count: sensorCurveCount)
            var count = 0

            let lines = curveData.split(whereSeparator: \.isNewline)
            for raw in lines {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line.hasPrefix("#") { continue }
                let parts = line.split { $0 == "," || $0 == ";" || $0 == " " || $0 == "\t" }
                if parts.count < 4 { continue }
                guard let wl = Int(parts[0]),
                      let rv = Float(parts[1]),
                      let gv = Float(parts[2]),
                      let bv = Float(parts[3]) else { continue }
                if wl < 360 || wl > 830 { continue }
                let idx = wl - 360
                r[idx] = rv
                g[idx] = gv
                b[idx] = bv
                count += 1
            }

            if count > 0 {
                sensorTail[10] = 1.0
                let base = 16
                for i in 0..<sensorCurveCount {
                    sensorTail[base + i] = r[i]
                    sensorTail[base + sensorCurveCount + i] = g[i]
                    sensorTail[base + 2 * sensorCurveCount + i] = b[i]
                }
            }
        }

        // Both immutable tables use the shader's native order. The zero-filled
        // sensor region extends to a page boundary and is private to each render.
        let resource = "rgb2spec_tables_f32"
        var url = Bundle.main.url(forResource: resource, withExtension: "bin")
        #if SWIFT_PACKAGE
        // SwiftPM CLI resources live beside the executable. Bare development
        // executables can still use the table in the source checkout.
        if url == nil {
            let adjacentBundle = Bundle.main.bundleURL.appendingPathComponent("mac_pbrt_mac_pbrt.bundle")
            url = Bundle(url: adjacentBundle)?.url(forResource: resource, withExtension: "bin")
        }
        #endif
        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let tableURL = url ?? sourceRoot.appendingPathComponent("Resources/rgb2spec/\(resource).bin")
        let fd = open(tableURL.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let tableBytes = Self.sensorParamBase * MemoryLayout<Float>.stride
        let length = tableBytes + sensorParamCount * MemoryLayout<Float>.stride
        let pageSize = Int(getpagesize())
        let fileMappingLength = ((length + pageSize - 1) / pageSize) * pageSize
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= fileMappingLength else { return nil }
        // Tabulated emission spectra follow the sensor block. Reserve zero-filled
        // pages for them and map the table file over the start of that range.
        let emissionBytes = (1 + emissionSpectrumSlotCapacity * Spectrumf.emissionTableSampleCount) * MemoryLayout<Float>.stride
        let extendedLength = ((length + emissionBytes + pageSize - 1) / pageSize) * pageSize
        var mappingLength = fileMappingLength
        var mapped: UnsafeMutableRawPointer?
        if extendedLength > fileMappingLength,
           let region = mmap(nil, extendedLength, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
           region != MAP_FAILED {
            if let fileMapping = mmap(region, fileMappingLength, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, fd, 0),
               fileMapping != MAP_FAILED {
                mapped = region
                mappingLength = extendedLength
            } else {
                munmap(region, extendedLength)
            }
        }
        if mapped == nil,
           let fileMapping = mmap(nil, fileMappingLength, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0),
           fileMapping != MAP_FAILED {
            mapped = fileMapping
        }
        guard let mapping = mapped else { return nil }
        sensorTail.withUnsafeBytes { bytes in
            mapping.advanced(by: tableBytes).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        if let buffer = device.makeBuffer(bytesNoCopy: mapping, length: mappingLength,
                                           options: .storageModeShared, deallocator: { address, bytes in
                                               munmap(address, bytes)
                                           }) {
            return buffer
        }
        defer { munmap(mapping, mappingLength) }
        return device.makeBuffer(bytes: mapping, length: mappingLength, options: .storageModeShared)
    }

    /// How many tabulated emission spectra one render can address.
    static let emissionSpectrumSlotCapacity = 32
    /// Float index of the emission-spectrum block (shader: EMISSION_TABLE_BASE).
    static let emissionTableBase = sensorParamBase + 16 + 3 * 471

    /// The (temperature, scale) pair a light sends to the GPU. A blackbody passes through;
    /// a tabulated spectrum's code is replaced by -(slot + 1) of its table in the spectrum
    /// buffer. Without a free slot the light falls back to its RGB emission.
    func gpuEmissionSpectrum(temperature: Float, scale: Float) -> (temperature: Float, scale: Float) {
        guard temperature < 0 else { return (temperature, scale) }
        if let slot = emissionSpectrumSlotByCode[temperature] {
            return (-Float(slot + 1), scale)
        }
        let samples = Spectrumf.emissionTableSampleCount
        guard let buffer = rgb2specDataBuffer, let table = Spectrumf.emissionSpectrumTable(forCode: temperature),
              table.count == samples else {
            return (0, 0)
        }
        let slot = emissionSpectrumSlotByCode.count
        let floatCount = buffer.length / MemoryLayout<Float>.stride
        let capacity = min(Self.emissionSpectrumSlotCapacity, max(0, (floatCount - Self.emissionTableBase - 1) / samples))
        guard slot < capacity else {
            if !warnedEmissionSpectrumSlots {
                warnedEmissionSpectrumSlots = true
                DiagnosticsLogger().log("Warning: more than \(capacity) distinct tabulated light spectra; the rest are emitted through their RGB approximation.")
            }
            return (0, 0)
        }
        let destination = buffer.contents().assumingMemoryBound(to: Float.self)
            .advanced(by: Self.emissionTableBase + 1 + slot * samples)
        table.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: samples) }
        emissionSpectrumSlotByCode[temperature] = slot
        return (-Float(slot + 1), scale)
    }

    struct NamedSensorCurves {
        var r: [Float]
        var g: [Float]
        var b: [Float]
    }

    /// pbrt-v4's named sensor response curves (util/spectrum.cpp), compiled into the app.
    static func loadPBRTNamedSensorCurves(sensorName: String) -> NamedSensorCurves? {
        let prefix = sensorName.lowercased()
        func pairs(_ channel: String) -> [(wavelength: Float, value: Float)]? {
            guard let data = Spectra.sensorCurves["\(prefix)_\(channel)"], data.count >= 4, data.count % 2 == 0 else {
                return nil
            }
            return stride(from: 0, to: data.count, by: 2).map { (wavelength: data[$0], value: data[$0 + 1]) }
        }
        guard let rPairs = pairs("r"), let gPairs = pairs("g"), let bPairs = pairs("b") else {
            return nil
        }

        return NamedSensorCurves(
            r: resamplePairsTo360830(pairs: rPairs),
            g: resamplePairsTo360830(pairs: gPairs),
            b: resamplePairsTo360830(pairs: bPairs)
        )
    }

    static func resamplePairsTo360830(pairs: [(wavelength: Float, value: Float)]) -> [Float] {
        let minWavelength = 360
        let maxWavelength = 830
        let count = maxWavelength - minWavelength + 1
        guard pairs.count >= 2 else {
            return [Float](repeating: 0, count: count)
        }

        var out = [Float](repeating: 0, count: count)
        var seg = 0
        for lambda in minWavelength...maxWavelength {
            let wl = Float(lambda)
            while seg + 1 < pairs.count - 1 && wl > pairs[seg + 1].wavelength {
                seg += 1
            }
            let p0 = pairs[seg]
            let p1 = pairs[min(seg + 1, pairs.count - 1)]
            let v: Float
            if wl < pairs[0].wavelength || wl > pairs[pairs.count - 1].wavelength {
                v = 0
            } else if abs(p1.wavelength - p0.wavelength) < 1e-6 {
                v = p0.value
            } else {
                let t = (wl - p0.wavelength) / (p1.wavelength - p0.wavelength)
                v = p0.value + (p1.value - p0.value) * t
            }
            out[lambda - minWavelength] = max(0, v)
        }
        return out
    }
    // MARK: - Sensor projection matrix (XYZFromSensorRGB)

    /// Compute XYZFromSensorRGB projection matrix using ColorChecker training data.
    /// This is pbrt-v4's PixelSensor constructor with LinearLeastSquares.
    /// Sensor curves and CIE X/Y/Z are 471-element arrays (360-830nm, 1nm spacing).
    static func computeXYZFromSensorRGB(
        sensorR: [Float], sensorG: [Float], sensorB: [Float],
        illuminantWhiteBalance: Float
    ) -> simd_float3x3? {
        guard sensorR.count == 471, sensorG.count == 471, sensorB.count == 471 else { return nil }
        guard let cie = SampledSpectrum<Float>.cieTables, cie.x.count == 471 else { return nil }

        let sensorIllum = daylightSpectrumSamples(
            temperature: illuminantWhiteBalance == 0 ? 6500.0 : illuminantWhiteBalance
        )
        let outputIllum = daylightSpectrumSamples(temperature: 6500.0)

        // ColorChecker swatch reflectances (BabelColor, 24 patches, 380-730nm @ 10nm, 36 values each)
        let swatches: [[Float]] = [
            [0.055,0.058,0.061,0.062,0.062,0.062,0.062,0.062,0.062,0.062,0.062,0.063,0.065,0.070,0.076,0.079,0.081,0.084,0.091,0.103,0.119,0.134,0.143,0.147,0.151,0.158,0.168,0.179,0.188,0.190,0.186,0.181,0.182,0.187,0.196,0.209],
            [0.117,0.143,0.175,0.191,0.196,0.199,0.204,0.213,0.228,0.251,0.280,0.309,0.329,0.333,0.315,0.286,0.273,0.276,0.277,0.289,0.339,0.420,0.488,0.525,0.546,0.562,0.578,0.595,0.612,0.625,0.638,0.656,0.678,0.700,0.717,0.734],
            [0.130,0.177,0.251,0.306,0.324,0.330,0.333,0.331,0.323,0.311,0.298,0.285,0.269,0.250,0.231,0.214,0.199,0.185,0.169,0.157,0.149,0.145,0.142,0.141,0.141,0.141,0.143,0.147,0.152,0.154,0.150,0.144,0.136,0.132,0.135,0.147],
            [0.051,0.054,0.056,0.057,0.058,0.059,0.060,0.061,0.062,0.063,0.065,0.067,0.075,0.101,0.145,0.178,0.184,0.170,0.149,0.133,0.122,0.115,0.109,0.105,0.104,0.106,0.109,0.112,0.114,0.114,0.112,0.112,0.115,0.120,0.125,0.130],
            [0.144,0.198,0.294,0.375,0.408,0.421,0.426,0.426,0.419,0.403,0.379,0.346,0.311,0.281,0.254,0.229,0.214,0.208,0.202,0.194,0.193,0.200,0.214,0.230,0.241,0.254,0.279,0.313,0.348,0.366,0.366,0.359,0.358,0.365,0.377,0.398],
            [0.136,0.179,0.247,0.297,0.320,0.337,0.355,0.381,0.419,0.466,0.510,0.546,0.567,0.574,0.569,0.551,0.524,0.488,0.445,0.400,0.350,0.299,0.252,0.221,0.204,0.196,0.191,0.188,0.191,0.199,0.212,0.223,0.232,0.233,0.229,0.229],
            [0.054,0.054,0.053,0.054,0.054,0.055,0.055,0.055,0.056,0.057,0.058,0.061,0.068,0.089,0.125,0.154,0.174,0.199,0.248,0.335,0.444,0.538,0.587,0.595,0.591,0.587,0.584,0.584,0.590,0.603,0.620,0.639,0.655,0.663,0.663,0.667],
            [0.122,0.164,0.229,0.286,0.327,0.361,0.388,0.400,0.392,0.362,0.316,0.260,0.209,0.168,0.138,0.117,0.104,0.096,0.090,0.086,0.084,0.084,0.084,0.084,0.084,0.085,0.090,0.098,0.109,0.123,0.143,0.169,0.205,0.244,0.287,0.332],
            [0.096,0.115,0.131,0.135,0.133,0.132,0.130,0.128,0.125,0.120,0.115,0.110,0.105,0.100,0.095,0.093,0.092,0.093,0.096,0.108,0.156,0.265,0.399,0.500,0.556,0.579,0.588,0.591,0.593,0.594,0.598,0.602,0.607,0.609,0.609,0.610],
            [0.092,0.116,0.146,0.169,0.178,0.173,0.158,0.139,0.119,0.101,0.087,0.075,0.066,0.060,0.056,0.053,0.051,0.051,0.052,0.052,0.051,0.052,0.058,0.073,0.096,0.119,0.141,0.166,0.194,0.227,0.265,0.309,0.355,0.396,0.436,0.478],
            [0.061,0.061,0.062,0.063,0.064,0.066,0.069,0.075,0.085,0.105,0.139,0.192,0.271,0.376,0.476,0.531,0.549,0.546,0.528,0.504,0.471,0.428,0.381,0.347,0.327,0.318,0.312,0.310,0.314,0.327,0.345,0.363,0.376,0.381,0.378,0.379],
            [0.063,0.063,0.063,0.064,0.064,0.064,0.065,0.066,0.067,0.068,0.071,0.076,0.087,0.125,0.206,0.305,0.383,0.431,0.469,0.518,0.568,0.607,0.628,0.637,0.640,0.642,0.645,0.648,0.651,0.653,0.657,0.664,0.673,0.680,0.684,0.688],
            [0.066,0.079,0.102,0.146,0.200,0.244,0.282,0.309,0.308,0.278,0.231,0.178,0.130,0.094,0.070,0.054,0.046,0.042,0.039,0.038,0.038,0.038,0.038,0.039,0.039,0.040,0.041,0.042,0.044,0.045,0.046,0.046,0.048,0.052,0.057,0.065],
            [0.052,0.053,0.054,0.055,0.057,0.059,0.061,0.066,0.075,0.093,0.125,0.178,0.246,0.307,0.337,0.334,0.317,0.293,0.262,0.230,0.198,0.165,0.135,0.115,0.104,0.098,0.094,0.092,0.093,0.097,0.102,0.108,0.113,0.115,0.114,0.114],
            [0.050,0.049,0.048,0.047,0.047,0.047,0.047,0.047,0.046,0.045,0.044,0.044,0.045,0.046,0.047,0.048,0.049,0.050,0.054,0.060,0.072,0.104,0.178,0.312,0.467,0.581,0.644,0.675,0.690,0.698,0.706,0.715,0.724,0.730,0.734,0.738],
            [0.058,0.054,0.052,0.052,0.053,0.054,0.056,0.059,0.067,0.081,0.107,0.152,0.225,0.336,0.462,0.559,0.616,0.650,0.672,0.694,0.710,0.723,0.731,0.739,0.746,0.752,0.758,0.764,0.769,0.771,0.776,0.782,0.790,0.796,0.799,0.804],
            [0.145,0.195,0.283,0.346,0.362,0.354,0.334,0.306,0.276,0.248,0.218,0.190,0.168,0.149,0.127,0.107,0.100,0.102,0.104,0.109,0.137,0.200,0.290,0.400,0.516,0.615,0.687,0.732,0.760,0.774,0.783,0.793,0.803,0.812,0.817,0.825],
            [0.108,0.141,0.192,0.236,0.261,0.286,0.317,0.353,0.390,0.426,0.446,0.444,0.423,0.385,0.337,0.283,0.231,0.185,0.146,0.118,0.101,0.090,0.082,0.076,0.074,0.073,0.073,0.074,0.076,0.077,0.076,0.075,0.073,0.072,0.074,0.079],
            [0.189,0.255,0.423,0.660,0.811,0.862,0.877,0.884,0.891,0.896,0.899,0.904,0.907,0.909,0.911,0.910,0.911,0.914,0.913,0.916,0.915,0.916,0.914,0.915,0.918,0.919,0.921,0.923,0.924,0.922,0.922,0.925,0.927,0.930,0.930,0.933],
            [0.171,0.232,0.365,0.507,0.567,0.583,0.588,0.590,0.591,0.590,0.588,0.588,0.589,0.589,0.591,0.590,0.590,0.590,0.589,0.591,0.590,0.590,0.587,0.585,0.583,0.580,0.578,0.576,0.574,0.572,0.571,0.569,0.568,0.568,0.566,0.566],
            [0.144,0.192,0.272,0.331,0.350,0.357,0.361,0.363,0.363,0.361,0.359,0.358,0.358,0.359,0.360,0.360,0.361,0.361,0.360,0.362,0.362,0.361,0.359,0.358,0.355,0.352,0.350,0.348,0.345,0.343,0.340,0.338,0.335,0.334,0.332,0.331],
            [0.105,0.131,0.163,0.180,0.186,0.190,0.193,0.194,0.194,0.192,0.191,0.191,0.191,0.192,0.192,0.192,0.192,0.192,0.192,0.193,0.192,0.192,0.191,0.189,0.188,0.186,0.184,0.182,0.181,0.179,0.178,0.176,0.174,0.173,0.172,0.171],
            [0.068,0.077,0.084,0.087,0.089,0.090,0.092,0.092,0.091,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.090,0.089,0.089,0.088,0.087,0.086,0.086,0.085,0.084,0.084,0.083,0.083,0.082,0.081,0.081,0.081],
            [0.031,0.032,0.032,0.033,0.033,0.033,0.033,0.033,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.032,0.033],
        ]

        // Compute sensor-white integrals for scaling (pbrt-v4: sensorWhiteG and sensorWhiteY)
        var sensorWhiteG: Float = 0
        var sensorWhiteY: Float = 0
        var outputWhiteY: Float = 0
        for i in 0..<471 {
            sensorWhiteG += sensorIllum[i] * sensorG[i]
            sensorWhiteY += sensorIllum[i] * cie.y[i]
            outputWhiteY += outputIllum[i] * cie.y[i]
        }
        let whiteScale = sensorWhiteY / max(1e-6, sensorWhiteG)

        // For each swatch, compute sensor RGB (under sensorIllum=D65) and target XYZ (under outputIllum=D65)
        var rgbCamera = [[Float]](repeating: [Float](repeating: 0, count: 3), count: 24)
        var xyzTarget = [[Float]](repeating: [Float](repeating: 0, count: 3), count: 24)

        for s in 0..<24 {
            var sr: Float = 0, sg: Float = 0, sb: Float = 0
            var tx: Float = 0, ty: Float = 0, tz: Float = 0
            // Swatch spans 380-730nm at 10nm (36 values). Interpolate to 1nm for integration.
            for i in 0..<471 {
                let lambda = Float(360 + i)
                // Interpolate swatch reflectance at this wavelength
                let refl: Float
                if lambda < 380 || lambda > 730 {
                    refl = 0
                } else {
                    let swIdx = (lambda - 380) / 10.0
                    let i0 = max(0, min(Int(floor(swIdx)), 34))
                    let i1 = i0 + 1
                    let t = swIdx - Float(i0)
                    refl = swatches[s][i0] + t * (swatches[s][i1] - swatches[s][i0])
                }

                let sensorValue = sensorIllum[i]
                let outputValue = outputIllum[i]
                sr += refl * sensorValue * sensorR[i]
                sg += refl * sensorValue * sensorG[i]
                sb += refl * sensorValue * sensorB[i]
                tx += refl * outputValue * cie.x[i]
                ty += refl * outputValue * cie.y[i]
                tz += refl * outputValue * cie.z[i]
            }

            // PBRT PixelSensor::ProjectReflectance() divides each projection
            // by the illuminant integral through the middle basis curve, then
            // scales output XYZ by sensorWhiteY/sensorWhiteG.
            let invSensorWhiteG = 1.0 / max(1e-6, sensorWhiteG)
            let targetScale = whiteScale / max(1e-6, outputWhiteY)
            rgbCamera[s] = [sr * invSensorWhiteG, sg * invSensorWhiteG, sb * invSensorWhiteG]
            xyzTarget[s] = [tx * targetScale, ty * targetScale, tz * targetScale]
        }

        // Solve 3 independent least-squares: for each XYZ channel,
        //   x_i = M[row][0] * r_i + M[row][1] * g_i + M[row][2] * b_i
        // Normal equations: A^T A x = A^T b, where A is 24×3 sensor RGB matrix
        var ATA = simd_float3x3(0)
        var ATb = [simd_float3](repeating: .zero, count: 3) // one per XYZ channel

        for s in 0..<24 {
            let a = simd_float3(rgbCamera[s][0], rgbCamera[s][1], rgbCamera[s][2])
            // A^T A accumulation (symmetric 3×3)
            ATA.columns.0 += a * a.x
            ATA.columns.1 += a * a.y
            ATA.columns.2 += a * a.z
            // A^T b for each target channel
            for c in 0..<3 {
                ATb[c] += a * xyzTarget[s][c]
            }
        }

        let ATAinv = ATA.inverse
        // Check if invertible
        if ATAinv.columns.0.x.isNaN { return nil }

        // Each row of M = (A^T A)^-1 A^T b
        let row0 = ATAinv * ATb[0]  // X = row0 . sensorRGB
        let row1 = ATAinv * ATb[1]  // Y = row1 . sensorRGB
        let row2 = ATAinv * ATb[2]  // Z = row2 . sensorRGB

        let xyzFromSensorRGB = simd_float3x3(rows: [row0, row1, row2])
        DiagnosticsLogger().log(.debug, "[SENSOR] Computed XYZFromSensorRGB projection matrix: \(xyzFromSensorRGB)")
        return xyzFromSensorRGB
    }

    /// Result of loading a GPU texture: index + UV scale from mapping + RGB scale from ScaleTexture wrapper
    struct GPUTextureResult {
        var index: Int32
        var uScale: Float = 1.0
        var vScale: Float = 1.0
        var uOffset: Float = 0.0
        var vOffset: Float = 0.0
        var rgbScale: simd_float3 = simd_float3(1, 1, 1)
        var wrapMode: Int32 = 0
        var mappingType: Int32 = 0
        var textureFromRender = matrix_identity_float4x4
        var planarS = simd_float4(1, 0, 0, 0)
        var planarT = simd_float4(0, 1, 0, 0)
        /// Texture program reference (0 = none) and the slot of the program texture.
        var program: Int32 = 0
        var programSlot: Int32 = -1
    }

    // MARK: - Texture programs

    /// Texture trees the plain texture-slot path already renders exactly:
    /// a constant, an image, or an image times a constant.
    func isPlainGPUTexture<T: MIPMapSample>(_ tex: Texture<T>) -> Bool {
        if tex is ConstantTexture<T> || tex is ImageTexture<T> { return true }
        if let scale = tex as? ScaleTexture<T>,
           scale.tex is ImageTexture<T>, isConstantValuedTexture(scale.scale) {
            return true
        }
        return false
    }

    /// True for an image (bare or under a constant scale) placed with a planar, spherical
    /// or cylindrical mapping. Only the albedo slot carries such a mapping in the material
    /// record; the other slots evaluate the image through a texture program.
    func imageUsesNonUVMapping<T: MIPMapSample>(_ tex: Texture<T>) -> Bool {
        let image = (tex as? ImageTexture<T>) ?? ((tex as? ScaleTexture<T>)?.tex as? ImageTexture<T>)
        guard let image else { return false }
        return !(image.mapping is UVMapping2D)
    }

    /// A constant, including a constant float texture used where a spectrum is expected
    /// (`"texture scale" "k"` with `k` a float `constant`).
    func isConstantValuedTexture<T: MIPMapSample>(_ tex: Texture<T>) -> Bool {
        if tex is ConstantTexture<T> { return true }
        if let wrapped = tex as? FloatToSpectrumTexture { return wrapped.tex is ConstantTexture<Float> }
        return false
    }

    /// Compiles a texture tree into a GPU texture program so the shade kernels
    /// can evaluate it at the hit point (3D procedurals, direction mixes,
    /// nested mixes and scales, image-mapped roughness).
    /// Returns nil when the tree contains a node the GPU evaluator lacks or
    /// the program does not fit; callers then keep their existing behaviour.
    func compileTextureProgram<T: MIPMapSample>(_ tex: Texture<T>,
                                                textures: inout [MTLTexture],
                                                textureMap: inout [String: Int32],
                                                textureLoader: MTKTextureLoader) -> (ref: Int32, slot: Int32)? {
        // Programs belong to one texture table; start over for a new one.
        if let programTexture = textureProgramTexture,
           !textures.contains(where: { $0 === programTexture }) {
            textureProgramTexture = nil
        }
        if textureProgramTexture == nil {
            textureProgramRowCount = 0
            textureProgramCache.removeAll(keepingCapacity: true)
        }

        let key = ObjectIdentifier(tex)
        if let cached = textureProgramCache[key] {
            guard cached != 0, let programTexture = textureProgramTexture,
                  let slot = textures.firstIndex(where: { $0 === programTexture }) else { return nil }
            return (cached, Int32(slot))
        }

        var nodes: [[Float]] = []
        let root = emitTextureProgramNode(tex, nodes: &nodes, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        guard root != nil, !nodes.isEmpty,
              textureProgramRowCount + nodes.count <= Self.textureProgramMaxRows else {
            if root != nil {
                diagnostics.log(.debug, "[TextureProgram] Program table full; \(type(of: tex)) keeps its baked fallback.")
            }
            textureProgramCache[key] = 0
            return nil
        }

        let texelsPerNode = Self.textureProgramNodeTexels
        if textureProgramTexture == nil {
            guard textures.count < Self.maxMaterialTextureSlots else {
                recordTextureUploadIssue(.materialTextureTableFull(kind: "texture program", filename: String(describing: type(of: tex))))
                return nil
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float,
                                                                width: texelsPerNode,
                                                                height: Self.textureProgramMaxRows,
                                                                mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let programTexture = context.device.makeTexture(descriptor: desc) else {
                recordTextureUploadIssue(.textureAllocation("texture program table"))
                return nil
            }
            programTexture.label = "texture programs"
            textureProgramTexture = programTexture
            textures.append(programTexture)
            MemoryTracker.shared.track("MTLTexture.texturePrograms",
                                       bytes: texelsPerNode * Self.textureProgramMaxRows * 4 * MemoryLayout<Float>.stride)
        }
        guard let programTexture = textureProgramTexture,
              let slot = textures.firstIndex(where: { $0 === programTexture }) else { return nil }

        let firstRow = textureProgramRowCount
        let flat = nodes.flatMap { $0 }
        flat.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            programTexture.replace(region: MTLRegionMake2D(0, firstRow, texelsPerNode, nodes.count),
                                   mipmapLevel: 0,
                                   withBytes: base,
                                   bytesPerRow: texelsPerNode * 4 * MemoryLayout<Float>.stride)
        }
        textureProgramRowCount += nodes.count

        let ref = Int32((firstRow << 5) | nodes.count)
        textureProgramCache[key] = ref
        diagnostics.log(.debug, "[TextureProgram] \(type(of: tex)): \(nodes.count) node(s) at row \(firstRow)")
        return (ref, Int32(slot))
    }

    /// Appends the nodes for `tex` (children first) and returns the index of
    /// its own node, or nil if the tree cannot be expressed.
    /// The node layout is documented in KernelsCore.metalh.
    private func emitTextureProgramNode<T: MIPMapSample>(_ tex: Texture<T>,
                                                         nodes: inout [[Float]],
                                                         textures: inout [MTLTexture],
                                                         textureMap: inout [String: Int32],
                                                         textureLoader: MTKTextureLoader) -> Int? {
        var node = [Float](repeating: 0, count: Self.textureProgramNodeTexels * 4)
        node[1] = -1; node[2] = -1; node[3] = -1   // inputs
        node[24] = 1; node[25] = 1                 // identity uv mapping

        func rgb<V>(_ value: V) -> simd_float3 {
            if let f = value as? Float { return simd_float3(repeating: f) }
            if let s = value as? Spectrumf { return s.toSIMD3() }
            return .zero
        }
        func setParams(_ c: simd_float3, at offset: Int) {
            node[offset] = c.x; node[offset + 1] = c.y; node[offset + 2] = c.z
        }
        func setMatrix(_ m: simd_float4x4) {
            for row in 0..<3 {
                for column in 0..<4 { node[12 + row * 4 + column] = m[column][row] }
            }
        }
        func setMapping2D(_ mapping: TextureMapping2D) {
            var info = GPUTextureResult(index: -1)
            applyGPUMapping(mapping, to: &info, textureDescription: String(describing: type(of: tex)))
            node[11] = Float(info.mappingType)
            setMatrix(info.textureFromRender)
            if info.mappingType == 3 {
                for i in 0..<4 { node[24 + i] = info.planarS[i]; node[28 + i] = info.planarT[i] }
            } else {
                node[24] = info.uScale; node[25] = info.vScale; node[26] = info.uOffset; node[27] = info.vOffset
            }
        }
        func setMapping3D(textureToWorld: Transform) {
            setMatrix(textureToWorld.inverse().m.toSIMD4x4())
        }
        func emit<V: MIPMapSample>(_ child: Texture<V>) -> Int? {
            emitTextureProgramNode(child, nodes: &nodes, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        }
        func finish(_ type: Int) -> Int? {
            guard nodes.count < Self.textureProgramMaxNodes else { return nil }
            node[0] = Float(type)
            nodes.append(node)
            return nodes.count - 1
        }
        func setInputs(_ a: Int, _ b: Int = -1, _ c: Int = -1) {
            node[1] = Float(a); node[2] = Float(b); node[3] = Float(c)
        }
        let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0.5,0.5), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
        let object: AnyObject = tex

        if let constant = tex as? ConstantTexture<T> {
            setParams(rgb(constant.value), at: 4)
            return finish(0)
        }
        if let image = object as? ImageTexture<Spectrumf> {
            if image.mipmap.disableImageTextures {
                setParams(image.evaluate(si: dummySI).toSIMD3(), at: 4)
                return finish(0)
            }
            let index = loadGPUTexture(tex: image, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            guard index >= 0 else { return nil }
            node[4] = Float(index); node[5] = Float(gpuWrapMode(for: image)); node[6] = 0
            setMapping2D(image.mapping)
            return finish(1)
        }
        if let image = object as? ImageTexture<Float> {
            if image.mipmap.disableImageTextures {
                setParams(simd_float3(repeating: image.evaluate(si: dummySI)), at: 4)
                return finish(0)
            }
            let index = loadGPUFloatTexture(tex: image, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
            guard index >= 0 else { return nil }
            node[4] = Float(index); node[5] = Float(gpuWrapMode(for: image)); node[6] = 1
            setMapping2D(image.mapping)
            return finish(1)
        }
        if let scale = tex as? ScaleTexture<T> {
            guard let a = emit(scale.tex), let b = emit(scale.scale) else { return nil }
            setInputs(a, b)
            return finish(2)
        }
        if let mix = tex as? MixTexture<T> {
            guard let a = emit(mix.tex1), let b = emit(mix.tex2), let c = emit(mix.amount) else { return nil }
            setInputs(a, b, c)
            return finish(3)
        }
        if let directionMix = tex as? DirectionMixTexture<T> {
            guard let a = emit(directionMix.tex1), let b = emit(directionMix.tex2) else { return nil }
            setInputs(a, b)
            node[4] = directionMix.dir.x; node[5] = directionMix.dir.y; node[6] = directionMix.dir.z
            return finish(4)
        }
        if let fbm = object as? FBmTexture {
            node[4] = Float(fbm.octaves); node[5] = fbm.omega
            setMapping3D(textureToWorld: fbm.textureToWorld)
            return finish(5)
        }
        if let wrinkled = object as? WrinkledTexture {
            node[4] = Float(wrinkled.octaves); node[5] = wrinkled.omega
            setMapping3D(textureToWorld: wrinkled.textureToWorld)
            return finish(6)
        }
        if let windy = object as? WindyTexture {
            setMapping3D(textureToWorld: windy.textureToWorld)
            return finish(7)
        }
        if let marble = object as? MarbleTexture {
            node[4] = Float(marble.octaves); node[5] = marble.omega
            node[6] = marble.scale; node[7] = marble.variation
            setMapping3D(textureToWorld: marble.textureToWorld)
            return finish(8)
        }
        if let checker = tex as? CheckerboardTexture<T> {
            guard let a = emit(checker.tex1), let b = emit(checker.tex2) else { return nil }
            setInputs(a, b)
            setMapping2D(checker.mapping)
            return finish(9)
        }
        if let checker = tex as? Checkerboard3DTexture<T> {
            guard let a = emit(checker.tex1), let b = emit(checker.tex2) else { return nil }
            setInputs(a, b)
            setMapping3D(textureToWorld: checker.textureToWorld)
            return finish(10)
        }
        if let dots = tex as? DotsTexture<T> {
            guard let a = emit(dots.inside), let b = emit(dots.outside) else { return nil }
            setInputs(a, b)
            setMapping2D(dots.mapping)
            return finish(11)
        }
        if let bilerp = tex as? BilerpTexture<T> {
            setParams(rgb(bilerp.v00), at: 4)
            setParams(rgb(bilerp.v01), at: 8)
            setParams(rgb(bilerp.v10), at: 32)
            setParams(rgb(bilerp.v11), at: 36)
            setMapping2D(bilerp.mapping)
            return finish(12)
        }
        if let invert = object as? InvertFloatTexture {
            guard let a = emit(invert.tex) else { return nil }
            setInputs(a)
            return finish(13)
        }
        if let invert = object as? InvertSpectrumTexture {
            guard let a = emit(invert.tex) else { return nil }
            setInputs(a)
            return finish(13)
        }
        if let lifted = object as? FloatToSpectrumTexture {
            return emit(lifted.tex)
        }
        diagnostics.log(.debug, "[TextureProgram] \(type(of: tex)) has no GPU node; using the baked fallback.")
        return nil
    }

    func gpuTextureTransform(_ info: GPUTextureResult) -> simd_float4 {
        simd_float4(info.uScale, info.vScale, info.uOffset, info.vOffset)
    }

    func applyGPUMapping(_ mapping: TextureMapping2D, to result: inout GPUTextureResult, textureDescription: String) {
        if let uvMap = mapping as? UVMapping2D {
            result.mappingType = 0
            result.uScale = uvMap.su
            result.vScale = uvMap.sv
            result.uOffset = uvMap.du
            result.vOffset = uvMap.dv
        } else if let spherical = mapping as? SphericalMapping2D {
            result.mappingType = 1
            result.textureFromRender = spherical.textureFromRender.m.toSIMD4x4()
        } else if let cylindrical = mapping as? CylindricalMapping2D {
            result.mappingType = 2
            result.textureFromRender = cylindrical.textureFromRender.m.toSIMD4x4()
        } else if let planar = mapping as? PlanarMapping2D {
            result.mappingType = 3
            result.textureFromRender = planar.textureFromRender.m.toSIMD4x4()
            result.planarS = simd_float4(planar.vs.x, planar.vs.y, planar.vs.z, planar.ds)
            result.planarT = simd_float4(planar.vt.x, planar.vt.y, planar.vt.z, planar.dt)
        } else {
            diagnostics.log(.debug, "  [GPU TEX] Unsupported 2D mapping \(type(of: mapping)) for \(textureDescription); using raw UVs")
        }
    }

    func gpuWrapMode<T: MIPMapSample>(for tex: Texture<T>) -> Int32 {
        let imageTex: ImageTexture<T>?
        if let img = tex as? ImageTexture<T> {
            imageTex = img
        } else if let scaleTex = tex as? ScaleTexture<T>, let img = scaleTex.tex as? ImageTexture<T> {
            imageTex = img
        } else {
            imageTex = nil
        }

        switch imageTex?.mipmap.wrapMode {
        case .black:
            return (imageTex?.mipmap.disableFiltering == true ? 4 : 0) | 1
        case .clamp:
            return (imageTex?.mipmap.disableFiltering == true ? 4 : 0) | 2
        default:
            return imageTex?.mipmap.disableFiltering == true ? 4 : 0
        }
    }

    func loadGPUTextureWithInfo(tex: Texture<Spectrumf>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> GPUTextureResult {
        // Trees beyond "image times constant" are compiled to a texture program
        // that the shade kernels evaluate per hit. The baked texture below stays
        // as the fallback for kernels without program support.
        let program = isPlainGPUTexture(tex)
            ? nil
            : compileTextureProgram(tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        let plain = loadGPUTexture(tex: tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        var result = GPUTextureResult(index: plain)
        if let program {
            result.program = program.ref
            result.programSlot = program.slot
        }

        // Extract UV scale from the ImageTexture's UVMapping2D
        var imgTex: ImageTexture<Spectrumf>? = nil
        if let img = tex as? ImageTexture<Spectrumf> {
            imgTex = img
        } else if let scaleTex = tex as? ScaleTexture<Spectrumf>, let img = scaleTex.tex as? ImageTexture<Spectrumf> {
            imgTex = img
        }
        if let img = imgTex {
            applyGPUMapping(img.mapping, to: &result, textureDescription: img.filename)
        }
        result.wrapMode = gpuWrapMode(for: tex)

        // Extract RGB scale from a ScaleTexture wrapped around a raw image. Any
        // other tree is baked (or compiled) with its scale already applied.
        // A compiled program already contains the scale; applying it here as well would
        // square it.
        if program == nil,
           let scaleTex = tex as? ScaleTexture<Spectrumf>,
           let scaledImage = scaleTex.tex as? ImageTexture<Spectrumf>,
           !scaledImage.mipmap.disableImageTextures {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,1,0), wo: Vector3f(0,1,0), uv: (0.5, 0.5), dpdu: Vector3f(0,0,1), dpdv: Vector3f(1,0,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            let scaleVal = evaluateOrDefault(scaleTex.scale, si: dummySI)
            result.rgbScale = scaleVal
        }

        // Debug: log non-default scales
        if result.mappingType != 0 || result.uScale != 1.0 || result.vScale != 1.0 || result.uOffset != 0.0 || result.vOffset != 0.0 {
            diagnostics.log(.debug, "  [GPU TEX] mapping=\(result.mappingType) UV transform: scale=(\(result.uScale), \(result.vScale)) offset=(\(result.uOffset), \(result.vOffset)) for tex type \(type(of: tex))")
        }
        if result.rgbScale != simd_float3(1, 1, 1) {
            diagnostics.log(.debug, "  [GPU TEX] RGB scale: \(result.rgbScale) for tex type \(type(of: tex))")
        }

        return result
    }

    func loadGPUFloatTextureWithInfo(tex: Texture<Float>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> GPUTextureResult {
        let plain = loadGPUFloatTexture(tex: tex, textures: &textures, textureMap: &textureMap, textureLoader: textureLoader)
        var result = GPUTextureResult(index: plain)

        var imgTex: ImageTexture<Float>? = nil
        if let img = tex as? ImageTexture<Float> {
            imgTex = img
        } else if let scaleTex = tex as? ScaleTexture<Float>, let img = scaleTex.tex as? ImageTexture<Float> {
            imgTex = img
        }
        if let img = imgTex {
            applyGPUMapping(img.mapping, to: &result, textureDescription: img.filename)
        }
        result.wrapMode = gpuWrapMode(for: tex)

        if let scaleTex = tex as? ScaleTexture<Float>,
           let scaledImage = scaleTex.tex as? ImageTexture<Float>,
           !scaledImage.mipmap.disableImageTextures {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,1,0), wo: Vector3f(0,1,0), uv: (0.5, 0.5), dpdu: Vector3f(0,0,1), dpdv: Vector3f(1,0,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            result.rgbScale = simd_float3(evaluateFloatOrDefault(scaleTex.scale, si: dummySI, defaultValue: 1.0), 1, 1)
        }

        return result
    }

    // MARK: - Texture Compression & Downscaling

    /// Max texture dimension (0 = unlimited).
    /// Priority: env var PBRT_MAX_TEXTURE_SIZE > UserDefaults "maxTextureSize" > 0 (unlimited).
    static var maxTextureSize: Int {
        if let env = ProcessInfo.processInfo.environment["PBRT_MAX_TEXTURE_SIZE"],
           let val = Int(env), val > 0 {
            return val
        }
        let ud = UserDefaults.standard.integer(forKey: "maxTextureSize")
        return ud > 0 ? ud : 0
    }

    /// Downscale a texture if it exceeds maxTextureSize via MPS bilinear scale.
    /// Returns the optimized texture (may be the original if no changes needed).
    /// pbrt-v4 MIPMap: a one-channel image used as a colour is RGB(v, v, v). Metal would
    /// sample it as (v, 0, 0), so the colour path reads it through a swizzled view.
    func replicatingSingleChannel(_ texture: MTLTexture) -> MTLTexture {
        switch texture.pixelFormat {
        case .r8Unorm, .r8Unorm_srgb, .r16Unorm, .r16Float, .r32Float:
            let swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .one)
            return texture.makeTextureView(pixelFormat: texture.pixelFormat,
                                           textureType: texture.textureType,
                                           levels: 0..<texture.mipmapLevelCount,
                                           slices: 0..<max(1, texture.arrayLength),
                                           swizzle: swizzle) ?? texture
        default:
            return texture
        }
    }

    func optimizeTexture(_ texture: MTLTexture, srgb: Bool) -> MTLTexture {
        let maxDim = Self.maxTextureSize
        guard maxDim > 0 && (texture.width > maxDim || texture.height > maxDim) else {
            return texture
        }

        let scale = Float(maxDim) / Float(max(texture.width, texture.height))
        let targetW = max(1, Int(Float(texture.width) * scale))
        let targetH = max(1, Int(Float(texture.height) * scale))

        guard let cmdBuf = context.commandQueue.makeCommandBuffer() else {
            recordTextureUploadIssue(.textureOptimizationSkipped("command buffer for \(texture.width)x\(texture.height) texture downscale"))
            return texture
        }
        let scaledDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: targetW, height: targetH, mipmapped: true)
        scaledDesc.usage = [.shaderRead, .shaderWrite]
        scaledDesc.storageMode = .private
        guard let scaledTex = context.device.makeTexture(descriptor: scaledDesc) else {
            recordTextureUploadIssue(.textureOptimizationSkipped("scaled \(targetW)x\(targetH) texture allocation"))
            return texture
        }
        let scaler = MPSImageBilinearScale(device: context.device)
        scaler.encode(commandBuffer: cmdBuf, sourceTexture: texture, destinationTexture: scaledTex)
        guard let blit = cmdBuf.makeBlitCommandEncoder() else {
            recordTextureUploadIssue(.textureOptimizationSkipped("mipmap blit encoder for scaled \(targetW)x\(targetH) texture"))
            return texture
        }
        blit.generateMipmaps(for: scaledTex)
        blit.endEncoding()
        cmdBuf.commit()
        if let failure = cmdBuf.executionFailureAfterWaiting() {
            recordTextureUploadIssue(.textureOptimizationSkipped(failure.localizedDescription))
            return texture
        }

        let bpp = srgb ? 4 : 1
        let origMB = Double(texture.width * texture.height * bpp) / (1024 * 1024)
        let newMB = Double(targetW * targetH * bpp) / (1024 * 1024)
        diagnostics.log(.debug, "[Texture] Downscaled \(texture.width)x\(texture.height) -> \(targetW)x\(targetH) (\(String(format: "%.1f", origMB)) -> \(String(format: "%.1f", newMB)) MB)")
        return scaledTex
    }

    /// PNGs that the system texture loader does not read the way pbrt-v4's ReadPNG does:
    /// 16-bit files (the loader has no 16-bit sRGB format, so they stayed encoded) and
    /// grey images with alpha (pbrt decodes them as plain grey and drops the alpha).
    /// Returns linear values, top row first, with 1 (grey), 3 (RGB) or 4 (RGBA) channels.
    /// As in pbrt, the colour encoding is applied to every channel, alpha included.
    func pbrtDecodedPNG(url: URL, encoding: ImageTextureEncoding) -> DecodedImageSamples? {
        guard url.pathExtension.lowercased() == "png",
              let header = pngHeaderInfo(url: url),
              header.bitDepth == 16 || header.colorType == 4,
              let raw = decodeImageRawSamples(url: url) else {
            return nil
        }
        func toLinear(_ v: Float) -> Float {
            switch encoding {
            case .linear: return v
            case .sRGB: return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            case .gamma(let gamma): return pow(v, gamma)
            }
        }
        let outChannels = raw.channels == 2 ? 1 : raw.channels
        var linear = [Float](repeating: 0, count: raw.width * raw.height * outChannels)
        for i in 0..<(raw.width * raw.height) {
            for c in 0..<outChannels {
                linear[i * outChannels + c] = toLinear(raw.samples[i * raw.channels + c])
            }
        }
        return DecodedImageSamples(width: raw.width, height: raw.height, channels: outChannels, samples: linear)
    }

    /// Fills the MIP levels of a texture created with them (bump maps pick a level by
    /// the pixel footprint, as pbrt-v4's MIPMap does).
    func generateMipmapsIfPossible(_ texture: MTLTexture) {
        guard texture.mipmapLevelCount > 1,
              let cmdBuf = context.commandQueue.makeCommandBuffer(),
              let blit = cmdBuf.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        cmdBuf.commit()
        if let failure = cmdBuf.executionFailureAfterWaiting() {
            recordTextureUploadIssue(.textureOptimizationSkipped(failure.localizedDescription))
        }
    }

    /// Linear RGBA float texture with mip levels from decoded samples (grey is replicated).
    func makeLinearFloatTexture(_ image: DecodedImageSamples, label: String) -> MTLTexture? {
        let width = image.width, height = image.height
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .managed
        guard let tex = context.device.makeTexture(descriptor: desc) else {
            recordTextureUploadIssue(.textureAllocation("float texture \(label) (\(width)x\(height))"))
            return nil
        }
        var rgba = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            let dstRow = (height - 1 - y) * width
            for x in 0..<width {
                let src = (y * width + x) * image.channels
                let dst = (dstRow + x) * 4
                if image.channels == 1 {
                    rgba[dst] = image.samples[src]; rgba[dst + 1] = image.samples[src]; rgba[dst + 2] = image.samples[src]
                } else {
                    rgba[dst] = image.samples[src]; rgba[dst + 1] = image.samples[src + 1]; rgba[dst + 2] = image.samples[src + 2]
                    if image.channels == 4 { rgba[dst + 3] = image.samples[src + 3] }
                }
            }
        }
        rgba.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: width * 16)
        }
        if let cmdBuf = context.commandQueue.makeCommandBuffer(),
           let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cmdBuf.commit()
            if let failure = cmdBuf.executionFailureAfterWaiting() {
                recordTextureUploadIssue(.textureOptimizationSkipped(failure.localizedDescription))
                return nil
            }
        } else {
            recordTextureUploadIssue(.mipmapGenerationSkipped(label))
        }
        tex.label = label
        return optimizeTexture(tex, srgb: false)
    }

    /// One-channel texture for a float lookup of decoded samples, by pbrt-v4's channel
    /// rule: the alpha of a four-channel image, the mean of R, G and B, or the grey value.
    func makeLinearScalarTexture(_ image: DecodedImageSamples, label: String) -> MTLTexture? {
        let width = image.width, height = image.height
        var values = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            let dstRow = (height - 1 - y) * width
            for x in 0..<width {
                let src = (y * width + x) * image.channels
                let value: Float
                switch image.channels {
                case 4: value = image.samples[src + 3]
                case 3: value = (image.samples[src] + image.samples[src + 1] + image.samples[src + 2]) / 3
                default: value = image.samples[src]
                }
                values[dstRow + x] = UInt16(min(max(value, 0), 1) * 65535 + 0.5)
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: width, height: height, mipmapped: true)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let texture = self.context.device.makeTexture(descriptor: desc) else {
            recordTextureUploadIssue(.textureAllocation("float texture \(label) (\(width)x\(height))"))
            return nil
        }
        values.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * 2)
        }
        generateMipmapsIfPossible(texture)
        texture.label = label
        return texture
    }

    /// Single-channel texture holding the mean of the linear R, G and B values of an image,
    /// or nil when the image cannot be decoded or is greyscale with an encoding the
    /// texture loader handles (every channel then already holds that value).
    func makeChannelAverageTexture(url: URL, encoding: ImageTextureEncoding) -> MTLTexture? {
        let ext = url.pathExtension.lowercased()
        // Float formats keep their precision on the regular path.
        guard !["exr", "pfm", "hdr"].contains(ext) else { return nil }
        // An image with an alpha channel that is not used as alpha (TGA, BMP, ...): the
        // mean is of the colour as stored, not premultiplied by that alpha.
        if let raw = decodeImageRawSamples(url: url), raw.channels == 4 {
            func toLinear(_ v: Float) -> Float {
                switch encoding {
                case .linear: return v
                case .sRGB: return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                case .gamma(let gamma): return pow(v, gamma)
                }
            }
            var rgb = [Float](repeating: 0, count: raw.width * raw.height * 3)
            for i in 0..<(raw.width * raw.height) {
                for c in 0..<3 { rgb[i * 3 + c] = toLinear(raw.samples[i * 4 + c]) }
            }
            return makeLinearScalarTexture(DecodedImageSamples(width: raw.width, height: raw.height, channels: 3, samples: rgb),
                                           label: url.path)
        }
        guard let image = decodeImageRGBA(url: url) else {
            return nil
        }
        let width = image.width
        let height = image.height
        var isColoured = false
        scan: for y in 0..<height {
            let row = y * image.bytesPerRow
            for x in 0..<width {
                let src = row + x * 4
                if image.data[src] != image.data[src + 1] || image.data[src + 1] != image.data[src + 2] {
                    isColoured = true
                    break scan
                }
            }
        }
        // A greyscale image already holds its value in every channel, and the texture
        // loader decodes linear and sRGB ones itself. It knows no other gamma, so a
        // gamma-encoded greyscale image is decoded here too.
        var loaderDecodes = true
        if case .gamma = encoding { loaderDecodes = false }
        guard isColoured || !loaderDecodes else { return nil }

        var toLinear = [Float](repeating: 0, count: 256)
        for i in 0..<256 {
            let v = Float(i) / 255.0
            switch encoding {
            case .linear: toLinear[i] = v
            case .sRGB: toLinear[i] = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            case .gamma(let gamma): toLinear[i] = pow(v, gamma)
            }
        }
        var values = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * image.bytesPerRow
            let dstRow = (height - 1 - y) * width
            for x in 0..<width {
                let src = row + x * 4
                let mean = (toLinear[Int(image.data[src])] + toLinear[Int(image.data[src + 1])] + toLinear[Int(image.data[src + 2])]) / 3
                values[dstRow + x] = UInt16(min(max(mean, 0), 1) * 65535 + 0.5)
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: width, height: height, mipmapped: true)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let texture = self.context.device.makeTexture(descriptor: desc) else {
            recordTextureUploadIssue(.textureAllocation("float average texture \(url.path) (\(width)x\(height))"))
            return nil
        }
        values.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * 2)
        }
        generateMipmapsIfPossible(texture)
        return texture
    }

    func makeRGBA8TextureFromDecodedImage(_ image: DecodedImageRGBA, srgb: Bool, label: String) -> MTLTexture? {
        let pixelFormat: MTLPixelFormat = srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: image.width,
            height: image.height,
            mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .managed
        guard let tex = context.device.makeTexture(descriptor: desc) else {
            recordTextureUploadIssue(.textureAllocation("RGBA8 texture \(label) (\(image.width)x\(image.height))"))
            return nil
        }

        var flipped = [UInt8](repeating: 0, count: image.width * image.height * 4)
        flipped.withUnsafeMutableBytes { dstBytes in
            image.data.withUnsafeBytes { srcBytes in
                guard let dstBase = dstBytes.baseAddress,
                      let srcBase = srcBytes.baseAddress else { return }
                for y in 0..<image.height {
                    let dstY = image.height - 1 - y
                    memcpy(dstBase.advanced(by: dstY * image.width * 4),
                           srcBase.advanced(by: y * image.bytesPerRow),
                           image.width * 4)
                }
            }
        }

        flipped.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, image.width, image.height),
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: image.width * 4)
        }

        if let cmdBuf = context.commandQueue.makeCommandBuffer(),
           let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cmdBuf.commit()
            if let failure = cmdBuf.executionFailureAfterWaiting() {
                recordTextureUploadIssue(.textureOptimizationSkipped(failure.localizedDescription))
                return nil
            }
        } else {
            recordTextureUploadIssue(.mipmapGenerationSkipped(label))
        }
        tex.label = label
        return optimizeTexture(tex, srgb: srgb)
    }

    func loadGPUTexture(tex: Texture<Spectrumf>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> Int32 {
        var targetImgTex: ImageTexture<Spectrumf>? = nil
        if let imgTex = tex as? ImageTexture<Spectrumf> {
            targetImgTex = imgTex
        } else if let scaleTex = tex as? ScaleTexture<Spectrumf>, let imgTex = scaleTex.tex as? ImageTexture<Spectrumf> {
            targetImgTex = imgTex
        }
        
        guard let imgTex = targetImgTex else {
            // Not a file-backed image map. Bake procedural evaluate() directly to metal
            return bakeProceduralTextureGPU(tex: tex, textures: &textures)
        }

        if imgTex.mipmap.disableImageTextures {
            return bakeProceduralTextureGPU(tex: tex, textures: &textures)
        }
        
        let filename = imgTex.filename
        let textureCacheKey = "\(filename):\(imgTex.mipmap.encoding):\(Self.maxTextureSize)"
        if let existingTexIdx = textureMap[textureCacheKey] {
            return existingTexIdx
        }
        guard textures.count < Self.maxMaterialTextureSlots else {
            recordTextureUploadIssue(.materialTextureTableFull(kind: "color", filename: filename))
            return -1
        }
        
        let cachedTex = GlobalMetalTextureCache.shared.texture(forKey: textureCacheKey)
        
        if let texMetal = cachedTex {
            let albedoTexIndex = Int32(textures.count)
            textures.append(texMetal)
            textureMap[textureCacheKey] = albedoTexIndex
            diagnostics.log(.debug, "GPU Texture Cache Hit: \(filename)")
            return albedoTexIndex
        } else {
            let url = URL(fileURLWithPath: filename)
            let useSRGB = imgTex.mipmap.encoding.usesSRGBTextureSampling
            if let decoded = pbrtDecodedPNG(url: url, encoding: imgTex.mipmap.encoding),
               let texMetal = makeLinearFloatTexture(decoded, label: filename) {
                GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                let albedoTexIndex = Int32(textures.count)
                textures.append(texMetal)
                textureMap[textureCacheKey] = albedoTexIndex
                MemoryTracker.shared.track("MTLTexture.image", bytes: texMetal.width * texMetal.height * 16)
                diagnostics.log(.debug, "GPU texture (decoded 16-bit or grey+alpha PNG) loaded: \(filename)")
                return albedoTexIndex
            }
            // pbrt-v4 GammaColorEncoding ("encoding" "gamma x"): linear = value^x. The GPU
            // only decodes sRGB itself, so the pixels are re-encoded from gamma to sRGB.
            if case .gamma(let gamma) = imgTex.mipmap.encoding {
                if let decoded = decodeImageRGBA(url: url) {
                    var recode = [UInt8](repeating: 0, count: 256)
                    for i in 0..<256 {
                        let linear = pow(Float(i) / 255.0, gamma)
                        let encoded = linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1.0 / 2.4) - 0.055
                        recode[i] = UInt8(min(max(encoded, 0), 1) * 255 + 0.5)
                    }
                    var bytes = decoded.data
                    for y in 0..<decoded.height {
                        let row = y * decoded.bytesPerRow
                        for x in 0..<decoded.width {
                            let o = row + x * 4
                            bytes[o] = recode[Int(bytes[o])]
                            bytes[o + 1] = recode[Int(bytes[o + 1])]
                            bytes[o + 2] = recode[Int(bytes[o + 2])]
                        }
                    }
                    let recoded = DecodedImageRGBA(width: decoded.width, height: decoded.height,
                                                   bytesPerRow: decoded.bytesPerRow, data: bytes)
                    if let texMetal = makeRGBA8TextureFromDecodedImage(recoded, srgb: true, label: filename) {
                        GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                        let albedoTexIndex = Int32(textures.count)
                        textures.append(texMetal)
                        textureMap[textureCacheKey] = albedoTexIndex
                        MemoryTracker.shared.track("MTLTexture.image", bytes: texMetal.width * texMetal.height * 4)
                        return albedoTexIndex
                    }
                }
                recordTextureUploadIssue(.imageTextureLoad(filename: filename, reason: "could not decode gamma-encoded image"))
                return -1
            }
            do {
                let options: [MTKTextureLoader.Option: Any] = [
                    .generateMipmaps: true,
                    .SRGB: useSRGB,
                    .origin: MTKTextureLoader.Origin.bottomLeft
                ]
                let rawTex = try textureLoader.newTexture(URL: url, options: options)
                let texMetal = replicatingSingleChannel(optimizeTexture(rawTex, srgb: useSRGB))
                GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                let albedoTexIndex = Int32(textures.count)
                textures.append(texMetal)
                textureMap[textureCacheKey] = albedoTexIndex
                let texBytesEstimate = texMetal.width * texMetal.height * 4
                MemoryTracker.shared.track("MTLTexture.image", bytes: texBytesEstimate)
                diagnostics.log(.debug, "GPU Texture Cache Block loaded Image: \(filename)")
                return albedoTexIndex
            } catch {
                if let decoded = decodeImageRGBA(url: url),
                   let texMetal = makeRGBA8TextureFromDecodedImage(decoded, srgb: useSRGB, label: filename) {
                    GlobalMetalTextureCache.shared.insert(texMetal, forKey: textureCacheKey)
                    let albedoTexIndex = Int32(textures.count)
                    textures.append(texMetal)
                    textureMap[textureCacheKey] = albedoTexIndex
                    let texBytesEstimate = texMetal.width * texMetal.height * 4
                    MemoryTracker.shared.track("MTLTexture.image", bytes: texBytesEstimate)
                    diagnostics.log(.debug, "GPU Texture ImageIO fallback loaded Image: \(filename)")
                    return albedoTexIndex
                }
                recordTextureUploadIssue(.imageTextureLoad(filename: filename, reason: error.localizedDescription))
                return -1
            }
        }
    }
    
    // Rasterize procedural Textures like Checkerboard to Metal Maps instantly
    func bakeProceduralTextureGPU(tex: Texture<Spectrumf>, textures: inout [MTLTexture]) -> Int32 {
        guard textures.count < Self.maxMaterialTextureSlots else {
            recordTextureUploadIssue(.materialTextureTableFull(kind: "procedural color", filename: String(describing: type(of: tex))))
            return -1
        }
        let texRes = 256
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: texRes * texRes * 4)
        defer { ptr.deallocate() }

        let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0,0), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)

        for y in 0..<texRes {
            for x in 0..<texRes {
                let u = Float(x) / Float(texRes)
                let v = Float(y) / Float(texRes)
                let si = dummySI
                si.uv = (u,v)
                let c = tex.evaluate(si: si).toSIMD3()
                let offset = (y * texRes + x) * 4
                ptr[offset + 0] = max(c.x, 0)
                ptr[offset + 1] = max(c.y, 0)
                ptr[offset + 2] = max(c.z, 0)
                ptr[offset + 3] = 1
            }
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: texRes, height: texRes, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared

        guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else {
            recordTextureUploadIssue(.textureAllocation("procedural color texture \(texRes)x\(texRes)"))
            return -1
        }

        let region = MTLRegionMake2D(0, 0, texRes, texRes)
        mtlTex.replace(region: region, mipmapLevel: 0, withBytes: ptr, bytesPerRow: texRes * 4 * MemoryLayout<Float>.stride)

        let texBytes = texRes * texRes * 4 * MemoryLayout<Float>.stride
        diagnostics.log(.debug, "[TextureCache] Baked procedural color texture \(texRes)x\(texRes) as rgba32Float linear (\(texBytes / 1024) KB)")
        MemoryTracker.shared.track("MTLTexture.procedural", bytes: texBytes)
        let targetIndex = Int32(textures.count)
        textures.append(mtlTex)
        return targetIndex
    }

    func loadGPUFloatTexture(tex: Texture<Float>, textures: inout [MTLTexture], textureMap: inout [String: Int32], textureLoader: MTKTextureLoader) -> Int32 {
        var targetImgTex: ImageTexture<Float>? = nil
        if let imgTex = tex as? ImageTexture<Float> {
            targetImgTex = imgTex
        } else if let scaleTex = tex as? ScaleTexture<Float>, let imgTex = scaleTex.tex as? ImageTexture<Float> {
            targetImgTex = imgTex
        }

        guard let imgTex = targetImgTex else {
            // Bake procedural float texture to GPU as single-channel r8Unorm
            guard textures.count < Self.maxMaterialTextureSlots else {
                recordTextureUploadIssue(.materialTextureTableFull(kind: "procedural float", filename: String(describing: type(of: tex))))
                return -1
            }
            let texRes = 256
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: texRes * texRes)
            defer { ptr.deallocate() }
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0,0), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            for y in 0..<texRes {
                for x in 0..<texRes {
                    let u = Float(x) / Float(texRes)
                    let v = Float(y) / Float(texRes)
                    let si = dummySI
                    si.uv = (u, v)
                    let val = tex.evaluate(si: si)
                    ptr[y * texRes + x] = UInt8(min(max(val, 0), 1) * 255 + 0.5)
                }
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: texRes, height: texRes, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else {
                recordTextureUploadIssue(.textureAllocation("procedural float texture \(texRes)x\(texRes)"))
                return -1
            }
            let region = MTLRegionMake2D(0, 0, texRes, texRes)
            mtlTex.replace(region: region, mipmapLevel: 0, withBytes: ptr, bytesPerRow: texRes)
            diagnostics.log(.debug, "[TextureCache] Baked procedural float texture \(texRes)x\(texRes) as r8Unorm (\(texRes * texRes / 1024) KB)")
            let targetIndex = Int32(textures.count)
            textures.append(mtlTex)
            return targetIndex
        }

        if imgTex.mipmap.disableImageTextures {
            let dummySI = SurfaceInteraction(p: Point3f(0,0,0), n: Normal3f(0,0,1), wo: Vector3f(1,0,0), uv: (0.5,0.5), dpdu: Vector3f(1,0,0), dpdv: Vector3f(0,1,0), dndu: Normal3f(0,0,0), dndv: Normal3f(0,0,0), time: 0)
            let val = UInt8(min(max(tex.evaluate(si: dummySI), 0), 1) * 255 + 0.5)
            var byte = val
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let mtlTex = self.context.device.makeTexture(descriptor: desc) else {
                recordTextureUploadIssue(.textureAllocation("disabled image float fallback texture"))
                return -1
            }
            let region = MTLRegionMake2D(0, 0, 1, 1)
            mtlTex.replace(region: region, mipmapLevel: 0, withBytes: &byte, bytesPerRow: 1)
            let targetIndex = Int32(textures.count)
            textures.append(mtlTex)
            MemoryTracker.shared.track("MTLTexture.disabledImageFloat", bytes: 1)
            return targetIndex
        }

        let cacheKey = imgTex.filename + ":\(imgTex.mipmap.encoding):\(imgTex.channelHint.rawValue):\(Self.maxTextureSize)"
        if let existingTexIdx = textureMap[cacheKey] {
            return existingTexIdx
        }
        guard textures.count < Self.maxMaterialTextureSlots else {
            recordTextureUploadIssue(.materialTextureTableFull(kind: "float", filename: imgTex.filename))
            return -1
        }

        let cachedTex = GlobalMetalTextureCache.shared.texture(forKey: cacheKey)
        if let texMetal = cachedTex {
            let idx = Int32(textures.count)
            textures.append(texMetal)
            textureMap[cacheKey] = idx
            return idx
        } else {
            let url = URL(fileURLWithPath: imgTex.filename)
            let useSRGB = imgTex.mipmap.encoding.usesSRGBTextureSampling
            if let decoded = pbrtDecodedPNG(url: url, encoding: imgTex.mipmap.encoding),
               let scalar = makeLinearScalarTexture(decoded, label: imgTex.filename) {
                GlobalMetalTextureCache.shared.insert(scalar, forKey: cacheKey)
                let idx = Int32(textures.count)
                textures.append(scalar)
                textureMap[cacheKey] = idx
                MemoryTracker.shared.track("MTLTexture.floatDecoded", bytes: scalar.width * scalar.height * 2)
                diagnostics.log(.debug, "GPU float texture (decoded 16-bit or grey+alpha PNG) loaded: \(imgTex.filename)")
                return idx
            }
            do {
                if imgTex.channelHint == .alpha {
                    guard let image = decodeImageRGBA(url: url) else {
                        recordTextureUploadIssue(.imageTextureLoad(filename: imgTex.filename, reason: "could not decode alpha image"))
                        return -1
                    }
                    let width = image.width
                    let height = image.height
                    let alphaBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
                    defer { alphaBytes.deallocate() }
                    // The texture's encoding is linear unless the alpha channel is read the
                    // way pbrt-v4 reads it, through the image's colour encoding.
                    var decode = [UInt8](repeating: 0, count: 256)
                    for i in 0..<256 {
                        let v = Float(i) / 255.0
                        let linear: Float
                        switch imgTex.mipmap.encoding {
                        case .linear: linear = v
                        case .sRGB: linear = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                        case .gamma(let gamma): linear = pow(v, gamma)
                        }
                        decode[i] = UInt8(min(max(linear, 0), 1) * 255 + 0.5)
                    }
                    for y in 0..<height {
                        for x in 0..<width {
                            let src = y * image.bytesPerRow + x * 4
                            let dstY = height - 1 - y
                            alphaBytes[dstY * width + x] = decode[Int(image.data[src + 3])]
                        }
                    }
                    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
                    desc.usage = .shaderRead
                    desc.storageMode = .shared
                    guard let alphaTex = self.context.device.makeTexture(descriptor: desc) else {
                        recordTextureUploadIssue(.textureAllocation("alpha texture \(imgTex.filename) (\(width)x\(height))"))
                        return -1
                    }
                    let region = MTLRegionMake2D(0, 0, width, height)
                    alphaTex.replace(region: region, mipmapLevel: 0, withBytes: alphaBytes, bytesPerRow: width)
                    GlobalMetalTextureCache.shared.insert(alphaTex, forKey: cacheKey)
                    let idx = Int32(textures.count)
                    textures.append(alphaTex)
                    textureMap[cacheKey] = idx
                    MemoryTracker.shared.track("MTLTexture.alpha", bytes: width * height)
                    diagnostics.log(.debug, "GPU Alpha Texture loaded: \(imgTex.filename)")
                    return idx
                }
                var decodesOnCPU = imgTex.channelHint == .average
                // The texture loader only knows linear and sRGB; a gamma-encoded image
                // (greyscale ones included) is decoded here.
                if case .gamma = imgTex.mipmap.encoding { decodesOnCPU = true }
                if decodesOnCPU,
                   let averaged = makeChannelAverageTexture(url: url, encoding: imgTex.mipmap.encoding) {
                    // Coloured image used as a float texture: pbrt-v4 uses the mean of the
                    // linear R, G and B values, while the shaders read the first channel.
                    GlobalMetalTextureCache.shared.insert(averaged, forKey: cacheKey)
                    let idx = Int32(textures.count)
                    textures.append(averaged)
                    textureMap[cacheKey] = idx
                    MemoryTracker.shared.track("MTLTexture.floatAverage", bytes: averaged.width * averaged.height * 2)
                    diagnostics.log(.debug, "GPU float texture (RGB mean) loaded: \(imgTex.filename)")
                    return idx
                }
                let options: [MTKTextureLoader.Option: Any] = [
                    .generateMipmaps: true,
                    .SRGB: useSRGB,
                    .origin: MTKTextureLoader.Origin.bottomLeft
                ]
                let rawTex = try textureLoader.newTexture(URL: url, options: options)
                let texMetal = optimizeTexture(rawTex, srgb: useSRGB)
                GlobalMetalTextureCache.shared.insert(texMetal, forKey: cacheKey)
                let idx = Int32(textures.count)
                textures.append(texMetal)
                textureMap[cacheKey] = idx
                MemoryTracker.shared.track("MTLTexture.bump", bytes: texMetal.width * texMetal.height)
                diagnostics.log(.debug, "GPU Bump Texture loaded: \(imgTex.filename)")
                return idx
            } catch {
                if let decoded = decodeImageRGBA(url: url),
                   let texMetal = makeRGBA8TextureFromDecodedImage(decoded, srgb: useSRGB, label: imgTex.filename) {
                    GlobalMetalTextureCache.shared.insert(texMetal, forKey: cacheKey)
                    let idx = Int32(textures.count)
                    textures.append(texMetal)
                    textureMap[cacheKey] = idx
                    MemoryTracker.shared.track("MTLTexture.bump", bytes: texMetal.width * texMetal.height)
                    diagnostics.log(.debug, "GPU Bump Texture ImageIO fallback loaded: \(imgTex.filename)")
                    return idx
                }
                recordTextureUploadIssue(.imageTextureLoad(filename: imgTex.filename, reason: error.localizedDescription))
                return -1
            }
        }
    }

    /// Returns a default color for file-backed textures without triggering MIPMap load.
    /// For GPU rendering, the GPU texture will override the fallback albedo, so evaluating
    /// the CPU MIPMap is wasteful (and expensive for large textures).
    /// Evaluate a Spectrumf texture without triggering MIPMap file loads.
    /// File-backed textures return a default; only ConstantTexture and simple
    /// ScaleTexture chains are evaluated.
    func evaluateOrDefault(_ tex: Texture<Spectrumf>, si: SurfaceInteraction) -> simd_float3 {
        if let conductor = tex as? ConductorKFromReflectanceTexture,
           conductor.reflectance is ImageTexture<Spectrumf> || (conductor.reflectance as? ScaleTexture<Spectrumf>)?.tex is ImageTexture<Spectrumf> {
            // A neutral 0.5 reflectance gives k = 2. The GPU samples the actual
            // image at the hit, so preparing its fallback needs no CPU decode.
            return SIMD3(repeating: 2)
        }
        if tex is ImageTexture<Spectrumf> { return simd_float3(0.5, 0.5, 0.5) }
        if let st = tex as? ScaleTexture<Spectrumf>, st.tex is ImageTexture<Spectrumf> {
            return simd_float3(0.5, 0.5, 0.5)
        }
        return tex.evaluate(si: si).toSIMD3()
    }

    func clampAlbedo(_ value: simd_float3) -> simd_float3 {
        simd_float3(
            min(max(value.x, 0.0), 1.0),
            min(max(value.y, 0.0), 1.0),
            min(max(value.z, 0.0), 1.0)
        )
    }

    /// Evaluate a Float texture without triggering MIPMap file loads.
    /// Returns `defaultValue` for any file-backed texture tree.
    func evaluateFloatOrDefault(_ tex: Texture<Float>, si: SurfaceInteraction, defaultValue: Float = 0.5) -> Float {
        if tex is ImageTexture<Float> { return defaultValue }
        if let st = tex as? ScaleTexture<Float> {
            if st.tex is ImageTexture<Float> || st.scale is ImageTexture<Float> { return defaultValue }
        }
        return tex.evaluate(si: si)
    }

    func collectSpectrumImageTextureKeys(_ tex: Texture<Spectrumf>, into keys: inout Set<String>) {
        if let img = tex as? ImageTexture<Spectrumf> {
            keys.insert("\(img.filename):\(img.mipmap.encoding)")
        } else if let scale = tex as? ScaleTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(scale.tex, into: &keys)
            collectSpectrumImageTextureKeys(scale.scale, into: &keys)
        } else if let invert = tex as? InvertSpectrumTexture {
            collectSpectrumImageTextureKeys(invert.tex, into: &keys)
        } else if let mix = tex as? MixTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(mix.tex1, into: &keys)
            collectSpectrumImageTextureKeys(mix.tex2, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        } else if let conductor = tex as? ConductorKFromReflectanceTexture {
            collectSpectrumImageTextureKeys(conductor.reflectance, into: &keys)
        } else if let transform = tex as? TransformTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(transform.tex, into: &keys)
        } else if let directionMix = tex as? DirectionMixTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(directionMix.tex1, into: &keys)
            collectSpectrumImageTextureKeys(directionMix.tex2, into: &keys)
        } else if let checker = tex as? CheckerboardTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(checker.tex1, into: &keys)
            collectSpectrumImageTextureKeys(checker.tex2, into: &keys)
        } else if let checker = tex as? Checkerboard3DTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(checker.tex1, into: &keys)
            collectSpectrumImageTextureKeys(checker.tex2, into: &keys)
        } else if let dots = tex as? DotsTexture<Spectrumf> {
            collectSpectrumImageTextureKeys(dots.inside, into: &keys)
            collectSpectrumImageTextureKeys(dots.outside, into: &keys)
        }
    }

    func collectFloatImageTextureKeys(_ tex: Texture<Float>, into keys: inout Set<String>) {
        if let img = tex as? ImageTexture<Float> {
            keys.insert("\(img.filename):\(img.mipmap.encoding):\(img.channelHint.rawValue)")
        } else if let scale = tex as? ScaleTexture<Float> {
            collectFloatImageTextureKeys(scale.tex, into: &keys)
            collectFloatImageTextureKeys(scale.scale, into: &keys)
        } else if let invert = tex as? InvertFloatTexture {
            collectFloatImageTextureKeys(invert.tex, into: &keys)
        } else if let mix = tex as? MixTexture<Float> {
            collectFloatImageTextureKeys(mix.tex1, into: &keys)
            collectFloatImageTextureKeys(mix.tex2, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        } else if let transform = tex as? TransformTexture<Float> {
            collectFloatImageTextureKeys(transform.tex, into: &keys)
        } else if let directionMix = tex as? DirectionMixTexture<Float> {
            collectFloatImageTextureKeys(directionMix.tex1, into: &keys)
            collectFloatImageTextureKeys(directionMix.tex2, into: &keys)
        } else if let checker = tex as? CheckerboardTexture<Float> {
            collectFloatImageTextureKeys(checker.tex1, into: &keys)
            collectFloatImageTextureKeys(checker.tex2, into: &keys)
        } else if let checker = tex as? Checkerboard3DTexture<Float> {
            collectFloatImageTextureKeys(checker.tex1, into: &keys)
            collectFloatImageTextureKeys(checker.tex2, into: &keys)
        } else if let dots = tex as? DotsTexture<Float> {
            collectFloatImageTextureKeys(dots.inside, into: &keys)
            collectFloatImageTextureKeys(dots.outside, into: &keys)
        }
    }

    func collectMaterialImageTextureKeys(_ mat: Material, visited: inout Set<ObjectIdentifier>, into keys: inout Set<String>) {
        let id = ObjectIdentifier(mat)
        if visited.contains(id) { return }
        visited.insert(id)

        if let displacement = mat.displacement { collectFloatImageTextureKeys(displacement, into: &keys) }
        if let alpha = mat.alphaTexture { collectFloatImageTextureKeys(alpha, into: &keys) }
        if let normal = MaterialNormalMapStore.texture(for: mat) { collectSpectrumImageTextureKeys(normal, into: &keys) }

        if let matte = mat as? MatteMaterial {
            collectSpectrumImageTextureKeys(matte.kd, into: &keys)
            collectFloatImageTextureKeys(matte.sigma, into: &keys)
        } else if let plastic = mat as? PlasticMaterial {
            collectSpectrumImageTextureKeys(plastic.kd, into: &keys)
            collectSpectrumImageTextureKeys(plastic.ks, into: &keys)
            collectFloatImageTextureKeys(plastic.roughness, into: &keys)
        } else if let mirror = mat as? MirrorMaterial {
            collectSpectrumImageTextureKeys(mirror.kr, into: &keys)
        } else if let glass = mat as? GlassMaterial {
            collectSpectrumImageTextureKeys(glass.kr, into: &keys)
            collectSpectrumImageTextureKeys(glass.kt, into: &keys)
            collectFloatImageTextureKeys(glass.uRoughness, into: &keys)
            collectFloatImageTextureKeys(glass.vRoughness, into: &keys)
            collectFloatImageTextureKeys(glass.index, into: &keys)
            if let etaSpectrum = glass.etaSpectrum { collectSpectrumImageTextureKeys(etaSpectrum, into: &keys) }
        } else if let thin = mat as? ThinDielectricMaterial {
            collectFloatImageTextureKeys(thin.index, into: &keys)
        } else if let metal = mat as? MetalMaterial {
            collectSpectrumImageTextureKeys(metal.eta, into: &keys)
            collectSpectrumImageTextureKeys(metal.k, into: &keys)
            collectFloatImageTextureKeys(metal.uRoughness, into: &keys)
            collectFloatImageTextureKeys(metal.vRoughness, into: &keys)
        } else if let coatedDiffuse = mat as? CoatedDiffuseMaterial {
            collectSpectrumImageTextureKeys(coatedDiffuse.reflectance, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.uRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.vRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.thickness, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.eta, into: &keys)
            collectSpectrumImageTextureKeys(coatedDiffuse.albedo, into: &keys)
            collectFloatImageTextureKeys(coatedDiffuse.g, into: &keys)
        } else if let coatedConductor = mat as? CoatedConductorMaterial {
            collectSpectrumImageTextureKeys(coatedConductor.conductorEta, into: &keys)
            collectSpectrumImageTextureKeys(coatedConductor.conductorK, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.conductorURoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.conductorVRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceURoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceVRoughness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.thickness, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.interfaceEta, into: &keys)
            collectSpectrumImageTextureKeys(coatedConductor.albedo, into: &keys)
            collectFloatImageTextureKeys(coatedConductor.g, into: &keys)
        } else if let subsurface = mat as? SubsurfaceMaterial {
            collectSpectrumImageTextureKeys(subsurface.reflectance, into: &keys)
            collectSpectrumImageTextureKeys(subsurface.mfp, into: &keys)
            collectFloatImageTextureKeys(subsurface.eta, into: &keys)
            collectFloatImageTextureKeys(subsurface.uRoughness, into: &keys)
            collectFloatImageTextureKeys(subsurface.vRoughness, into: &keys)
        } else if let diffuseTransmission = mat as? DiffuseTransmissionMaterial {
            collectSpectrumImageTextureKeys(diffuseTransmission.reflectance, into: &keys)
            collectSpectrumImageTextureKeys(diffuseTransmission.transmittance, into: &keys)
            collectFloatImageTextureKeys(diffuseTransmission.scale, into: &keys)
        } else if let hair = mat as? HairMaterial {
            if let sigmaA = hair.sigmaA { collectSpectrumImageTextureKeys(sigmaA, into: &keys) }
            if let color = hair.color { collectSpectrumImageTextureKeys(color, into: &keys) }
            if let eumelanin = hair.eumelanin { collectFloatImageTextureKeys(eumelanin, into: &keys) }
            if let pheomelanin = hair.pheomelanin { collectFloatImageTextureKeys(pheomelanin, into: &keys) }
            collectFloatImageTextureKeys(hair.eta, into: &keys)
            collectFloatImageTextureKeys(hair.betaM, into: &keys)
            collectFloatImageTextureKeys(hair.betaN, into: &keys)
            collectFloatImageTextureKeys(hair.alpha, into: &keys)
        } else if let mix = mat as? MixMaterial {
            collectMaterialImageTextureKeys(mix.m1, visited: &visited, into: &keys)
            collectMaterialImageTextureKeys(mix.m2, visited: &visited, into: &keys)
            collectFloatImageTextureKeys(mix.amount, into: &keys)
        }
    }

    func collectSceneImageTextureKeys(_ primitive: Primitive, visitedMaterials: inout Set<ObjectIdentifier>, into keys: inout Set<String>) {
        if let aggregate = primitive as? SimpleAggregate {
            for p in aggregate.primitives {
                collectSceneImageTextureKeys(p, visitedMaterials: &visitedMaterials, into: &keys)
            }
        } else if let bvh = primitive as? BVHAccel {
            for p in bvh.primitives {
                collectSceneImageTextureKeys(p, visitedMaterials: &visitedMaterials, into: &keys)
            }
        } else if let instance = primitive as? InstancePrimitive {
            collectSceneImageTextureKeys(instance.prototype, visitedMaterials: &visitedMaterials, into: &keys)
        } else if let mesh = primitive as? MeshPrimitive {
            if let mat = mesh.material {
                collectMaterialImageTextureKeys(mat, visited: &visitedMaterials, into: &keys)
            }
        } else if let geo = primitive as? GeometricPrimitive {
            if let mat = geo.material {
                collectMaterialImageTextureKeys(mat, visited: &visitedMaterials, into: &keys)
            }
        }
    }


}
