import Foundation
import Testing
@testable import RunPlayCore

@Suite final class WorkoutImportServiceTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportServiceTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeWorkoutJSON(name: String = "Test Run") throws -> URL {
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .json,
            routePoints: [
                RoutePoint(
                    timestamp: Date(timeIntervalSince1970: 1_000_000),
                    latitude: 37.0,
                    longitude: -122.0,
                    altitudeMeters: 100,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: Date(timeIntervalSince1970: 1_000_300),
                    latitude: 37.001,
                    longitude: -122.001,
                    altitudeMeters: 105,
                    distanceFromStartMeters: 150,
                    elapsedSeconds: 300
                )
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("\(name).json")
        try encoder.encode(workout).write(to: url, options: .atomic)
        return url
    }

    // MARK: - Tests

    @Test func testSuccessfulImport() async throws {
        let url = try makeWorkoutJSON(name: "Import Test")
        let service = WorkoutImportService()

        let workout = try await service.importWorkout(from: url)

        #expect(workout.metadata.name == "Import Test")
        #expect(workout.routePoints.count == 2)
    }

    @Test func testParseFailurePropagates() async throws {
        let url = tempDir.appendingPathComponent("nonexistent.json")
        let service = WorkoutImportService()

        let error = await #expect(throws: WorkoutImportError.self) {
            _ = try await service.importWorkout(from: url)
        }
        guard case .fileNotFound = try #require(error) else {
            Issue.record("Expected the importer's fileNotFound error, got \(String(describing: error))")
            return
        }
    }
}
