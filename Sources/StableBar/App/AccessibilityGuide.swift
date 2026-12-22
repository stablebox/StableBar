import AppKit
@preconcurrency import ApplicationServices
import SwiftUI

@MainActor let accessibilityGuide = AccessibilityGuide()

@MainActor
final class AccessibilityGuide: NSObject {
    private var panel: NSPanel?
    private var timer: Timer?
    /// The steps' card, from macOS 27.3; the panel holds the tile to drag before that.
    private var steps: NSHostingView<AccessibilityStepsView>?
    private var state = AccessibilityGuideState()
    private var width = AccessibilityGuideState.cardWidth
    private var settingsWasFront = false

    func show() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces]
        if MacOSVersion().addsAppsFromMenu {
            state = AccessibilityGuideState()
            let host = NSHostingView(rootView: stepsView)
            // The card's height follows its step, so the panel is as tall as the tallest and the card draws its own shadow.
            // The panel's would trace a line around that one.
            panel.hasShadow = false
            panel.setContentSize(AccessibilityStepsView.largestSize(width: width))
            panel.contentView = host
            steps = host
        } else {
            panel.hasShadow = true
            let host = NSHostingView(rootView: AccessibilityGuideView { [weak self] in self?.close() })
            panel.setContentSize(host.fittingSize)
            panel.contentView = host
        }
        self.panel = panel
        // Polled because System Settings' window can only be watched through Accessibility, which StableBar lacks here.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationTerminated),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    private var stepsView: AccessibilityStepsView {
        AccessibilityStepsView(mode: state.mode, width: width) { [weak self] in self?.close() }
    }

    private func follow() {
        guard let panel else { return }
        let front = NSWorkspace.shared.frontmostApplication, isFront = front?.bundleIdentifier == "com.apple.systempreferences"
        // Access is checked once more as System Settings leaves the front: setup takes its place when access is allowed,
        // and System Settings can stay open behind it.
        defer { settingsWasFront = isFront }
        guard isFront || settingsWasFront else { return }
        if AXIsProcessTrusted() { return close() }
        guard isFront, let settings = front,
              case let windows = windows(of: settings.processIdentifier),
              let window = windows.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return panel.orderOut(nil) }
        // In AppKit's coordinates, which start at the first screen's bottom.
        let frame = CGRect(x: window.minX, y: NSScreen.screens[0].frame.maxY - window.maxY, width: window.width, height: window.height)
        if let steps {
            let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? NSScreen.screens[0]
            let sheets = windows.filter { $0 != window }
            let changes = state.handle(.sheets(sheets.map(\.size)))
            let fitting = AccessibilityGuideState.cardWidth(beside: frame, on: screen.visibleFrame)
            let width = fitting ?? AccessibilityGuideState.narrowestCard
            if width != self.width {
                self.width = width
                panel.setContentSize(AccessibilityStepsView.largestSize(width: width))
                steps.rootView = stepsView
            }
            for case .show in changes { steps.rootView = stepsView }
            if fitting == nil, !sheets.isEmpty { return panel.orderOut(nil) }
            let margin = AccessibilityStepsView.shadowMargin
            let origin = AccessibilityGuideState.origin(of: CGSize(width: panel.frame.width - margin * 2, height: panel.frame.height - margin * 2),
                                                        beside: frame, on: screen.visibleFrame)
            panel.setFrameOrigin(CGPoint(x: origin.x - margin, y: origin.y - margin))
        } else {
            panel.setFrameOrigin(CGPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 16))
        }
        panel.orderFrontRegardless()
    }

    @objc private func applicationTerminated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == "com.apple.systempreferences" { close() }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panel?.close()
        panel = nil
        steps = nil
        settingsWasFront = false
    }
}

/// Its window and the sheets over it, in window server coordinates. The password prompt is a window of System Settings too.
private func windows(of pid: pid_t) -> [CGRect] {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    return windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as! Int == 0 }
        .map { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary)! }
}

/// The tile to drag into the list, through macOS 27.2.
struct AccessibilityGuideView: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Drag StableBar into the list above", systemImage: "arrow.up").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
            }
            HStack(spacing: 8) {
                Image(nsImage: StableBarIcon.image).resizable().frame(width: 24, height: 24)
                Text("StableBar")
                Spacer()
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(AppBundleDragSource())
            VStack(alignment: .leading, spacing: 2) {
                Text("Can't drag? Choose + below the list and open StableBar.")
                Text("Already in the list? Turn its switch on.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct AppBundleDragSource: NSViewRepresentable {
    func makeNSView(context: Context) -> AppBundleDragView { AppBundleDragView() }
    func updateNSView(_ view: AppBundleDragView, context: Context) {}
}

private final class AppBundleDragView: NSView, NSDraggingSource {
    // The panel never becomes key, so every click on it is a first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: StableBarIcon.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
