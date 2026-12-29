import CoreTransferable
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import RunPlayStudio

/// What another app gets from a dragged video.
@Suite struct DraggedReplayVideoTests {
    @Test func testADraggedVideoOffersItsFileAndThenStaysOnDisk() async throws {
        let folder = TemporaryReplayVideo.newFolder(in: FileManager.default.temporaryDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("run-replay.mp4")
        try Data("video".utf8).write(to: url)
        let video = TemporaryReplayVideo(url: url)

        let shared = NSItemProvider()
        shared.register(SharedReplayVideo(video: video))
        #expect(shared.registeredTypeIdentifiers == [UTType.mpeg4Movie.identifier])
        let dragged = NSItemProvider()
        dragged.register(DraggedReplayVideo(video: video))
        #expect(dragged.registeredTypeIdentifiers
            == [UTType.mpeg4Movie, .url, .fileURL].map(\.identifier))
        #expect(dragged.suggestedName == "run-replay")

        let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            _ = dragged.loadDataRepresentation(for: .fileURL) { data, error in
                continuation.resume(with: Result { try data ?? { throw error ?? CocoaError(.fileReadUnknown) }() })
            }
        }
        #expect(URL(dataRepresentation: data, relativeTo: nil)?.lastPathComponent == "run-replay.mp4")
        video.discard()
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
