import Foundation
import RealModule
import Testing

// Route distances come from `CLLocation.distance(from:)` through
// `GeoDistance`. Its results depend on what other threads are measuring at the
// same moment: serial calls are reproducible, concurrent ones are not.
// Swift Testing runs tests in parallel, so a test that compares two distance
// computations, or one computation with a fixed value, needs a tolerance.
// Numeric tolerance is supplied by swift-numerics' `isApproximatelyEqual`;
// each call site states the largest difference measured for its quantity under
// concurrent load and the tolerance chosen just above it.

/// Expects two values to encode the same JSON fields. A number under a key in
/// `toleratedFields` must be within `relativeTolerance` of the larger
/// magnitude; every other value, numbers included, must be equal.
func expectApproximatelyEqualFields<Value: Encodable>(
    _ actual: Value,
    _ expected: Value,
    toleratedFields: Set<String>,
    relativeTolerance: Double,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let actualJSON = try JSONSerialization.jsonObject(with: encoder.encode(actual), options: [.fragmentsAllowed])
    let expectedJSON = try JSONSerialization.jsonObject(with: encoder.encode(expected), options: [.fragmentsAllowed])
    compareJSON(
        actualJSON, expectedJSON, path: "$", key: nil,
        toleratedFields: toleratedFields, relativeTolerance: relativeTolerance, sourceLocation: sourceLocation
    )
}

private func compareJSON(
    _ actual: Any,
    _ expected: Any,
    path: String,
    key: String?,
    toleratedFields: Set<String>,
    relativeTolerance: Double,
    sourceLocation: SourceLocation
) {
    if let actual = actual as? [String: Any], let expected = expected as? [String: Any] {
        #expect(actual.keys.sorted() == expected.keys.sorted(), "\(path) keys", sourceLocation: sourceLocation)
        for key in actual.keys.sorted() {
            guard let actualValue = actual[key], let expectedValue = expected[key] else { continue }
            compareJSON(
                actualValue, expectedValue, path: "\(path).\(key)", key: key,
                toleratedFields: toleratedFields, relativeTolerance: relativeTolerance, sourceLocation: sourceLocation
            )
        }
    } else if let actual = actual as? [Any], let expected = expected as? [Any] {
        guard actual.count == expected.count else {
            Issue.record("\(path): \(actual.count) elements, expected \(expected.count)", sourceLocation: sourceLocation)
            return
        }
        for (index, (actualValue, expectedValue)) in zip(actual, expected).enumerated() {
            compareJSON(
                actualValue, expectedValue, path: "\(path)[\(index)]", key: key,
                toleratedFields: toleratedFields, relativeTolerance: relativeTolerance, sourceLocation: sourceLocation
            )
        }
    } else if let actual = actual as? NSNumber, let expected = expected as? NSNumber,
              CFGetTypeID(actual) != CFBooleanGetTypeID(), CFGetTypeID(expected) != CFBooleanGetTypeID() {
        let value = actual.doubleValue
        let reference = expected.doubleValue
        let tolerance = key.map(toleratedFields.contains) == true ? relativeTolerance : 0
        #expect(
            value.isApproximatelyEqual(to: reference, relativeTolerance: tolerance),
            "\(path): \(value), expected \(reference)",
            sourceLocation: sourceLocation
        )
    } else {
        #expect("\(actual)" == "\(expected)", "\(path)", sourceLocation: sourceLocation)
    }
}
