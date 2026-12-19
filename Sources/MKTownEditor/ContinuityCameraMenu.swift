import AppKit

/// SwiftUI rebuilds the Edit menu when focused commands change. Keep the item
/// AppKit configured at launch, replacing only our disabled placeholder.
@MainActor
final class ContinuityCameraMenu: NSObject {
    static let title = String(localized: "iPhoneまたはiPadから挿入")
    private static let requirements = String(localized: "撮影やスキャンができないときは、近くのiPhoneまたはiPadとこのMacの両方でWi-FiとBluetoothをオンにし、2ファクタ認証を使って同じApple Accountにサインインしてください。本文の挿入位置を選んでから、もう一度お試しください。")
    private let cameraItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")

    func install(in mainMenu: NSMenu?) {
        guard let menu = mainMenu?.items.compactMap(\.submenu).first(where: {
            $0.items.contains { $0.action == #selector(NSText.paste(_:)) }
        }) else { return }
        cameraItem.identifier = NSMenuItem.importFromDeviceIdentifier
        cameraItem.toolTip = Self.requirements
        replacePlaceholder(in: menu)
        NotificationCenter.default.addObserver(self, selector: #selector(itemAdded(_:)),
                                               name: NSMenu.didAddItemNotification, object: menu)
    }

    @objc private func itemAdded(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        replacePlaceholder(in: menu)
    }

    private func replacePlaceholder(in menu: NSMenu) {
        guard cameraItem.menu == nil, let index = menu.items.firstIndex(where: {
            $0.title == Self.title && $0.identifier != NSMenuItem.importFromDeviceIdentifier
        }) else { return }
        menu.removeItem(at: index)
        menu.insertItem(cameraItem, at: index)
    }

    static func showRequirements() {
        let alert = NSAlert()
        alert.messageText = String(localized: "連係カメラの利用条件")
        alert.informativeText = requirements
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
