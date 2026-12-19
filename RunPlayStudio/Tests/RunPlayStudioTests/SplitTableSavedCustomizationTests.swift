import Foundation
import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The column choice the distance-splits table starts from.
///
/// The table reads it when its state is created, not after it appears, so the
/// first layout already has the user's columns. These tests pin what that
/// first value is for each kind of saved data.
@MainActor
struct SplitTableSavedCustomizationTests {
    /// What `UserDefaults` can hold under the customization key.
    enum Stored: CaseIterable, CustomTestStringConvertible {
        case nothing
        case notJSON
        case wrongShape
        case powerHidden
        case powerAndElevationHidden

        var hidden: Set<SplitTableColumn> {
            switch self {
            case .nothing, .notJSON, .wrongShape: []
            case .powerHidden: [.power]
            case .powerAndElevationHidden: [.power, .elevation]
            }
        }

        var data: Data {
            get throws {
                switch self {
                case .nothing: return Data()
                case .notJSON: return Data("not a saved layout".utf8)
                case .wrongShape: return Data(#"{"columns":7}"#.utf8)
                case .powerHidden, .powerAndElevationHidden:
                    var customization = TableColumnCustomization<RunSplit>()
                    for column in hidden {
                        customization[visibility: column.rawValue] = .hidden
                    }
                    return try JSONEncoder().encode(customization)
                }
            }
        }

        var testDescription: String { String(describing: self) }
    }

    @Test(arguments: Stored.allCases)
    func savedDataGivesTheFirstColumnChoice(_ stored: Stored) throws {
        let customization = SplitTableColumn.savedCustomization(from: try stored.data)

        for column in SplitTableColumn.allCases {
            let expected: Visibility = stored.hidden.contains(column) ? .hidden : .automatic
            #expect(customization[visibility: column.rawValue] == expected, "\(column.rawValue)")
        }
    }

    @Test(arguments: Stored.allCases)
    func theChoiceIsReadFromTheCustomizationKey(_ stored: Stored) throws {
        let suiteName = "SplitTableSavedCustomizationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let data = try stored.data
        if !data.isEmpty {
            defaults.set(data, forKey: SplitTableColumn.customizationDefaultsKey)
        }

        #expect(
            SplitTableColumn.savedCustomization(in: defaults)
                == SplitTableColumn.savedCustomization(from: data)
        )
    }
}
