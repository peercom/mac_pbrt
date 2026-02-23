import Foundation

let nan = Float.nan
var r = 1.0 - exp(-nan * 1.0)
r = pow(max(0, r), 1.0 / 2.2)
let outputR = UInt8(max(0, min(255, r * 255)))

print("Output R: \(outputR)")

let inf = Float.infinity
var r2 = 1.0 - exp(-inf * 1.0)
r2 = pow(max(0, r2), 1.0 / 2.2)
let outputR2 = UInt8(max(0, min(255, r2 * 255)))
print("Output R inf: \(outputR2)")
