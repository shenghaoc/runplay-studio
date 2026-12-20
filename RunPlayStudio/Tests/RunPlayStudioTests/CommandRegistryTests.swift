import RunPlayCore
@testable import RunPlayStudio
import SwiftUI
import Testing

@Suite struct CommandRegistryTests {

    @Test func testNoDuplicateGlobalShortcuts() {
        let duplicates = CommandRegistry.duplicateGlobalShortcuts()
        #expect(
            duplicates.isEmpty,
            "Duplicate global shortcuts: \(duplicates.map { "\($0.0.rawValue)/\($0.1.rawValue)=\($0.2)" })"
        )
    }

    @Test func testEveryCommandIDHasDefinition() {
        for id in CommandID.allCases {
            let definition = CommandRegistry.definition(for: id)
            #expect(definition.id == id)
            #expect(!definition.menuTitle.isEmpty)
            #expect(!definition.purpose.isEmpty)
            #expect(!definition.accessibilityDescription.isEmpty)
        }
    }

    @Test func testPreservedNavigationShortcuts() {
        #expect(CommandRegistry.definition(for: .workoutOverview).keyEquivalent == "1")
        #expect(CommandRegistry.definition(for: .workoutCharts).keyEquivalent == "2")
        #expect(CommandRegistry.definition(for: .workoutSplits).keyEquivalent == "3")
        #expect(CommandRegistry.definition(for: .workoutSegments).keyEquivalent == "4")
        #expect(CommandRegistry.definition(for: .showAllRuns).keyEquivalent == "L")
        #expect(CommandRegistry.definition(for: .showPersonalHeatmap).keyEquivalent == "H")
        #expect(CommandRegistry.definition(for: .importFile).keyEquivalent == "I")
        #expect(CommandRegistry.definition(for: .importStravaArchive).keyEquivalent == "I")
        #expect(CommandRegistry.definition(for: .focusLibrarySearch).keyEquivalent == "F")
    }

    @Test func testReplayShortcutMapping() {
        #expect(CommandRegistry.definition(for: .replayPlayPause).keyEquivalent == "Space")
        #expect(CommandRegistry.definition(for: .replaySeekBackward).keyEquivalent == "←")
        #expect(CommandRegistry.definition(for: .replaySeekForward).keyEquivalent == "→")
        #expect(CommandRegistry.definition(for: .replaySlower).keyEquivalent == "[")
        #expect(CommandRegistry.definition(for: .replayFaster).keyEquivalent == "]")
        #expect(CommandRegistry.definition(for: .replayRestart).keyEquivalent == "←")
    }

    @Test func testHelpListingMatchesRegistry() {
        let helpCommands = CommandRegistry.all
        #expect(helpCommands.count == CommandID.allCases.count)
        #expect(helpCommands.contains { $0.id == .keyboardShortcutsHelp })
    }

    @Test func testWorkspaceRestrictions() {
        #expect(CommandRegistry.definition(for: .replayPlayPause).workspace == .workout)
        #expect(CommandRegistry.definition(for: .focusLibrarySearch).workspace == .library)
        #expect(CommandRegistry.definition(for: .importFile).workspace == .any)
        #expect(CommandRegistry.definition(for: .mapFit).workspace == .any)
    }

    @Test func testMapPresentationUsesNativeViewMenuWithoutSystemDockShortcut() {
        let command = CommandRegistry.definition(for: .mapTogglePresentation)
        #expect(command.menu == "View")
        #expect(command.keyEquivalent.isEmpty)
        #expect(command.displayShortcut == "Menu")
    }

    /// Help → Keyboard Shortcuts groups commands by `menu`, so the registry's
    /// menus must be the menu bar's: the standard menus the commands join, and
    /// the menus `CommandMenu` declares. A `CommandMenu` named after a standard
    /// menu adds a second menu of that name instead of joining it.
    @Test func testRegistryMenusMatchTheMenuBar() throws {
        let declared = try Self.declaredCommandMenus()
        #expect(
            declared.isDisjoint(with: Self.standardMenus),
            "CommandMenu duplicates a standard menu: \(declared.intersection(Self.standardMenus).sorted())"
        )
        let registryMenus = Set(CommandRegistry.all.map(\.menu))
        #expect(registryMenus.subtracting(Self.standardMenus).sorted() == declared.sorted())
    }

    @Test func testLocalOnlyOpenSelectionIsNotMenuCommand() {
        #expect(CommandRegistry.definition(for: .openSelectedWorkout).localOnly)
        #expect(!CommandRegistry.menuCommands.contains { $0.id == .openSelectedWorkout })
    }

    @Test func testEveryRouteColorModeHasADistinctViewMenuCommand() {
        let commands = WorkoutRouteColorMode.allCases.map(CommandRegistry.routeColorCommand(for:))
        #expect(Set(commands).count == WorkoutRouteColorMode.allCases.count)
        for (index, id) in commands.enumerated() {
            let command = CommandRegistry.definition(for: id)
            #expect(command.menu == "View")
            #expect(command.workspace == .workout)
            #expect(command.keyEquivalent == "\(index)")
            #expect(command.modifiers == [.command, .option])
            #expect(command.displayShortcut == "⌥⌘\(index)")
        }
        #expect(
            CommandRegistry.definition(for: CommandRegistry.routeColorCommand(for: .solid)).menuTitle == WorkoutRouteColorMode.solid.displayName
        )
    }

    @Test func testExportCommandsLiveInTheFileMenu() {
        let exports: [CommandID] = [
            .exportSummaryJSON, .exportDistanceSplitsCSV, .exportRecordedLapsCSV,
            .exportSegmentsCSV, .exportSummaryCardPNG, .exportRouteReplayMP4, .exportAllCSV
        ]
        for id in exports {
            let command = CommandRegistry.definition(for: id)
            #expect(command.menu == "File", Comment(rawValue: id.rawValue))
            #expect(command.workspace == .workout, Comment(rawValue: id.rawValue))
            #expect(command.menuTitle.hasSuffix("…"), Comment(rawValue: id.rawValue))
        }
        #expect(CommandRegistry.definition(for: .exportSummaryCardPNG).displayShortcut == "⌘E")
        #expect(CommandRegistry.definition(for: .exportRouteReplayMP4).displayShortcut == "⇧⌘E")
        #expect(CommandRegistry.definition(for: .exportSummaryJSON).displayShortcut == "Menu")
    }

    @Test func testMenuKeyboardShortcutOnlyForSingleLetterOrDigitKeys() {
        let png = CommandRegistry.definition(for: .exportSummaryCardPNG).menuKeyboardShortcut
        #expect(png?.key == KeyEquivalent("e"))
        #expect(png?.modifiers == .command)

        let pace = CommandRegistry.definition(for: .routeColorPace).menuKeyboardShortcut
        #expect(pace?.key == KeyEquivalent("1"))
        #expect(pace?.modifiers == [.command, .option])

        #expect(CommandRegistry.definition(for: .exportSummaryJSON).menuKeyboardShortcut == nil)
        #expect(CommandRegistry.definition(for: .replayPlayPause).menuKeyboardShortcut == nil)
        #expect(CommandRegistry.definition(for: .replayRestart).menuKeyboardShortcut == nil)
    }

    /// The menus AppKit and SwiftUI already put in RunPlay Studio's menu bar.
    private static let standardMenus: Set<String> = ["File", "Edit", "View", "Window", "Help"]

    /// Titles of the `CommandMenu`s declared in Studio's sources. A test
    /// process runs no `App`, so SwiftUI never builds a menu bar to inspect.
    private static func declaredCommandMenus(filePath: StaticString = #filePath) throws -> Set<String> {
        let sources = URL(filePath: "\(filePath)")
            .deletingLastPathComponent() // CommandRegistryTests.swift
            .deletingLastPathComponent() // RunPlayStudioTests
            .deletingLastPathComponent() // Tests
            .appendingPathComponent("Sources")
        let files = try #require(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        )
        // Line-anchored, so a comment that mentions a declaration is not one.
        let declaration = /^\s*CommandMenu\(\s*"([^"]+)"/.anchorsMatchLineEndings()
        var titles: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: declaration) {
                titles.insert(String(match.1))
            }
        }
        return titles
    }
}
