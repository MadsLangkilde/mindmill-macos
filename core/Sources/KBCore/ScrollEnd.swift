import Foundation

/// Whether a conversation counts as scrolled to its end, by the distance left below what shows. Leaving the end
/// takes a real scroll up; coming back takes reaching it, so small changes near it (a reply growing, a bar coming or
/// going) never flip it back and forth.
public enum ScrollEnd {
    public static let leave = 60.0
    public static let reach = 6.0

    public static func atEnd(gap: Double, was: Bool) -> Bool {
        was ? gap < leave : gap < reach
    }
}
