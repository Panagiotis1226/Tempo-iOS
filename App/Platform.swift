import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
typealias PlatformView = NSView
#else
import UIKit

typealias PlatformImage = UIImage
typealias PlatformView = UIView
#endif

/// The few things the iPhone, the iPad and the Mac do differently, so that the screens can be
/// written once. Anything that needs `#if os(...)` belongs here or next to the code it guards.
@MainActor
enum Platform {
    /// Pixels per point of the screen in use, for asking for pictures no larger than shown.
    static var screenScale: CGFloat {
        #if os(macOS)
        return NSScreen.main?.backingScaleFactor ?? 2
        #else
        return UIScreen.main.scale
        #endif
    }

    #if os(macOS)
    private static var awake: NSObjectProtocol?

    /// What the hints on screen call the two ways of choosing something.
    static let tap = "Click"
    static let tapping = "clicking"
    static let hold = "Right-click"
    #else
    static let tap = "Tap"
    static let tapping = "tapping"
    static let hold = "Touch and hold"
    #endif

    /// Keeps the screen on while something is playing.
    static func keepAwake(_ on: Bool) {
        #if os(macOS)
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing video"
            )
        } else if !on, let token = awake {
            ProcessInfo.processInfo.endActivity(token)
            awake = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    #if os(macOS)
    /// Where VLC is installed, if it is.
    static var vlcApp: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc")
    }

    static func toggleFullScreen() {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil)
    }

    /// Brings a window that is larger than its screen, or partly off it, back inside. A
    /// window is opened at one size whatever the screen, and a small screen has to hold it.
    static func keepOnScreen(_ window: NSWindow) {
        guard let area = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        var frame = window.frame
        frame.size.width = min(frame.width, area.width)
        frame.size.height = min(frame.height, area.height)
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    /// The pointer goes away with the player's controls and comes back when moved.
    static func hidePointerUntilMoved() {
        NSCursor.setHiddenUntilMouseMoves(true)
    }
    #endif
}

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

extension PlatformImage {
    static func from(_ image: CGImage) -> PlatformImage {
        #if os(macOS)
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #else
        return UIImage(cgImage: image)
        #endif
    }

    /// Roughly what the picture takes in memory, for the cache's limit.
    var bytesHeld: Int {
        #if os(macOS)
        guard let rep = representations.first else { return 0 }
        return rep.pixelsWide * rep.pixelsHigh * 4
        #else
        return Int(size.width * scale * size.height * scale * 4)
        #endif
    }

    /// Logos keep their transparency; posters are stored smaller as JPEG.
    func jpegOrPng() -> Data? {
        #if os(macOS)
        guard let image = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let alpha = image.alphaInfo
        let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        let rep = NSBitmapImageRep(cgImage: image)
        return opaque
            ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            : rep.representation(using: .png, properties: [:])
        #else
        guard let alpha = cgImage?.alphaInfo else { return nil }
        let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        return opaque ? jpegData(compressionQuality: 0.85) : pngData()
        #endif
    }
}

/// What a text field is for, where the system can use that: the keyboard it brings up and
/// what it offers to fill in.
enum FieldKind {
    case address, username, password, digits
}

extension View {
    /// The Mac app looks for newer builds of itself and can put one in its own place. On
    /// a phone that is the business of whatever installed the app.
    func offersUpdates() -> some View {
        #if os(macOS)
        return modifier(UpdateOffer())
        #else
        return self
        #endif
    }

    /// For the note under a group of rows in a list. A Mac's list gives it one line and
    /// cuts off the rest; this lets it run on for as many as it needs.
    func wholeNote() -> some View {
        #if os(macOS)
        return lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        #else
        return self
        #endif
    }

    /// A Mac's list rows are made for a pointer and sit too close for this app's lists.
    func roomyRow() -> some View {
        #if os(macOS)
        return padding(.vertical, 6)
        #else
        return self
        #endif
    }

    /// A title in the bar rather than a large one under it. The Mac has only the one kind.
    func inlineTitle() -> some View {
        #if os(macOS)
        return self
        #else
        return navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder func fieldKind(_ kind: FieldKind) -> some View {
        #if os(macOS)
        self
        #else
        switch kind {
        case .address: keyboardType(.URL).textContentType(.URL)
        case .username: textContentType(.username)
        case .password: textContentType(.password)
        case .digits: keyboardType(.numberPad)
        }
        #endif
    }

    /// A one-time code field, so that nothing offers to save or fill in a PIN.
    func pinField() -> some View {
        #if os(macOS)
        return self
        #else
        return keyboardType(.numberPad).textContentType(.oneTimeCode)
        #endif
    }

    func noCapitals() -> some View {
        #if os(macOS)
        return self
        #else
        return textInputAutocapitalization(.never)
        #endif
    }

    func statusBarGone(_ gone: Bool) -> some View {
        #if os(macOS)
        return self
        #else
        return statusBarHidden(gone)
        #endif
    }

    /// Settings as rounded groups on the Mac too, where a form is otherwise two bare columns.
    func groupedForm() -> some View {
        #if os(macOS)
        return formStyle(.grouped)
        #else
        return self
        #endif
    }

    /// A sheet on the Mac is as small as its content allows, which for a list is nothing.
    func sheetSize(width: CGFloat = 460, height: CGFloat = 520) -> some View {
        #if os(macOS)
        return frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #else
        return self
        #endif
    }

    /// Buttons and text fields drawn the way the screens style them. On the Mac the system
    /// would otherwise put its own bezel around every one of them.
    func tempoControls() -> some View {
        #if os(macOS)
        return buttonStyle(PressStyle()).textFieldStyle(.plain)
        #else
        return self
        #endif
    }
}

#if os(macOS)
/// A button that is only its label, clickable over the whole of it.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
#endif

extension ToolbarItemPlacement {
    /// The leading end of the bar: the navigation area of a Mac window's toolbar.
    static var leadingBar: ToolbarItemPlacement {
        #if os(macOS)
        return .navigation
        #else
        return .navigationBarLeading
        #endif
    }

    static var trailingBar: ToolbarItemPlacement {
        #if os(macOS)
        return .primaryAction
        #else
        return .navigationBarTrailing
        #endif
    }

    /// The bar along the bottom, which a Mac window does not have.
    static var bottomOrToolbar: ToolbarItemPlacement {
        #if os(macOS)
        return .automatic
        #else
        return .bottomBar
        #endif
    }
}

extension SearchFieldPlacement {
    /// A search field that is there without pulling the list down first.
    static var alwaysShown: SearchFieldPlacement {
        #if os(macOS)
        return .automatic
        #else
        return .navigationBarDrawer(displayMode: .always)
        #endif
    }
}

/// The rows that open a list, ahead of its named groups. In a Mac's list a group with no
/// heading still gets the room and the rule of one, an empty band above its first row, so
/// there these rows stand in the list by themselves.
struct OpeningRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        content
        #else
        Section { content }
        #endif
    }
}

/// The row in Settings that looks for a newer build, which only the Mac app has.
struct UpdateRow: View {
    var body: some View {
        #if os(macOS)
        MacUpdateRow()
        #else
        EmptyView()
        #endif
    }
}
