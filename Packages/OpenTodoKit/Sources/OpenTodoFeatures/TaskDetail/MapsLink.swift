import Foundation
import OpenTodoModel

/// **Open in Maps** (issue #93): the task detail's Where row on iPhone and the Mac
/// inspector's Where section open Apple Maps at the location's stored point, or at its
/// stored address when it has no point, with a pin named after the location.
///
/// Privacy: the link is opened on this device, only when the user taps the button, and
/// handed to the Maps app by the system. Nothing is sent to the OpenTodo server or to any
/// other server by this app; what Maps then loads (map tiles for the point, the address
/// it looks up) is Maps' own business, as when the user types it into Maps.
///
/// The link is Apple Maps' URL scheme (Apple's Map Links reference):
/// `maps://?ll=<latitude>,<longitude>&q=<name>` for a point, and
/// `maps://?address=<address>&q=<name>` for an address alone; "The `q` parameter can also
/// be used as a label if the location is explicitly defined in the `ll` or `address`
/// parameters". The label is left out when it is the address itself.
public enum MapsLink {
    /// The link for `location`, or `nil` when it has neither a valid point on the map nor
    /// an address: a name alone ("Garage") is not a place Maps could show.
    public static func url(for location: TaskDetailLocation) -> URL? {
        if let coordinate = location.coordinate, coordinate.isValid {
            let point = String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude)
            return URL(string: "maps://?ll=\(point)&q=\(encoded(location.title))")
        }
        guard let address = location.address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty
        else { return nil }
        let label = location.title == address ? "" : "&q=\(encoded(location.title))"
        return URL(string: "maps://?address=\(encoded(address))\(label)")
    }

    /// `text` with everything but RFC 3986's unreserved characters percent-encoded, `&`,
    /// `=`, `+` and `#` included, so a name or an address never cuts the link short.
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
