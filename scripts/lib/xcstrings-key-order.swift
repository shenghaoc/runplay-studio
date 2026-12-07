// Reads a JSON array of String Catalog keys on stdin and prints it sorted the
// way the Xcode IDE orders the top-level "strings" of an .xcstrings file:
// Foundation's localizedStandardCompare. Python has no equivalent, so
// scripts/check-localization.py runs this with `xcrun swift` for --update.
import Foundation

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let keys = try JSONSerialization.jsonObject(with: input) as? [String] else {
    FileHandle.standardError.write(Data("expected a JSON array of strings\n".utf8))
    exit(1)
}
let sorted = keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
let output = try JSONSerialization.data(withJSONObject: sorted)
FileHandle.standardOutput.write(output)
