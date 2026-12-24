import Foundation
import Testing
@testable import RunPlayStudio

/// Which columns the distance-splits table shows.
///
/// `TableColumnBuilder` accepts at most ten *direct* children. That is a
/// result-builder limit, not a `Table` limit; wrapping columns in `Group` lifts
/// it. These tests pin that no column is dropped to make room for another, such
/// as Elapsed Pace for Power.
@Suite struct SplitTableColumnTests {

    /// Power is additive — it adds a column rather than swapping one out, so
    /// the power table is exactly the no-power table plus Power.
    @Test func testPowerIsAdditiveNotASubstitution() {
        let withoutPower = SplitTableColumn.visibleColumns(showsPower: false, showsGradeAdjustedPace: true)
        let withPower = SplitTableColumn.visibleColumns(showsPower: true, showsGradeAdjustedPace: true)

        #expect(withPower.count == withoutPower.count + 1)
        #expect(withPower.filter { $0 != .power } == withoutPower)
    }

    /// Nothing but Power depends on the workout's power, so a no-power workout loses Power and nothing else.
    @Test(arguments: SplitTableColumn.allCases.filter { $0 != .power })
    func testOnlyPowerDependsOnPower(column: SplitTableColumn) {
        let withoutPower = SplitTableColumn.visibleColumns(showsPower: false, showsGradeAdjustedPace: true)

        #expect(!withoutPower.contains(.power))
        #expect(withoutPower.count == SplitTableColumn.allCases.count - 1)
        #expect(withoutPower.contains(column), "missing \(column)")
    }

    /// A run without a reliable elevation shows no empty column.
    @Test func testGradeAdjustedPaceNeedsAValue() {
        let without = SplitTableColumn.visibleColumns(showsPower: true, showsGradeAdjustedPace: false)
        #expect(!without.contains(.gradeAdjustedPace))
        #expect(without.count == SplitTableColumn.allCases.count - 1)
    }

    /// Display order is stable and matches the declaration order in the view.
    /// Order is also what the saved customization is expressed against.
    ///
    /// A power workout shows Power and still shows Elapsed Pace. Twelve columns
    /// is the point: it is more than the ten a `TableColumnBuilder` accepts as
    /// direct children, which is why the view wraps them in `Group`.
    @Test func testColumnOrderIsStable() {
        let columns = SplitTableColumn.visibleColumns(showsPower: true, showsGradeAdjustedPace: true)

        #expect(columns == [
            .split, .distance, .elapsed, .active, .moving,
            .movingPace, .activePace, .elapsedPace, .power,
            .heartRate, .elevation, .gradeAdjustedPace,
        ])
        #expect(
            columns.count > 10,
            "the table must be able to exceed TableColumnBuilder's ten direct children"
        )
    }

    /// The raw values are persisted as customization IDs in UserDefaults, so
    /// renaming a case silently orphans a user's saved column layout.
    @Test func testCustomizationIDsAreStable() {
        #expect(SplitTableColumn.elapsedPace.rawValue == "elapsedPace")
        #expect(SplitTableColumn.power.rawValue == "power")
        #expect(SplitTableColumn.gradeAdjustedPace.rawValue == "gradeAdjustedPace")
        #expect(
            SplitTableColumn.customizationDefaultsKey == "splitTable.columnCustomization"
        )
        #expect(
            Set(SplitTableColumn.allCases.map(\.rawValue)).count == SplitTableColumn.allCases.count,
            "customization IDs must be unique"
        )
    }
}
