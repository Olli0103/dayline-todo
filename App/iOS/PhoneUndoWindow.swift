#if os(iOS)
import SwiftUI
import UIKit

/// A plain view in the hosting window gives the shell its UIKit undo manager when
/// SwiftUI doesn't supply one. UIKit resolves Shake to Undo through that window.
struct PhoneUndoWindow: UIViewRepresentable {
    let registrar: NativeUndoRegistrar

    func makeUIView(context: Context) -> WindowObserver {
        WindowObserver(registrar: registrar)
    }

    func updateUIView(_ uiView: WindowObserver, context: Context) {}

    final class WindowObserver: UIView {
        private weak var registrar: NativeUndoRegistrar?

        init(registrar: NativeUndoRegistrar) {
            self.registrar = registrar
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { return nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { registrar?.undoManager = window.undoManager }
        }
    }
}
#endif
