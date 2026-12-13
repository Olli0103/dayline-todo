import Foundation

extension Fixtures {
    /// An invented profile picture for tests, previews and snapshots (issue #397): a 64×64
    /// JPEG of a yellow ring on teal above a red band, drawn for this repository. Not a
    /// photo and nobody's picture.
    public static let sampleAvatarJPEG: Data = {
        let base64 =
            "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAoHBwgHBgoICAgLCgoLDhgQDg0NDh0VFhEYIx8lJCIfIiEmKzcvJik0KSEiMEExNDk7" +
            "Pj4+JS5ESUM8SDc9Pjv/2wBDAQoLCw4NDhwQEBw7KCIoOzs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7" +
            "Ozs7Ozs7Ozv/wAARCABAAEADASIAAhEBAxEB/8QAGwAAAwADAQEAAAAAAAAAAAAAAAYHAgMFBAH/xAApEAABBAEBCAIDAQEAAAAA" +
            "AAABAAIDEQQhBQYSEzFBUZFxgRQiYTKh/8QAGgEAAgMBAQAAAAAAAAAAAAAAAgUAAwQGAf/EACURAAEEAQIHAQEBAAAAAAAAAAMA" +
            "AQIFETFBBBITIUKhsYHB8P/aAAwDAQACEQMRAD8A4SELJjHSPaxjS5zjQaBZJ8JiuXWKE27K3QY1vN2meJx6QsdoNO58/HjqUxwY" +
            "mNi8X4+PFDxf65bA2/SR8RdhHLlG3N6ZOAVBSNmb8v1S9CqM2PDksDJ4Y5Wg2GvaHC/Oq4W1N0sfIBkwKglJvgJ/Q66/H1pp0Qgv" +
            "AzlgkeX2yI1OWDZg/N6SWhbJ4JcWd8E7CyRhpzT2WtPWdnbLJM7Oz4dCbd0NlBsZ2nKLc62RAgaDoXfPUe/KUlUMSD8XDhx+Li5U" +
            "bWcVVdCrSS74iQwsOPl8ZN6gDEK838fq2rg5+92Fiv5eMw5TgaJB4Wjr37+q16o3uz3Yuzm40dh2SSC4dmirH3YHxaSEvq6uB4dU" +
            "umzLdY2Mwz6Qtd3Tnh75Ys0hblQOxx2eDxj70v8A4Uwse2RjXscHNcLDgbBHlStNm5ue5wl2e+yGjmRnwLoj2QfassqoYhuUPbGr" +
            "IK+yIQjCL3zo69m9OyhmYJy4xU2M0nQD9m97P81PvykdVVS/Lg/FzJsfi4uVI5nFVXRq1fR8RKY5Cltp+/72qbkDRnErb6rUqjjz" +
            "NycaKdgIbKwPAPWiLUuTpultQZGJ+BK4mWAW271Z8/wmvikd4CUwxI3j8dBTmaBXg/l/F83yw3zYMOU06Y7iHD+OoX7AH2kxVR7G" +
            "yMcx7Q5rhRaRYI8JXz9zQ5/Hs+cMBOscpNDr0I+tD7WWqshiH0SvjGjrTZV5CE6omznVkppo3Lw3mafNJpgbygPJ0J9UPaMPcuQy" +
            "E5uS0MHaHUn7I07dimmCCLFgZBAwMjYKa0dkdnZikJxCfLvq6rrq4kSMUrYwtimObM3JzsidgIbLK54B60Tad949qDZ2zixjiJ5w" +
            "Wx1enk32oH3SQUVECUYSK+/ZvzVeXJmeURNt3de1CEKtd+hCEKKIQhCiiEIQoov/2Q=="
        return Data(base64Encoded: base64) ?? Data()
    }()
}
