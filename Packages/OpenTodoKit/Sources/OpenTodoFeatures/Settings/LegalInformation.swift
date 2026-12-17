import Foundation

/// The privacy policy on the website, linked from Settings › Privacy and the onboarding.
/// Opens in the browser; the page has an English and a German version.
public enum PrivacyPolicy {
    public static let url = URL(string: "https://dayline-todo.app/privacy")
}

/// Third-party code that ships in the app, with the notice its licence asks to keep with
/// every copy. Shown under Settings › About › Licences. Packages used only by tests don't
/// ship and aren't listed; `LegalInformationTests` compares the list with Package.swift.
public struct ThirdPartyNotice: Identifiable, Hashable, Sendable {
    /// The package's name, as its project writes it.
    public let name: String
    /// The licence's short name.
    public let licence: String
    /// The licence file of the pinned version, word for word and never translated.
    public let text: String

    public var id: String { name }

    public static let all = [grdb]

    static let grdb = ThirdPartyNotice(
        name: "GRDB.swift",
        licence: "MIT",
        text: """
            Copyright (C) 2015-2025 Gwendal Roué

            Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

            The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

            THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            """)
}
