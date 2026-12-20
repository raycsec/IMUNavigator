import ActivityKit

nonisolated struct INSActivityAttributes: ActivityAttributes {
    typealias ContentState = NavigationReadout
    let sessionName: String
}
