import Foundation

let totalSamples: Float = 65.0
let radiance: Float = 0.5 // example
let w = totalSamples
let color_x = radiance * totalSamples // since we accumulate
let invW = w > 0 ? (1.0 / w) : 1.0
let avgColor = color_x * invW

var pixels = 0.0
var weights = 0.0

pixels += Double(avgColor * w)
weights += Double(w)

let normalizedPixel = weights > 0 ? (pixels * (1.0 / weights)) : pixels

print("normalizedPixel: \(normalizedPixel)")
