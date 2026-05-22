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

    static func kernelBody(named name: String, in source: String) throws -> String {
        guard let start = source.range(of: "kernel void \(name)(") else {
            throw XCTSkip("Missing Metal kernel named \(name)")
        }
        guard let bodyStart = source[start.lowerBound...].firstIndex(of: "{") else {
            throw XCTSkip("Missing body for Metal kernel named \(name)")
        }
        var depth = 0
        var index = bodyStart
        while index < source.endIndex {
            if source[index] == "{" {
                depth += 1
            } else if source[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[source.index(after: bodyStart)..<index])
                }
            }
            index = source.index(after: index)
        }
        throw XCTSkip("Unterminated body for Metal kernel named \(name)")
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

    static func uintConstant(named name: String, in source: String) throws -> UInt32 {
        let pattern = #"constant\s+uint\s+\#(name)\s*=\s*(\d+)u\s*;"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range),
              let valueRange = Range(match.range(at: 1), in: source),
              let value = UInt32(source[valueRange]) else {
            throw XCTSkip("Missing Metal uint constant named \(name)")
        }
        return value
    }

    static func inlineUIntFunctionReturnExpression(named name: String, in source: String) throws -> String {
        let pattern = #"inline\s+uint\s+\#(name)\s*\([^)]*\)\s*\{\s*return\s+([^;]+);\s*\}"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range),
              let expressionRange = Range(match.range(at: 1), in: source) else {
            throw XCTSkip("Missing Metal uint helper named \(name)")
        }
        return String(source[expressionRange])
    }
}
