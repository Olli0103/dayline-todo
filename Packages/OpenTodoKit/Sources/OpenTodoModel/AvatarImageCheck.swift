import Foundation

/// Decides whether bytes the server sent as a profile picture may be kept and decoded
/// (issue #397). Pure, so it is tested on Linux; the app decodes only what passes.
///
/// The server stores every picture as a 256×256 JPEG ("the server accepts only a 256×256
/// PNG or JPEG of at most 512 KB … and re-encodes it as JPEG", upstream
/// internal/httpapi/avatars.go v1.15.0) and serves it as `image/jpeg`. This check is
/// wider than that, so a later server may send a PNG or a larger square, and narrow enough
/// that nothing else reaches the image decoder: a login page, an error text, a huge image.
public enum AvatarImageCheck {
    /// The most bytes a picture may have: the server's own limit for an upload.
    public static let maximumBytes = 512 * 1_024
    /// The most pixels a picture may have on either side.
    public static let maximumSide = 1_024

    /// The size in pixels a JPEG or PNG header declares.
    public struct PixelSize: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// `true` when `data` is a JPEG or PNG of at most ``maximumBytes`` whose header
    /// declares a size of 1 to ``maximumSide`` pixels on each side, and `contentType`
    /// (the answer's `Content-Type`, `nil` when there was none) does not name anything
    /// but an image.
    public static func accepts(_ data: Data, contentType: String? = nil) -> Bool {
        if let contentType {
            let type = contentType.split(separator: ";").first.map(String.init) ?? ""
            guard type.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("image/") else { return false }
        }
        guard !data.isEmpty, data.count <= maximumBytes, let size = pixelSize(of: data) else { return false }
        return (1...maximumSide).contains(size.width) && (1...maximumSide).contains(size.height)
    }

    /// The size a JPEG's first frame header or a PNG's `IHDR` declares; `nil` for anything
    /// that is not a JPEG or PNG, or is cut off before its size.
    public static func pixelSize(of data: Data) -> PixelSize? {
        let bytes = [UInt8](data.prefix(maximumBytes))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return jpegSize(bytes) }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return pngSize(bytes) }
        return nil
    }

    /// PNG: the signature, then the `IHDR` chunk with the width and height as 32-bit
    /// big-endian numbers.
    private static func pngSize(_ bytes: [UInt8]) -> PixelSize? {
        guard bytes.count >= 24, Array(bytes[12..<16]) == [0x49, 0x48, 0x44, 0x52] else { return nil }
        let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
        return PixelSize(width: width, height: height)
    }

    /// JPEG: segments of `FF <marker> <length>`; the first start-of-frame segment (`C0` to
    /// `CF` without `C4`, `C8` and `CC`) holds the height and width as 16-bit big-endian
    /// numbers after its one-byte precision.
    private static func jpegSize(_ bytes: [UInt8]) -> PixelSize? {
        var index = 2
        while index + 3 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            // Fill bytes before a marker, and markers without a length.
            if marker == 0xFF {
                index += 1
                continue
            }
            if marker == 0x01 || (0xD0...0xD8).contains(marker) {
                index += 2
                continue
            }
            // End of image, or the start of the scan: no frame header came before it.
            if marker == 0xD9 || marker == 0xDA { return nil }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 2 else { return nil }
            let isFrame = (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
            if isFrame {
                guard length >= 7, index + 8 < bytes.count else { return nil }
                let height = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
                let width = Int(bytes[index + 7]) << 8 | Int(bytes[index + 8])
                return PixelSize(width: width, height: height)
            }
            index += 2 + length
        }
        return nil
    }
}
