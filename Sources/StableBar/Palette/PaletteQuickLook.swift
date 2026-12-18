import AppKit
import QuickLookUI

/// Shows a file in macOS's Quick Look panel while the command palette stays open and keeps the keyboard.
@MainActor
final class PaletteQuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = PaletteQuickLook()
    private var url: URL?

    var isShown: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Shows `url`, or hides the panel when it's shown.
    func toggle(_ url: URL?) {
        if isShown {
            hide()
        } else if let url {
            show(url)
        }
    }

    /// Shows `url`, in place of the file shown when the panel is open.
    func show(_ url: URL) {
        self.url = url
        let panel = QLPreviewPanel.shared()!
        // The palette floats at the pop-up menu level, above Quick Look's own, and over full-screen apps, where Quick
        // Look's panel doesn't go on its own.
        panel.level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue + 1)
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        if panel.isVisible {
            panel.reloadData()
        } else {
            // Not made key: the palette closes when it stops being key.
            panel.orderFront(nil)
        }
    }

    func hide() {
        guard isShown else { return }
        QLPreviewPanel.shared().orderOut(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url! as NSURL }
}

/// Quick Look asks the key window's responder chain for the controller of its panel, which is the palette's panel.
extension CommandPalettePanel {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = PaletteQuickLook.shared }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }
}
