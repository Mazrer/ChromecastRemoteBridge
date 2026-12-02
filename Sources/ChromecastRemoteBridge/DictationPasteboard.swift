import AppKit

final class DictationPasteboard: NSObject, NSPasteboardItemDataProvider {
    private let board: NSPasteboard
    private let saved: [NSPasteboardItem]
    private let text: String
    private let marker = NSPasteboard.PasteboardType("com.marzer.chromecast-remote-bridge.paste." + UUID().uuidString)
    private var generation = -1
    private let lock = NSLock()
    private var provided = false

    private init(board: NSPasteboard, saved: [NSPasteboardItem], text: String) {
        self.board = board
        self.saved = saved
        self.text = text
    }

    var wasRead: Bool { lock.withLock { provided } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .string, item.setString(text, forType: type) {
            lock.withLock { provided = true }
        }
    }

    private static func canPreserve(_ type: NSPasteboard.PasteboardType) -> Bool {
        let name = type.rawValue.lowercased()
        return !name.contains("concealed") && !name.contains("transient") && !name.contains("promis")
    }

    static func prepare(_ text: String, on board: NSPasteboard) -> DictationPasteboard? {
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { return nil }
        let generation = board.changeCount
        guard let types = board.types, types.allSatisfy(canPreserve) else { return nil }
        let items = board.pasteboardItems ?? []
        guard types.isEmpty || !items.isEmpty, items.allSatisfy({ $0.types.allSatisfy(canPreserve) }) else { return nil }

        // A pasteboard item can lose its lazy representations as soon as another owner takes over.
        var saved: [NSPasteboardItem] = []
        for item in items {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return nil }
            }
            saved.append(copy)
        }

        let transfer = DictationPasteboard(board: board, saved: saved, text: text)
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: transfer.marker),
              item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")),
              item.setDataProvider(transfer, forTypes: [.string]),
              board.changeCount == generation else { return nil }
        let cleared = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == cleared else { return nil }
        guard board.writeObjects([item]) else {
            if board.changeCount == cleared, !saved.isEmpty { _ = board.writeObjects(saved) }
            return nil
        }
        transfer.generation = board.changeCount
        return transfer.ownsContents ? transfer : nil
    }

    var ownsContents: Bool {
        board.changeCount == generation && board.types?.contains(marker) == true && board.changeCount == generation
    }

    func restore() {
        guard ownsContents else { return }
        let cleared = board.prepareForNewContents(with: .currentHostOnly)
        if !saved.isEmpty, board.changeCount == cleared { _ = board.writeObjects(saved) }
    }
}
