import Foundation

/// Direction-normalized finger coordinates: positive X is physical left.
/// receiveScroll translates AppKit's preference-dependent scroll deltas.
public struct BrowseBackGesturePolicy {
    public enum Phase { case began, changed, ended, cancelled, other }
    private var tracking = false
    private var rejected = false
    private var fired = false
    private var x = 0.0
    private var y = 0.0
    public init() {}

    /// Only an explicitly registered detail sheet can own sheet navigation.
    /// A covered/underlying window can never receive a back transition.
    public static func allowsWindow(ownsEvent: Bool, isKeyWindow: Bool, isSheet: Bool,
                                    supportsDetailSheet: Bool, hasChildWindow: Bool,
                                    hasModalWindow: Bool) -> Bool {
        ownsEvent && isKeyWindow && (!isSheet || supportsDetailSheet) && !hasChildWindow && !hasModalWindow
    }

    /// A confirmed physical left swipe has positive scrollingDeltaX with natural
    /// scrolling enabled (directionInverted). Reverse the non-natural deltas so
    /// the same finger direction has the same meaning with either preference.
    public mutating func receiveScroll(phase: Phase, deltaX: Double, deltaY: Double,
                                       directionInverted: Bool, precise: Bool,
                                       momentum: Bool, allowed: Bool) -> Bool {
        let sign = directionInverted ? 1.0 : -1.0
        return receive(phase: phase, physicalX: deltaX * sign, physicalY: deltaY * sign,
                       precise: precise, momentum: momentum, allowed: allowed)
    }

    /// Returning true consumes only the event that commits navigation. Momentum,
    /// mouse wheels and blocked regions cannot start or resume a gesture.
    public mutating func receive(phase: Phase, physicalX: Double, physicalY: Double,
                                 precise: Bool, momentum: Bool, allowed: Bool) -> Bool {
        if phase == .began {
            tracking = precise && !momentum && allowed
            rejected = !tracking; fired = false; x = 0; y = 0
        }
        guard tracking else { return false }
        if phase == .cancelled || phase == .ended { tracking = false; return false }
        guard phase == .began || phase == .changed else { return false }
        if !allowed || !precise || momentum { rejected = true }
        guard !rejected, !fired else { return false }
        x += physicalX; y += physicalY
        // Lock out vertical/right gestures early so a later turn cannot steal a scroll.
        if abs(y) >= 10 && abs(y) > abs(x) || x <= -10 { rejected = true; return false }
        if x >= 65 && x > abs(y) * 2 {
            fired = true; return true
        }
        return false
    }
}
