import Foundation
import ImageIO

let types = CGImageDestinationCopyTypeIdentifiers() as! [String]
if types.contains("public.openexr-image") {
    print("EXR is supported for writing")
} else {
    print("EXR is NOT supported for writing")
    for t in types { print("  \(t)") }
}
