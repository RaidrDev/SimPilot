/// Decides whether the side window is up, from what `WindowController` sees on each tick.
struct SidePanelVisibility {
    /// Opened from the menu: stays up even without the Simulator in front.
    var openedByHand = false

    mutating func isVisible(
        followsSimulator: Bool, hasWindow: Bool, simulatorIsFront: Bool, isOurs: Bool,
        hasQuestion: Bool
    ) -> Bool {
        let follows = followsSimulator && hasWindow && (simulatorIsFront || isOurs)
        // Once the panel follows the window, it decides: minimizing it takes the panel along.
        if follows { openedByHand = false }
        // A pending confirmation asked for from the menu needs somewhere to appear.
        return follows || openedByHand || hasQuestion
    }
}
