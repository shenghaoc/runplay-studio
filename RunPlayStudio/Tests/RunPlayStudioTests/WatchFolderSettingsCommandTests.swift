import SwiftUI
import XCTest
@testable import RunPlayStudio

@MainActor
final class WatchFolderSettingsCommandTests: XCTestCase {
    func testOpeningWatchFolderSettingsSelectsDestinationBeforeOpeningFromAnotherTab() {
        var tab = StudioSettingsTab.elevation
        var tabWhenOpened: StudioSettingsTab?
        WorkoutViewCommands.openWatchFolderSettings(
            selection: Binding(get: { tab }, set: { tab = $0 })
        ) {
            tabWhenOpened = tab
        }

        XCTAssertEqual(tabWhenOpened, .watchFolders)
        XCTAssertEqual(tab, .watchFolders)
    }

    /// Each removal button names its folder, so two watched folders do not
    /// share one spoken "Remove Folder" name.
    func testRemoveFolderAccessibilityLabelNamesTheFolderInEveryLanguage() {
        let expected: [(String, String)] = [
            ("en_US", "Remove Long Runs"),
            ("zh-Hans_CN", "移除 Long Runs"),
            ("zh-Hant_TW", "移除 Long Runs"),
        ]
        for (identifier, label) in expected {
            XCTAssertEqual(
                WatchFolderSettingsView.removeFolderAccessibilityLabel(
                    for: "Long Runs",
                    locale: Locale(identifier: identifier)
                ),
                label,
                identifier
            )
        }
        XCTAssertNotEqual(
            WatchFolderSettingsView.removeFolderAccessibilityLabel(for: "Long Runs"),
            WatchFolderSettingsView.removeFolderAccessibilityLabel(for: "Races")
        )
    }

    /// Issue #180: while master pause is on, every row says that all watching
    /// is paused, whatever the folder's own choice. With master pause off, a
    /// folder paused on its own reads "Paused", and a paused folder never
    /// reads as unavailable.
    func testFolderStatusNamesMasterPauseSeparatelyFromFolderPause() {
        let cases: [(master: Bool, folder: Bool, unavailable: Bool, expected: String)] = [
            // Master pause outranks the folder's own pause.
            (true, true, false, "Paused (all watching paused)"),
            // Master pause outranks unavailability.
            (true, false, true, "Paused (all watching paused)"),
            // A folder's own pause outranks unavailability.
            (false, true, true, "Paused"),
            // Unavailable alone.
            (false, false, true, "Unavailable — watching resumes if it returns"),
            // None of the three.
            (false, false, false, "Watching"),
        ]
        let english = Locale(identifier: "en_US")
        for item in cases {
            XCTAssertEqual(
                WatchFolderSettingsView.folderStatusText(
                    masterPaused: item.master,
                    folderPaused: item.folder,
                    unavailable: item.unavailable,
                    locale: english
                ),
                item.expected,
                "master \(item.master), folder \(item.folder), unavailable \(item.unavailable)"
            )
        }
        let translated: [(String, String)] = [
            ("zh-Hans_CN", "已暂停（所有监视已暂停）"),
            ("zh-Hant_TW", "已暫停（所有監視已暫停）"),
        ]
        for (identifier, text) in translated {
            XCTAssertEqual(
                WatchFolderSettingsView.folderStatusText(
                    masterPaused: true,
                    folderPaused: false,
                    unavailable: false,
                    locale: Locale(identifier: identifier)
                ),
                text,
                identifier
            )
        }
    }

    /// Issue #181: the row shows the folder's location, and its explicit
    /// accessibility label replaces what the children would say, so the
    /// spoken label must carry the location too.
    func testSpokenFolderStatusIncludesTheShownLocation() {
        XCTAssertEqual(
            WatchFolderSettingsView.spokenFolderStatus(
                displayName: "Activities",
                status: "Watching",
                location: "/Volumes/GARMIN/Activities"
            ),
            "Activities, Watching, /Volumes/GARMIN/Activities"
        )
        XCTAssertEqual(
            WatchFolderSettingsView.spokenFolderStatus(displayName: "Activities", status: "Watching", location: nil),
            "Activities, Watching"
        )
        let home = NSHomeDirectory()
        XCTAssertEqual(
            WatchFolderSettingsView.displayedLocation(home + "/Garmin/Activities"),
            "~/Garmin/Activities"
        )
    }
}
