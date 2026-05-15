import Foundation
import XCTest

enum ShaderSourceTestSupport {
    static var projectRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.lastPathComponent != "Tests" {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url.deletingLastPathComponent()
    }

    static func shaderSource(relativePath: String) throws -> String {
        let url = projectRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func kernelDeclaration(named name: String, in source: String) throws -> String {
        guard let start = source.range(of: "kernel void \(name)(") else {
            throw XCTSkip("Missing Metal kernel named \(name)")
        }
        guard let bodyStart = source[start.lowerBound...].firstIndex(of: "{") else {
            throw XCTSkip("Missing body for Metal kernel named \(name)")
        }
        return String(source[start.lowerBound..<bodyStart])
    }

    static func argumentBindings(kind: String, kernelName: String, in source: String) throws -> [String: Int] {
        let declaration = try kernelDeclaration(named: kernelName, in: source)
        let pattern = #"([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[[^\]]+\])?\s*\[\[\s*\#(kind)\((\d+)\)\s*\]\]"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(declaration.startIndex..<declaration.endIndex, in: declaration)
        var bindings: [String: Int] = [:]
        for match in regex.matches(in: declaration, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: declaration),
                  let indexRange = Range(match.range(at: 2), in: declaration),
                  let index = Int(declaration[indexRange]) else {
                continue
            }
            bindings[String(declaration[nameRange])] = index
        }
        return bindings
    }
}
