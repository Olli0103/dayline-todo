#if canImport(SwiftUI)
import SwiftUI

extension View {
    /// The shared opaque-content treatment for sign-in, offline and write status.
    public func statusBannerSurface() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: Radius.medium))
    }
}
#endif
