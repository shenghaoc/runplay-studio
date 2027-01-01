import Foundation
import ZIPFoundation

/// Reads a ZIP within the limits of an archive policy. Every import that reads
/// activity files from a ZIP uses it. It never extracts a file to disk.
struct WorkoutArchiveReader: Sendable {
    let policy: WorkoutArchiveSecurityPolicy

    /// Opens a local archive that is within the archive size limit.
    func openArchive(at url: URL) throws -> Archive {
        // Reject non-local URLs before any filesystem access or ZIP open.
        guard url.isFileURL else {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Only local file URLs are supported")
            )
        }

        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if Int64(fileSize) > policy.maxArchiveFileBytes {
            throw WorkoutArchiveError.archiveTooLarge
        }

        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
    }

    /// The entries of an opened archive by path, from one pass over it.
    typealias EntryIndex = WorkoutArchivePathValidator.PathIndex<Entry>

    func entryIndex(of archive: Archive) throws -> EntryIndex {
        var entries: [(path: String, value: Entry)] = []
        // A repeated path stays in the index, which marks it ambiguous
        // rather than resolving it to an arbitrary entry.
        try forEachFile(in: archive) { entries.append(($0, $1)) }
        return EntryIndex(entries: entries)
    }

    /// Visits the regular files of an archive that have a safe path, with that
    /// path. Junk, media and nested archives are left out. Each visited entry
    /// has declared sizes within `Int64`.
    func forEachFile(in archive: Archive, _ visit: (String, Entry) -> Void) throws {
        var entryCount = 0
        for entry in archive {
            entryCount += 1
            if entryCount > policy.maxEntryCount {
                throw WorkoutArchiveError.tooManyEntries
            }
            if entryCount % policy.cancellationCheckStride == 0 {
                try Task.checkCancellation()
            }
            // Directories, symlinks and special types are never read.
            guard entry.type == .file,
                  case .valid(let normalized) = WorkoutArchivePathValidator.validate(
                    entry.path,
                    maxLength: policy.maxPathLength
                  ),
                  !WorkoutArchivePathValidator.shouldIgnore(normalized),
                  // Nested zip is never extracted.
                  !normalized.lowercased().hasSuffix(".zip")
            else {
                continue
            }
            guard entry.compressedSize <= UInt64(Int64.max) else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry compressed size exceeds the supported limit")
                )
            }
            guard entry.uncompressedSize <= UInt64(Int64.max) else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry uncompressed size exceeds the supported limit")
                )
            }
            visit(normalized, entry)
        }
    }

    /// The bytes of the entry at a path, within the per-entry limits: the
    /// declared sizes, the compression ratio, the bytes actually extracted
    /// and the checksum.
    func readEntry(
        path: String,
        archive: Archive,
        index: EntryIndex,
        maxUncompressed: Int
    ) throws -> Data {
        guard let entry = index.value(at: path) else {
            throw WorkoutArchiveError.cannotOpenArchive(coreLocalized("Entry not found: \(path)"))
        }

        let compressed = Int64(entry.compressedSize)
        let uncompressed = Int64(entry.uncompressedSize)
        if compressed > policy.maxCompressedEntryBytes {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds compressed size limit")
            )
        }
        if uncompressed > Int64(maxUncompressed) {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds uncompressed size limit")
            )
        }
        if compressed > 0, uncompressed > 0 {
            let ratio = Double(uncompressed) / Double(compressed)
            if ratio > policy.maxCompressionRatio {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry compression ratio exceeds limit")
                )
            }
        }

        var data = Data()
        let reserve = min(maxUncompressed, max(Int(uncompressed), 0))
        if reserve > 0 {
            data.reserveCapacity(reserve)
        }
        // Bound growth even if declared uncompressed size is understated.
        do {
            let checksum = try archive.extract(entry, bufferSize: 65_536, skipCRC32: false) { chunk in
                guard data.count <= maxUncompressed,
                      chunk.count <= maxUncompressed - data.count
                else {
                    throw WorkoutArchiveError.cannotOpenArchive(
                        coreLocalized("Entry exceeds uncompressed size limit")
                    )
                }
                data.append(chunk)
            }
            guard checksum == entry.checksum else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry checksum does not match")
                )
            }
        } catch let error as WorkoutArchiveError {
            throw error
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
        if data.count > maxUncompressed {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds uncompressed size limit")
            )
        }
        return data
    }
}
