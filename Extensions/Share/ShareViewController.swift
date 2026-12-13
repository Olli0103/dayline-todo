import SwiftUI

#if os(iOS)
import UIKit

/// The Share extension's entry point on iPhone (`NSExtensionPrincipalClass`,
/// Config/OpenTodoShare-Info.plist): shows ``ShareView`` for the items the share sheet hands
/// over (WP-51; docs/architecture.md, "Widgets and extensions").
final class ShareViewController: UIViewController {
    private var model: ShareModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        self.model = model
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

#elseif os(macOS)
import AppKit

/// The Share extension's entry point on the Mac (`NSExtensionPrincipalClass`,
/// Config/OpenTodoShare-Info.plist): the system shows this view in its share sheet.
final class ShareViewController: NSViewController {
    private var model: ShareModel?

    override func loadView() {
        let model = ShareModel(context: extensionContext)
        self.model = model
        let host = NSHostingView(rootView: ShareView(model: model))
        let size = NSSize(width: 420, height: 320)
        host.frame = NSRect(origin: .zero, size: size)
        view = host
        preferredContentSize = size
        Task { await model.load() }
    }
}
#endif
