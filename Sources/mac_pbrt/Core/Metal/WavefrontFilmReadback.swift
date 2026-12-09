import Metal
import Foundation
import simd

extension WavefrontIntegrator {
    func readBackToFilm(pixelBuffer: MTLBuffer,
                                res: (x: Int, y: Int),
                                currentSamples: Int,
                                rawPixelAccum: inout [simd_float3],
                                filmPixelAccum: inout [simd_float3]) {
        let pixelPtr = pixelBuffer.contents().assumingMemoryBound(to: GPU_FilmPixel.self)
        let totalSamplesFloat = Float(currentSamples)
        if rawPixelAccum.isEmpty && !diagnostics.allows(.trace) {
            // The common unclamped path needs neither history nor per-pixel
            // diagnostic statistics. Keep that decision outside the pixel loop.
            for y in 0..<res.y {
                for x in 0..<res.x {
                    let color = pixelPtr[y * res.x + x].color
                    film.setPixel(x: x, y: y,
                                  L: Spectrumf(values: [color.x, color.y, color.z, 1]),
                                  weight: totalSamplesFloat)
                }
            }
            return
        }
        let invW = totalSamplesFloat > 0.0 ? (1.0 / totalSamplesFloat) : 1.0
        let clampParameters = filmClampParameters()
        
        var globalRadianceSum: Float = 0.0
        var maxBrightness: Float = 0.0
        var hotPixels = 0
        var midPixels = 0
        var darkPixels = 0
        
        for y in 0..<res.y {
            for x in 0..<res.x {
                let idx = y * res.x + x
                let gpuPixel = pixelPtr[idx]
                let rawAccum = simd_float3(gpuPixel.color.x, gpuPixel.color.y, gpuPixel.color.z)
                let filmAccum: simd_float3
                if rawPixelAccum.isEmpty {
                    // No clamping/denoising: the GPU already holds the exact sum.
                    filmAccum = rawAccum
                } else {
                    let sampleContribution = rawAccum - rawPixelAccum[idx]
                    rawPixelAccum[idx] = rawAccum
                    filmPixelAccum[idx] += clampMaxComponent(sampleContribution, clampParameters: clampParameters)
                    filmAccum = filmPixelAccum[idx]
                }
                
                let sumColor = Spectrumf(values: [
                    filmAccum.x,
                    filmAccum.y,
                    filmAccum.z,
                    1.0
                ])
                let avgColor = Spectrumf(values: [
                    filmAccum.x * invW,
                    filmAccum.y * invW,
                    filmAccum.z * invW,
                    1.0
                ])
                
                let brightness = (avgColor.values[0] + avgColor.values[1] + avgColor.values[2]) / 3.0
                globalRadianceSum += brightness
                
                if brightness > maxBrightness {
                    maxBrightness = brightness
                }
                
                if brightness > 1.0 { hotPixels += 1 }
                else if brightness > 0.2 { midPixels += 1 }
                else { darkPixels += 1 }
                
                // Keep raw accumulated radiance in Film storage and use sample count as weight.
                // This mirrors PBRT-style film semantics more closely than writing pre-averaged RGB.
                film.setPixel(x: x, y: y, L: sumColor, weight: totalSamplesFloat)
            }
        }
        
        if diagnostics.allows(.trace) {
            let finalAvg = globalRadianceSum / Float(res.x * res.y)
            let cx = res.x / 2, cy = res.y / 2
            let centerIdx = cy * res.x + cx
            let cpx = pixelPtr[centerIdx]
            let centerFilm = filmPixelAccum.isEmpty ? simd_float3(cpx.color.x, cpx.color.y, cpx.color.z) : filmPixelAccum[centerIdx]
            diagnostics.log(.trace, "[DIAG] Sample \(currentSamples): center[\(cx),\(cy)] raw=(\(cpx.color.x), \(cpx.color.y), \(cpx.color.z), w=\(cpx.color.w)) filmAccum=(\(centerFilm.x), \(centerFilm.y), \(centerFilm.z)) avg=(\(centerFilm.x/Float(currentSamples)), \(centerFilm.y/Float(currentSamples)), \(centerFilm.z/Float(currentSamples)))")
            diagnostics.log(.trace, "GLOBAL INSTRUMENTATION [Sample \(currentSamples)]: Average Screen Brightness = \(finalAvg) | PEAK BRIGHTNESS = \(maxBrightness) | Pixels(Hot/Mid/Dark) = \(hotPixels)/\(midPixels)/\(darkPixels)")
        }
    }

    func filmClampParameters() -> FilmClampParameters {
        let fallback = simd_float3x3(rows: [
            simd_float3(3.2406, -1.5372, -0.4986),
            simd_float3(-0.9689, 1.8758, 0.0415),
            simd_float3(0.0557, -0.2040, 1.0570)
        ])
        guard let rgb2specDataBuffer else {
            return FilmClampParameters(maxComponentValue: 0.0,
                                       outputFromSensor: fallback,
                                       sensorFromOutput: fallback.inverse)
        }
        let index = Self.sensorParamBase + Self.sensorMaxComponentOffset
        guard rgb2specDataBuffer.length >= (index + 1) * MemoryLayout<Float>.stride else {
            return FilmClampParameters(maxComponentValue: 0.0,
                                       outputFromSensor: fallback,
                                       sensorFromOutput: fallback.inverse)
        }
        let ptr = rgb2specDataBuffer.contents().assumingMemoryBound(to: Float.self)
        let matrix: simd_float3x3
        if rgb2specDataBuffer.length >= (Self.sensorParamBase + 10) * MemoryLayout<Float>.stride {
            matrix = simd_float3x3(rows: [
                simd_float3(ptr[Self.sensorParamBase + 1], ptr[Self.sensorParamBase + 2], ptr[Self.sensorParamBase + 3]),
                simd_float3(ptr[Self.sensorParamBase + 4], ptr[Self.sensorParamBase + 5], ptr[Self.sensorParamBase + 6]),
                simd_float3(ptr[Self.sensorParamBase + 7], ptr[Self.sensorParamBase + 8], ptr[Self.sensorParamBase + 9])
            ])
        } else {
            matrix = fallback
        }
        return FilmClampParameters(maxComponentValue: ptr[index],
                                   outputFromSensor: matrix,
                                   sensorFromOutput: matrix.inverse)
    }

    func clampMaxComponent(_ rgbIn: simd_float3, clampParameters: FilmClampParameters) -> simd_float3 {
        guard clampParameters.maxComponentValue > 0.0 else { return rgbIn }
        var sensorRGB = clampParameters.sensorFromOutput * rgbIn
        let m = max(sensorRGB.x, max(sensorRGB.y, sensorRGB.z))
        if m > clampParameters.maxComponentValue {
            sensorRGB *= clampParameters.maxComponentValue / max(m, 1e-8)
        }
        return clampParameters.outputFromSensor * sensorRGB
    }


}
