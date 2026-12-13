import Foundation

/// What stands in for a person's profile picture (issue #397): the initial of their name.
/// Pure, so it is tested on Linux.
public enum AvatarPresentation {
    /// The first letter or digit of `name`, in capitals ("ß" stays one letter); `nil` for
    /// no name, an empty one and one without a letter or digit, and then the app shows a
    /// person symbol.
    public static func initial(of name: String?) -> String? {
        guard let name,
            let first = name.first(where: { $0.isLetter || $0.isNumber })
        else { return nil }
        let upper = String(first).uppercased()
        // "ß" becomes "SS": one character is all the circle holds.
        return upper.count == 1 ? upper : String(first)
    }
}
