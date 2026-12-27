import Foundation

extension WorkoutRouteGroup {
    /// The name every surface shows: the user's name, else the automatic
    /// name, else "Route" while the group has no representative to name it
    /// from.
    public var displayName: String {
        if let name, !name.isEmpty {
            return name
        }
        return derivedName
            ?? String(localized: "route_group.unnamed", defaultValue: "Route", bundle: .module)
    }

    /// Gives each group that has a representative and no automatic name its
    /// name: the default name of the representative, and a number from 2 when
    /// another group holds that name ("5.2 km Loop", "5.2 km Loop 2"). A name
    /// is set once and never changes. A group without a representative waits
    /// for one.
    static func materializeDerivedNames(in groups: inout [WorkoutRouteGroup]) {
        var taken = Set(groups.compactMap(\.derivedName))
        for index in groups.indices where groups[index].derivedName == nil {
            guard let facts = groups[index].representativeSummary?.facts else { continue }
            // A route that finishes within 100 m of its start is a loop.
            let closesLoop = GeoDistance.distanceMeters(
                fromLat: facts.startLatitude,
                lon: facts.startLongitude,
                toLat: facts.finishLatitude,
                lon: facts.finishLongitude
            ) <= 100
            let base = defaultDisplayName(
                distanceMeters: facts.totalDistanceMeters,
                closesLoop: closesLoop
            )
            var name = base
            var number = 2
            while taken.contains(name) {
                name = String(
                    localized: "route_group.numbered_name",
                    defaultValue: "\(base) \(number)",
                    bundle: .module,
                    comment: "A route name that another route already has, then a number from 2: “5.2 km Loop 2”"
                )
                number += 1
            }
            taken.insert(name)
            groups[index].derivedName = name
        }
    }
}
