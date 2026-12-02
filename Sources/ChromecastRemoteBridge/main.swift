import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import CoreBluetooth
import CoreGraphics
import Foundation
import IOKit.hid
import Speech
import SwiftUI

// MARK: - Paths & Logger

enum AppPaths {
    static let dataDir: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".local/share/chromecast-remote-mac", isDirectory: true)
    }()

    static var keymapURL: URL {
        dataDir.appendingPathComponent("keymap.json")
    }

    static var logURL: URL {
        dataDir.appendingPathComponent("bridge.log")
    }

    static var launchAgentURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("com.marzer.chromecast-remote-bridge.plist")
    }

    static let appExecutablePath = "/Applications/ChromecastRemoteBridge.app/Contents/MacOS/ChromecastRemoteBridge"
}

final class BridgeLogger {
    static let shared = BridgeLogger()
    private let queue = DispatchQueue(label: "com.marzer.chromecast-remote-bridge.logger")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private init() {
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
    }

    func log(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        queue.async {
            let url = AppPaths.logURL
            try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: url.path) {
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                       let size = attrs[.size] as? NSNumber,
                       size.intValue > 1_048_576 {
                        try? Data().write(to: url)
                    }
                    if let handle = try? FileHandle(forWritingTo: url) {
                        handle.seekToEndOfFile()
                        handle.write(data)
                        try? handle.close()
                    }
                } else {
                    try? data.write(to: url)
                }
            }
        }
    }
}

// MARK: - Keymap Configuration & Presets

struct KeyMapping: Codable, Equatable {
    let label: String
    let type: String // "key" | "media" | "mode_toggle" | "none"
    let keyCode: UInt16?
    let modifiers: [String]?
    let mediaKey: String?
    let repeatable: Bool?
}

struct ActionPreset: Identifiable {
    let id: Int
    let title: String
    let type: String
    let keyCode: UInt16?
    let modifiers: [String]?
    let mediaKey: String?
    let repeatable: Bool

    func matches(_ mapping: KeyMapping) -> Bool {
        guard mapping.type.lowercased() == type.lowercased() else { return false }
        switch type {
        case "key":
            let lhsMods = Set((modifiers ?? []).map { $0.lowercased() })
            let rhsMods = Set((mapping.modifiers ?? []).map { $0.lowercased() })
            return mapping.keyCode == keyCode && lhsMods == rhsMods
        case "double_modifier":
            let lhsMods = Set((modifiers ?? []).map { $0.lowercased() })
            let rhsMods = Set((mapping.modifiers ?? []).map { $0.lowercased() })
            return lhsMods == rhsMods
        case "media":
            return mapping.mediaKey?.lowercased() == mediaKey?.lowercased()
        case "mode_toggle", "remote_dictation", "none":
            return true
        default:
            return false
        }
    }

    func makeMapping(label: String) -> KeyMapping {
        KeyMapping(
            label: label,
            type: type,
            keyCode: keyCode,
            modifiers: modifiers,
            mediaKey: mediaKey,
            repeatable: repeatable
        )
    }
}

enum KeymapStore {
    static let orderedKeys: [(code: String, defaultLabel: String)] = [
        ("0x0042", "上方向键"),
        ("0x0043", "下方向键"),
        ("0x0044", "左方向键"),
        ("0x0045", "右方向键"),
        ("0x0041", "确认键 (OK)"),
        ("0x0224", "返回键"),
        ("0x0223", "主页键"),
        ("0x00E9", "音量加"),
        ("0x00EA", "音量减"),
        ("0x00E2", "静音键"),
        ("0x0077", "YouTube 键"),
        ("0x0078", "Netflix 键"),
        ("0x0189", "信号源键"),
        ("0x019E", "电源键"),
        ("voice", "语音控制键")
    ]

    static let presets: [ActionPreset] = [
        ActionPreset(id: 0, title: "上方向键", type: "key", keyCode: 126, modifiers: [], mediaKey: nil, repeatable: true),
        ActionPreset(id: 1, title: "下方向键", type: "key", keyCode: 125, modifiers: [], mediaKey: nil, repeatable: true),
        ActionPreset(id: 2, title: "左方向键", type: "key", keyCode: 123, modifiers: [], mediaKey: nil, repeatable: true),
        ActionPreset(id: 3, title: "右方向键", type: "key", keyCode: 124, modifiers: [], mediaKey: nil, repeatable: true),
        ActionPreset(id: 4, title: "回车确认 (Return)", type: "key", keyCode: 36, modifiers: [], mediaKey: nil, repeatable: false),
        ActionPreset(id: 5, title: "返回 / 退出 (Esc)", type: "key", keyCode: 53, modifiers: [], mediaKey: nil, repeatable: false),
        ActionPreset(id: 6, title: "空格键 (Space)", type: "key", keyCode: 49, modifiers: [], mediaKey: nil, repeatable: false),
        ActionPreset(id: 7, title: "调高系统音量", type: "media", keyCode: nil, modifiers: nil, mediaKey: "volume_up", repeatable: true),
        ActionPreset(id: 8, title: "调低系统音量", type: "media", keyCode: nil, modifiers: nil, mediaKey: "volume_down", repeatable: true),
        ActionPreset(id: 9, title: "系统静音", type: "media", keyCode: nil, modifiers: nil, mediaKey: "mute", repeatable: false),
        ActionPreset(id: 10, title: "播放 / 暂停", type: "media", keyCode: nil, modifiers: nil, mediaKey: "play_pause", repeatable: false),
        ActionPreset(id: 11, title: "下一曲", type: "media", keyCode: nil, modifiers: nil, mediaKey: "next", repeatable: false),
        ActionPreset(id: 12, title: "上一曲", type: "media", keyCode: nil, modifiers: nil, mediaKey: "previous", repeatable: false),
        ActionPreset(id: 13, title: "聚焦搜索 (⌘ Space)", type: "key", keyCode: 49, modifiers: ["command"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 14, title: "调度中心 (⌃ ↑)", type: "key", keyCode: 126, modifiers: ["control"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 15, title: "锁定屏幕 (⌃ ⌘ Q)", type: "key", keyCode: 12, modifiers: ["control", "command"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 18, title: "双击 ⌥ Option（输入法语音）", type: "double_modifier", keyCode: nil, modifiers: ["option"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 19, title: "双击 ⌘ Command", type: "double_modifier", keyCode: nil, modifiers: ["command"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 20, title: "双击 ⌃ Control", type: "double_modifier", keyCode: nil, modifiers: ["control"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 21, title: "双击 ⇧ Shift", type: "double_modifier", keyCode: nil, modifiers: ["shift"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 22, title: "双击 fn", type: "double_modifier", keyCode: nil, modifiers: ["function"], mediaKey: nil, repeatable: false),
        ActionPreset(id: 23, title: "遥控器麦克风语音输入", type: "remote_dictation", keyCode: nil, modifiers: nil, mediaKey: nil, repeatable: false),
        ActionPreset(id: 17, title: "切换飞鼠模式", type: "mode_toggle", keyCode: nil, modifiers: nil, mediaKey: "mouse_mode", repeatable: false),
        ActionPreset(id: 16, title: "不响应此按键", type: "none", keyCode: nil, modifiers: nil, mediaKey: nil, repeatable: false)
    ]

    static let defaultMappings: [String: KeyMapping] = [
        "0x0042": KeyMapping(label: "上方向键", type: "key", keyCode: 126, modifiers: [], mediaKey: nil, repeatable: true),
        "0x0043": KeyMapping(label: "下方向键", type: "key", keyCode: 125, modifiers: [], mediaKey: nil, repeatable: true),
        "0x0044": KeyMapping(label: "左方向键", type: "key", keyCode: 123, modifiers: [], mediaKey: nil, repeatable: true),
        "0x0045": KeyMapping(label: "右方向键", type: "key", keyCode: 124, modifiers: [], mediaKey: nil, repeatable: true),
        "0x0041": KeyMapping(label: "确认 OK", type: "key", keyCode: 36, modifiers: [], mediaKey: nil, repeatable: false),
        "0x0224": KeyMapping(label: "返回 Back", type: "key", keyCode: 53, modifiers: [], mediaKey: nil, repeatable: false),
        "0x0223": KeyMapping(label: "主页 Home", type: "key", keyCode: 49, modifiers: [], mediaKey: nil, repeatable: false),
        "0x00E9": KeyMapping(label: "音量 +", type: "media", keyCode: nil, modifiers: nil, mediaKey: "volume_up", repeatable: true),
        "0x00EA": KeyMapping(label: "音量 -", type: "media", keyCode: nil, modifiers: nil, mediaKey: "volume_down", repeatable: true),
        "0x00E2": KeyMapping(label: "静音", type: "media", keyCode: nil, modifiers: nil, mediaKey: "mute", repeatable: false),
        "0x0077": KeyMapping(label: "YouTube (播放/暂停)", type: "media", keyCode: nil, modifiers: nil, mediaKey: "play_pause", repeatable: false),
        "0x0078": KeyMapping(label: "Netflix (下一曲)", type: "media", keyCode: nil, modifiers: nil, mediaKey: "next", repeatable: false),
        "0x0189": KeyMapping(label: "信号源 Input 键", type: "mode_toggle", keyCode: nil, modifiers: nil, mediaKey: "mouse_mode", repeatable: false),
        "0x019E": KeyMapping(label: "开关机键", type: "key", keyCode: 12, modifiers: ["control", "command"], mediaKey: nil, repeatable: false),
        "voice": KeyMapping(label: "语音键 (遥控器听写)", type: "remote_dictation", keyCode: nil, modifiers: nil, mediaKey: nil, repeatable: false)
    ]

    static func loadOrCreate() -> [String: KeyMapping] {
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        let url = AppPaths.keymapURL
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                let decoded = try JSONDecoder().decode([String: KeyMapping].self, from: data)
                var normalized = normalizeKeys(decoded)
                var changed = false

                for (code, defaultMapping) in defaultMappings where normalized[code] == nil {
                    normalized[code] = defaultMapping
                    changed = true
                }

                // 若 0x0189 仍为旧默认「上一曲」，自动升级为「切换鼠标模式（飞鼠）」
                if let inputMapping = normalized["0x0189"],
                   inputMapping.type == "media",
                   inputMapping.mediaKey == "previous",
                   inputMapping.label.contains("信号源 Input") {
                    normalized["0x0189"] = defaultMappings["0x0189"]
                    changed = true
                }

                if changed {
                    save(normalized)
                }
                return normalized
            } catch {
                BridgeLogger.shared.log("读取 keymap.json 失败，使用内置默认映射: \(error.localizedDescription)")
                return defaultMappings
            }
        }

        save(defaultMappings)
        BridgeLogger.shared.log("已生成默认 keymap.json: \(url.path)")
        return defaultMappings
    }

    static func save(_ mappings: [String: KeyMapping]) {
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(mappings) {
            try? data.write(to: AppPaths.keymapURL, options: .atomic)
        }
    }

    private static func normalizeKeys(_ raw: [String: KeyMapping]) -> [String: KeyMapping] {
        var result: [String: KeyMapping] = [:]
        for (k, v) in raw {
            if k.lowercased().hasPrefix("0x"),
               let val = UInt16(k.dropFirst(2), radix: 16) {
                result[String(format: "0x%04X", val)] = v
            } else {
                result[k.lowercased()] = v
            }
        }
        return result
    }

    static func formatShortcut(keyCode: UInt16, modifiers: [String]) -> String {
        var symbols: [String] = []
        let lowerMods = Set(modifiers.map { $0.lowercased() })
        if lowerMods.contains("function") || lowerMods.contains("fn") { symbols.append("fn") }
        if lowerMods.contains("control") || lowerMods.contains("ctrl") { symbols.append("⌃") }
        if lowerMods.contains("option") || lowerMods.contains("alt") { symbols.append("⌥") }
        if lowerMods.contains("shift") { symbols.append("⇧") }
        if lowerMods.contains("command") || lowerMods.contains("cmd") { symbols.append("⌘") }
        symbols.append(keyName(for: keyCode))
        return symbols.joined(separator: " ")
    }

    static func formatDoubleModifier(_ modifier: String) -> String {
        switch modifier.lowercased() {
        case "command", "cmd": return "双击 ⌘ Command"
        case "option", "alt": return "双击 ⌥ Option"
        case "control", "ctrl": return "双击 ⌃ Control"
        case "shift": return "双击 ⇧ Shift"
        case "function", "fn": return "双击 fn"
        default: return "双击 \(modifier)"
        }
    }

    static func singleModifierName(from flags: NSEvent.ModifierFlags) -> String? {
        let relevant = flags.intersection([.command, .option, .control, .shift, .function])
        switch relevant {
        case .command: return "command"
        case .option: return "option"
        case .control: return "control"
        case .shift: return "shift"
        case .function: return "function"
        default: return nil
        }
    }

    static func modifierNames(from flags: NSEvent.ModifierFlags) -> [String] {
        var result: [String] = []
        if flags.contains(.control) { result.append("control") }
        if flags.contains(.option) { result.append("option") }
        if flags.contains(.shift) { result.append("shift") }
        if flags.contains(.command) { result.append("command") }
        return result
    }

    static func keyName(for keyCode: UInt16) -> String {
        let map: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
            50: "`", 51: "Delete", 53: "Esc",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 109: "F10", 111: "F12", 115: "Home", 116: "PageUp",
            117: "FwdDel", 118: "F4", 119: "End", 120: "F2", 121: "PageDown",
            122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}

// MARK: - System Event Poster

enum DictationDelivery {
    case confirmed, dispatched, unconfirmed
}

enum SystemEventPoster {
    private static let mediaKeyCodes: [String: Int32] = [
        "volume_up": 0,    // NX_KEYTYPE_SOUND_UP
        "volume_down": 1,  // NX_KEYTYPE_SOUND_DOWN
        "mute": 7,         // NX_KEYTYPE_MUTE
        "play_pause": 16,  // NX_KEYTYPE_PLAY
        "next": 17,        // NX_KEYTYPE_NEXT
        "previous": 18     // NX_KEYTYPE_PREVIOUS
    ]

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    static func perform(_ mapping: KeyMapping) {
        switch mapping.type.lowercased() {
        case "key":
            guard let keyCode = mapping.keyCode else { return }
            postKey(keyCode: keyCode, modifierNames: mapping.modifiers ?? [])
        case "double_modifier":
            guard let modName = mapping.modifiers?.first else { return }
            postDoubleModifier(modName)
        case "media":
            guard let mediaName = mapping.mediaKey?.lowercased(),
                  let keyType = mediaKeyCodes[mediaName] else { return }
            postMediaKey(keyType)
        case "mode_toggle", "none":
            break
        default:
            break
        }
    }

    static func postMuteTest() {
        postMediaKey(7)
    }

    @MainActor static func pasteText(_ text: String, replacing insertion: DictationTarget.Insertion? = nil,
                                     continuing previous: DictationTarget.Insertion? = nil,
                                     pasteboard: NSPasteboard = .general, onConfirmed: ((DictationTarget.Insertion) -> Void)? = nil,
                                     frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                                     while isCurrent: () -> Bool) async -> DictationDelivery {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isCurrent(), !Task.isCancelled,
              isAccessibilityTrusted(), !IsSecureEventInputEnabled() else { return .unconfirmed }

        guard let target = insertion?.target ?? DictationTarget.capture(frontmostPID: frontmostPID) else { return .unconfirmed }
        let field = target.focusedField()
        if let insertion {
            guard let field, insertion.selectOriginal(in: field) else { return .unconfirmed }
        }
        let before = field.flatMap { DictationTarget.position(in: $0, checkPlaceholder: insertion == nil) }
        if let insertion, before?.location != insertion.location || before?.length != insertion.original.utf16.count { return .unconfirmed }

        let addComma = insertion == nil && previous.map {
            $0.ends(in: field, at: before) && DictationPunctuation.needsComma(after: $0.original, before: text)
        } == true
        let input = addComma ? "，" + text : text
        // 旧版借助下面的快捷键输入，恢复剪贴板时可能覆盖其他应用刚复制的内容。
        let transfer = DictationPasteboard.prepare(input, on: pasteboard)
        defer { transfer?.restore() }
        guard isCurrent(), !Task.isCancelled, !addComma || previous?.canReplace == true else { return .unconfirmed }

        // 通过真实编辑事件提交整段文字。直接设置 AXValue 可能只更新画面，遗漏网页的 input 事件。
        if let transfer {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false),
                  isCurrent(), target.acceptsKeyboardInput, transfer.ownsContents,
                  insertion == nil || insertion?.target.focusedField() != nil else { return .unconfirmed }
            // Cmd + V
            for event in [down, up] {
                event.flags = .maskCommand
                event.postToPid(target.pid)
            }
        } else {
            // 保密或尚未兑现的剪贴板内容必须原样保留。
            for (index, character) in input.enumerated() {
                if index.isMultiple(of: 12) {
                    if index > 0 { try? await Task.sleep(for: .milliseconds(12)) }
                    guard isCurrent(), !Task.isCancelled, target.acceptsKeyboardInput else { return .unconfirmed }
                }
                guard let events = unicodeEvents(for: String(character)) else { return .unconfirmed }
                for event in events { event.postToPid(target.pid) }
            }
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        var confirmation = DictationTarget.Confirmation()
        var readAt: ContinuousClock.Instant?
        while clock.now < deadline {
            guard isCurrent(), !Task.isCancelled else { return .unconfirmed }
            if let field, let before, target.focusedField() != nil {
                let matches = DictationTarget.containsInsertedText(input, in: field, from: before, changedDuringInput: false)
                if confirmation.observe(matches, at: clock.now) {
                    if let onConfirmed, let receipt = target.insertion(of: text, afterPrefixOfLength: addComma ? 1 : 0, from: before, in: field) { onConfirmed(receipt) }
                    return .confirmed
                }
            } else {
                if transfer == nil { return .unconfirmed }
                if transfer?.wasRead == true {
                    if let readAt, clock.now - readAt >= .milliseconds(180) { return .dispatched }
                    if readAt == nil { readAt = clock.now }
                }
            }
            if transfer?.ownsContents == false { return .unconfirmed }
            try? await Task.sleep(for: .milliseconds(35))
        }
        return transfer?.wasRead == true ? .dispatched : .unconfirmed
    }

    static func unicodeEvents(for text: String) -> [CGEvent]? {
        let units = Array(text.utf16)
        var events: [CGEvent] = []
        var start = 0
        while start < units.count {
            var end = min(start + 20, units.count)
            if end < units.count, (0xDC00...0xDFFF).contains(units[end]) { end -= 1 }
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return nil }
            units.withUnsafeBufferPointer { buffer in
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: end - start, unicodeString: buffer.baseAddress! + start)
                }
            }
            events.append(contentsOf: [down, up])
            start = end
        }
        return events
    }

    private static func postKey(keyCode: UInt16, modifierNames: [String]) {
        var flags: CGEventFlags = []
        for name in modifierNames {
            switch name.lowercased() {
            case "command", "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option", "alt": flags.insert(.maskAlternate)
            case "control", "ctrl": flags.insert(.maskControl)
            default: break
            }
        }

        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func postDoubleModifier(_ modifierName: String) {
        let spec: (keyCode: UInt16, rawFlags: UInt64)?
        switch modifierName.lowercased() {
        case "command", "cmd":
            spec = (55, CGEventFlags.maskCommand.rawValue | 0x08 | 0x100)
        case "shift":
            spec = (56, CGEventFlags.maskShift.rawValue | 0x02 | 0x100)
        case "option", "alt":
            spec = (58, CGEventFlags.maskAlternate.rawValue | 0x20 | 0x100)
        case "control", "ctrl":
            spec = (59, CGEventFlags.maskControl.rawValue | 0x01 | 0x100)
        case "function", "fn":
            spec = (63, CGEventFlags.maskSecondaryFn.rawValue | 0x100)
        default:
            spec = nil
        }
        guard let spec else { return }

        let source = CGEventSource(stateID: .hidSystemState)

        func sendTap(at delay: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let down = CGEvent(keyboardEventSource: source, virtualKey: spec.keyCode, keyDown: true) {
                    down.type = .flagsChanged
                    down.flags = CGEventFlags(rawValue: spec.rawFlags)
                    down.post(tap: .cghidEventTap)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    if let up = CGEvent(keyboardEventSource: source, virtualKey: spec.keyCode, keyDown: false) {
                        up.type = .flagsChanged
                        up.flags = CGEventFlags(rawValue: 0x100)
                        up.post(tap: .cghidEventTap)
                    }
                }
            }
        }

        sendTap(at: 0)
        sendTap(at: 0.14)
    }

    private static func postMediaKey(_ keyType: Int32) {
        postSystemDefinedMediaEvent(keyType: keyType, isDown: true)
        postSystemDefinedMediaEvent(keyType: keyType, isDown: false)
    }

    private static func postSystemDefinedMediaEvent(keyType: Int32, isDown: Bool) {
        let stateFlag: Int32 = isDown ? 0xA : 0xB
        let data1 = Int((keyType << 16) | (stateFlag << 8))
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        )?.cgEvent else {
            return
        }
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Mouse Mode Controller (60fps Smooth Cursor & Clicks)

final class MouseModeController {
    private var initialDelayTimer: Timer?
    private var moveTimer: Timer?
    private var safetyTimer: Timer?
    private var directionX: CGFloat = 0
    private var directionY: CGFloat = 0
    private var moveStartedAt: Date = Date()
    private var virtualPosition: CGPoint?

    func startMoving(dx: CGFloat, dy: CGFloat) {
        stopMoving()
        directionX = dx
        directionY = dy
        moveStartedAt = Date()
        virtualPosition = CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)

        // 短按立即微移 16pt，方便精确点按图标/按钮
        moveCursor(deltaX: dx * 16.0, deltaY: dy * 16.0)

        initialDelayTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.moveStartedAt = Date()
            self.moveTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                let elapsed = min(max(Date().timeIntervalSince(self.moveStartedAt), 0), 0.5)
                let progress = elapsed / 0.5
                let speedPerFrame = 6.0 + (20.0 - 6.0) * CGFloat(progress)
                self.moveCursor(deltaX: self.directionX * speedPerFrame, deltaY: self.directionY * speedPerFrame)
            }
        }

        safetyTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
            self?.stopMoving()
        }
    }

    func stopMoving() {
        initialDelayTimer?.invalidate()
        initialDelayTimer = nil
        moveTimer?.invalidate()
        moveTimer = nil
        safetyTimer?.invalidate()
        safetyTimer = nil
        directionX = 0
        directionY = 0
    }

    func postLeftClick() {
        postClick(button: .left, downType: .leftMouseDown, upType: .leftMouseUp)
    }

    func postRightClick() {
        postClick(button: .right, downType: .rightMouseDown, upType: .rightMouseUp)
    }

    private func moveCursor(deltaX: CGFloat, deltaY: CGFloat) {
        let base = virtualPosition ?? CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)
        let candidate = CGPoint(x: base.x + deltaX, y: base.y + deltaY)
        let target = clampedToActiveDisplays(candidate, current: base)
        virtualPosition = target

        let stepDeltaX = Int64((target.x - base.x).rounded())
        let stepDeltaY = Int64((target.y - base.y).rounded())

        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: target,
            mouseButton: .left
        ) {
            moveEvent.setIntegerValueField(.mouseEventDeltaX, value: stepDeltaX)
            moveEvent.setIntegerValueField(.mouseEventDeltaY, value: stepDeltaY)
            moveEvent.post(tap: .cghidEventTap)
        }
    }

    private func postClick(button: CGMouseButton, downType: CGEventType, upType: CGEventType) {
        let current = CGEvent(source: nil)?.location ?? virtualPosition ?? CGPoint(x: 400, y: 400)
        if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: current, mouseButton: button),
           let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: current, mouseButton: button) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func clampedToActiveDisplays(_ candidate: CGPoint, current: CGPoint) -> CGPoint {
        var displayCount: UInt32 = 0
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displayIDs, &displayCount) == .success, displayCount > 0 else {
            return candidate
        }

        let boundsList = (0..<Int(displayCount)).map { CGDisplayBounds(displayIDs[$0]) }
        if boundsList.contains(where: { $0.contains(candidate) }) {
            return candidate
        }

        let fallbackBounds = boundsList.first(where: { $0.contains(current) }) ?? boundsList[0]
        let clampedX = min(max(candidate.x, fallbackBounds.minX), max(fallbackBounds.minX, fallbackBounds.maxX - 1))
        let clampedY = min(max(candidate.y, fallbackBounds.minY), max(fallbackBounds.minY, fallbackBounds.maxY - 1))
        return CGPoint(x: clampedX, y: clampedY)
    }
}

// MARK: - Voice Recognition Floating Overlay (RemoteHub Style)

enum RemoteVoiceOverlayState: Equatable {
    case hidden
    case preparing
    case recording
    case finalizing
    case writing
    case completed(String)
    case failed(String)
    case unconfirmed(String, dispatched: Bool)
    case retrying
    case review(original: String, candidate: String, canReplace: Bool, note: String?)
    case notice(String)

    var progressLabel: String? {
        switch self {
        case .preparing: "准备听写"
        case .finalizing: "正在识别"
        case .writing: "正在输入"
        default: nil
        }
    }
}

final class RemoteVoiceOverlayModel: ObservableObject {
    @Published var state: RemoteVoiceOverlayState = .hidden
    @Published var transcript: String = ""
    @Published var stablePrefix = ""
    @Published var levels = DictationLevelMeter().levels
    @Published var canRetry = false
    var showsPreview: Bool {
        switch state {
        case .recording, .finalizing, .writing: !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: false
        }
    }
    var onFinishAndPaste: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopy: ((String, Bool) -> Void)?
    var onRetry: (() -> Void)?
    var onKeep: (() -> Void)?
    var onCopyCandidate: (() -> Void)?
    var onReplace: (() -> Void)?
}

private enum RemoteVoiceOverlayLayout {
    static let compactScale: CGFloat = 0.5
    static let compactInset: CGFloat = 7
    static let controlsWidth: CGFloat = 54 + 70 * 2 + 8 * 2
    static let messageWidth: CGFloat = 342
    static let previewWidth: CGFloat = 596
}

final class RemoteVoiceOverlayController {
    let model = RemoteVoiceOverlayModel()
    private let visibleFrame: () -> NSRect?
    private var panel: RemoteVoiceFloatingPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var meter = DictationLevelMeter()
    private var contentSize = NSSize.zero

    init(visibleFrame: @escaping () -> NSRect? = { (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame }) {
        self.visibleFrame = visibleFrame
    }

    var onFinishAndPaste: (() -> Void)? {
        didSet { model.onFinishAndPaste = onFinishAndPaste }
    }
    var onCancel: (() -> Void)? { didSet { model.onCancel = onCancel } }
    var onCopy: ((String, Bool) -> Void)? { didSet { model.onCopy = onCopy } }
    var onRetry: (() -> Void)? { didSet { model.onRetry = onRetry } }
    var onKeep: (() -> Void)? { didSet { model.onKeep = onKeep } }
    var onCopyCandidate: (() -> Void)? { didSet { model.onCopyCandidate = onCopyCandidate } }
    var onReplace: (() -> Void)? { didSet { model.onReplace = onReplace } }

    func showPreparing() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.transcript = ""
        model.stablePrefix = ""
        model.canRetry = false
        model.state = .preparing
        presentPanel()
    }

    func showRecording(transcript: String = "") {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.transcript = transcript
        model.stablePrefix = ""
        meter = DictationLevelMeter()
        model.levels = meter.levels
        model.state = .recording
        presentPanel()
    }

    func updateLevels(_ samples: [Float]) {
        if model.state == .recording, meter.append(samples) { model.levels = meter.levels }
    }

    func updateTranscript(_ text: String, stablePrefix: String) {
        guard model.state == .recording else { return }
        model.transcript = text
        model.stablePrefix = stablePrefix
        presentPanel()
    }

    func showFinalizing() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.state = .finalizing
        presentPanel()
    }

    func showWriting(_ text: String) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.transcript = text
        model.stablePrefix = text
        model.state = .writing
        presentPanel()
    }

    func showCompleted(_ text: String, canRetry: Bool = false) {
        hideWorkItem?.cancel()
        model.transcript = text
        model.canRetry = canRetry
        model.state = .completed(text)
        presentPanel()
        scheduleAutoHide(after: canRetry ? 4.5 : 1.35)
    }

    func showFailed(_ message: String) {
        hideWorkItem?.cancel()
        model.state = .failed(message)
        presentPanel()
        scheduleAutoHide(after: 2.0)
    }

    func showUnconfirmed(_ text: String, dispatched: Bool, canRetry: Bool = false) {
        hideWorkItem?.cancel()
        model.canRetry = canRetry
        model.state = .unconfirmed(text, dispatched: dispatched)
        presentPanel()
        scheduleAutoHide(after: 7)
    }

    func showRetrying() {
        hideWorkItem?.cancel()
        model.state = .retrying
        presentPanel()
    }

    func showReview(original: String, candidate: String, canReplace: Bool, note: String?) {
        hideWorkItem?.cancel()
        model.state = .review(original: original, candidate: candidate, canReplace: canReplace, note: note)
        presentPanel()
    }

    func showNotice(_ text: String) {
        hideWorkItem?.cancel()
        model.state = .notice(text)
        presentPanel()
        scheduleAutoHide(after: 3)
    }

    func dismissUnconfirmed() {
        if case .unconfirmed = model.state { hideImmediately() }
    }

    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.state = .hidden
        model.transcript = ""
        panel?.resignKey()
        panel?.orderOut(nil)
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.hideImmediately()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func presentPanel() {
        let panel = self.panel ?? makePanel()
        let preview = model.showsPreview
        let designWidth: CGFloat
        var designHeight: CGFloat = preview ? 252 : 96
        var scale = RemoteVoiceOverlayLayout.compactScale
        switch model.state {
        case .preparing, .recording, .finalizing, .writing: designWidth = preview ? 656 : 266
        case .unconfirmed: designWidth = model.canRetry ? 560 : 448
        case .completed: designWidth = model.canRetry ? 440 : 356
        case .failed, .retrying, .notice: designWidth = 486
        case .review:
            designWidth = 420
            designHeight = 220
            scale = 1
        default: designWidth = 356
        }
        let size = NSSize(
            width: designWidth * scale + RemoteVoiceOverlayLayout.compactInset * 2,
            height: designHeight * scale + RemoteVoiceOverlayLayout.compactInset * 2
        )
        switch model.state {
        case .recording, .unconfirmed, .review, .retrying: panel.ignoresMouseEvents = false
        case .completed: panel.ignoresMouseEvents = !model.canRetry
        default: panel.ignoresMouseEvents = true
        }
        let resized = size != contentSize
        if resized {
            contentSize = size
            let content = AnyView(
                RemoteVoiceOverlayView(model: model)
                    .frame(
                        width: designWidth,
                        height: designHeight
                    )
                    .scaleEffect(scale)
                    .frame(
                        width: designWidth * scale,
                        height: designHeight * scale
                    )
                    .padding(RemoteVoiceOverlayLayout.compactInset)
                    .frame(width: size.width, height: size.height)
            )
            panel.contentView = NSHostingView(rootView: content)
        }

        if let visibleFrame = visibleFrame() {
            let frame = NSRect(x: (visibleFrame.midX - size.width / 2).rounded(),
                               y: (visibleFrame.minY + 24 - RemoteVoiceOverlayLayout.compactInset).rounded(),
                               width: size.width, height: size.height)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> RemoteVoiceFloatingPanel {
        let panel = RemoteVoiceFloatingPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .transient, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        self.panel = panel
        return panel
    }
}

private final class RemoteVoiceFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct RemoteVoiceOverlayView: View {
    @ObservedObject var model: RemoteVoiceOverlayModel
    @State private var isCapsuleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isAnimating: Bool {
        switch model.state {
        case .recording, .finalizing: return true
        default: return false
        }
    }

    var body: some View {
        Group {
            switch model.state {
            case .hidden:
                EmptyView()
            case .completed:
                RemoteVoiceSurface(tone: .accent) {
                    HStack(spacing: 18) {
                        Label(model.canRetry ? "已输入" : "已输入 · 遥控器语音", systemImage: "checkmark")
                        if model.canRetry { retryButton }
                    }.font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
            case .unconfirmed(let text, let dispatched):
                RemoteVoiceSurface {
                    HStack(spacing: 16) {
                        Text(dispatched ? "已发送到光标" : "未确认写入")
                        Button("复制听写") { model.onCopy?(text, dispatched) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("复制这次听写")
                        if model.canRetry { retryButton }
                    }
                    .font(.system(size: 24, weight: .semibold))
                }
            case .retrying:
                RemoteVoiceSurface {
                    HStack(spacing: 18) {
                        Text("正在用常用词重识别")
                        Button("取消") { model.onKeep?() }.buttonStyle(.plain)
                    }.font(.system(size: 24, weight: .medium))
                }
            case .notice(let message):
                RemoteVoiceSurface { Text(message).font(.system(size: 24, weight: .medium)) }
            case .review(let original, let candidate, let canReplace, let note):
                DictationReviewView(original: original, candidate: candidate, canReplace: canReplace, note: note,
                                    keep: { model.onKeep?() }, copy: { model.onCopyCandidate?() }, replace: { model.onReplace?() })
            default:
                VStack(spacing: 8) {
                    if model.showsPreview {
                        transcriptPreview
                    }
                    unifiedCapsule
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var retryButton: some View {
        Button("常用词重识别") { model.onRetry?() }.buttonStyle(.plain).underline()
    }

    private var transcriptPreview: some View {
        let tail = model.transcript.suffix(66)
        let stableCount = max(0, model.stablePrefix.count - (model.transcript.count - tail.count))
        let stable = Text(String(tail.prefix(stableCount))).foregroundColor(.primary)
        let tentative = Text(String(tail.dropFirst(stableCount))).foregroundColor(.secondary)
        return RemoteVoiceSurface(form: .preview) {
            Text("\(stable)\(tentative)")
                .font(.system(size: 26, weight: .medium))
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .truncationMode(.head)
                .accessibilityLabel(model.transcript)
                .frame(width: RemoteVoiceOverlayLayout.previewWidth, alignment: .leading)
                .padding(.vertical, 4)
        }
    }

    private var unifiedCapsule: some View {
        let isError: Bool = {
            if case .failed = model.state { return true }
            return false
        }()

        return RemoteVoiceSurface {
            Group {
                if case .failed(let message) = model.state {
                    Text(message)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.red)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if model.state == .recording && isCapsuleHovered {
                    HStack(spacing: 20) {
                        Text("正在听")
                        Button("取消") { model.onCancel?() }
                        Button("完成") { model.onFinishAndPaste?() }
                            .foregroundStyle(Color.accentColor)
                    }
                    .font(.system(size: 24, weight: .semibold))
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                } else if let label = model.state.progressLabel {
                    HStack(spacing: 14) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(label).font(.system(size: 24, weight: .medium))
                    }
                } else {
                    recordingIndicators
                }
            }
            .frame(
                width: isError ? RemoteVoiceOverlayLayout.messageWidth : RemoteVoiceOverlayLayout.controlsWidth,
                height: 54
            )
        }
        .onHover { isCapsuleHovered = $0 }
    }

    private var recordingIndicators: some View {
        HStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isAnimating || reduceMotion)) { context in
                let phase = isAnimating && !reduceMotion
                    ? context.date.timeIntervalSinceReferenceDate * .pi * 2 / 1.4 : 0
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.78)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: model.state == .finalizing ? "hourglass" : "mic.fill")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(width: 52, height: 52)
                .scaleEffect(1 + sin(phase) * 0.035)
            }
            .frame(width: 54, height: 54)
            Text("正在听").font(.system(size: 24, weight: .semibold)).fixedSize()
            RemoteVoiceWaveformDecoration(levels: model.levels)
                .frame(width: 60, height: 44)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在聆听，遥控器返回键取消")
    }
}

private struct RemoteVoiceSurface<Content: View>: View {
    enum Tone { case standard, accent }
    enum Form { case capsule, preview }
    var tone: Tone = .standard
    var form: Form = .capsule
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .padding(.bottom, form == .preview ? 12 : 0)
            .background {
                shape
                    .fill(
                        tone == .accent
                            ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            : AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                    )
                    .overlay {
                        if tone == .standard {
                            shape.fill(Color.accentColor.opacity(0.06))
                        }
                    }
            }
            .overlay {
                shape.stroke(Color.accentColor.opacity(0.24), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 8)
    }

    private var shape: RemoteVoiceSurfaceShape {
        RemoteVoiceSurfaceShape(isPreview: form == .preview)
    }
}

private struct RemoteVoiceSurfaceShape: Shape {
    let isPreview: Bool
    func path(in rect: CGRect) -> Path {
        guard isPreview else { return Capsule().path(in: rect) }
        let pointerHeight: CGFloat = 12
        let bottom = rect.maxY - pointerHeight
        let radius = min(16, rect.width / 2, (bottom - rect.minY) / 2)
        let halfPointer = min(12, max(0, rect.width / 2 - radius))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + radius),
                          control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: bottom - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: bottom),
                          control: CGPoint(x: rect.maxX, y: bottom))
        path.addLine(to: CGPoint(x: rect.midX + halfPointer, y: bottom))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX - halfPointer, y: bottom))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: bottom - radius),
                          control: CGPoint(x: rect.minX, y: bottom))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private struct RemoteVoiceWaveformDecoration: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let middle = size.height / 2
            let step = size.width / CGFloat(levels.count)

            Path { path in
                for (index, level) in levels.enumerated() {
                    let x = (CGFloat(index) + 0.5) * step
                    let halfHeight = 2 + CGFloat(level) * (middle - 3)
                    path.move(to: CGPoint(x: x, y: middle - halfHeight))
                    path.addLine(to: CGPoint(x: x, y: middle + halfHeight))
                }
            }
            .stroke(
                LinearGradient(
                    stops: [
                        .init(color: Color.accentColor.opacity(0.60), location: 0),
                        .init(color: Color.accentColor, location: 0.24),
                        .init(color: Color.accentColor, location: 0.50),
                        .init(color: Color.accentColor, location: 0.76),
                        .init(color: Color.accentColor.opacity(0.60), location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 3, lineCap: .round)
            )
        }
        .mask {
            LinearGradient(
                colors: [.clear, .white, .white, .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Mode Switch HUD Overlay

final class ModeHUDPanel {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var hideWorkItem: DispatchWorkItem?

    func show(message: String) {
        ensurePanel()
        guard let panel else { return }

        label.stringValue = message
        label.sizeToFit()
        let width = max(240, min(520, label.frame.width + 36))
        let height: CGFloat = 44

        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let originX = screenFrame.midX - width / 2.0
        let originY = screenFrame.minY + 72.0

        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
        if let container = panel.contentView {
            label.frame = NSRect(x: 18, y: (height - label.frame.height) / 2.0, width: width - 36, height: label.frame.height)
            container.layer?.cornerRadius = height / 2.0
        }

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self?.panel?.animator().alphaValue = 0
            }, completionHandler: {
                self?.panel?.orderOut(nil)
            })
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func ensurePanel() {
        if panel != nil { return }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 320, height: 44))
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 22
        container.layer?.masksToBounds = true
        container.autoresizingMask = [.width, .height]

        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        container.addSubview(label)

        p.contentView = container
        panel = p
    }
}

// MARK: - Log Stream Monitor

enum ChromecastRemote {
    static let vendorID = 0x18D1
    static let productID = 0x9450
    static let hidMatches: [[String: Any]] = [kIOHIDTransportBluetoothValue, kIOHIDTransportBluetoothLowEnergyValue].map {
        [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID, kIOHIDTransportKey: $0]
    }

    static func matchesPnP(_ data: Data) -> Bool {
        let bytes = Array(data)
        guard bytes.count == 7, bytes[0] == 1 || bytes[0] == 2 else { return false }
        let vendor = Int(bytes[1]) | Int(bytes[2]) << 8
        let product = Int(bytes[3]) | Int(bytes[4]) << 8
        return vendor == vendorID && product == productID
    }

    static func matchesName(_ name: String?) -> Bool {
        guard let name else { return false }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["chromecast remote", "chromecast voice remote", "chromecast with google tv remote"].contains(normalized)
    }

    static func nextCandidate(_ live: [(id: UUID, name: String?)], excluding skipped: Set<UUID>) -> UUID? {
        live.filter { !skipped.contains($0.id) }.min {
            let lhs = matchesName($0.name), rhs = matchesName($1.name)
            return lhs == rhs ? $0.id.uuidString < $1.id.uuidString : lhs
        }?.id
    }
}

enum RemoteKeyState {
    case disconnected, ready, needsPermission, unavailable
}

final class RemoteKeyMonitor {
    private var manager: IOHIDManager?
    private var devices: [UInt: IOReturn] = [:]
    private var owner: UInt?
    private var managerDenied = false
    private var lastAccessGranted = false
    private var activeUsage: UInt16?
    private var repeatInitialTimer: Timer?
    private var repeatIntervalTimer: Timer?
    private var repeatSafetyTimer: Timer?

    var onUsageReceived: ((UInt16, Bool) -> Void)?
    var onUsageReleased: ((UInt16) -> Void)?
    var onStatusChanged: ((RemoteKeyState) -> Void)?

    var state: RemoteKeyState {
        if devices.values.contains(kIOReturnSuccess) { return .ready }
        if managerDenied || devices.values.contains(where: Self.permissionDenied) { return .needsPermission }
        return devices.isEmpty ? .disconnected : .unavailable
    }

    private static func permissionDenied(_ result: IOReturn) -> Bool {
        result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged
    }

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        self.manager = manager
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerSetDeviceMatchingMultiple(manager, ChromecastRemote.hidMatches as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context else { return }
            let monitor = Unmanaged<RemoteKeyMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.deviceAdded(UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()), result: result)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let monitor = Unmanaged<RemoteKeyMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.deviceRemoved(UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()))
        }, context)
        IOHIDManagerRegisterInputReportCallback(manager, { context, result, sender, type, reportID, report, length in
            guard let context, let sender, result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                  reportID == 2, length == 2 || length == 3 else { return }
            let monitor = Unmanaged<RemoteKeyMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.receive(Data(bytes: report, count: length), reportID: reportID, from: UInt(bitPattern: sender))
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        managerDenied = Self.permissionDenied(IOHIDManagerOpen(manager, 0))
        lastAccessGranted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        onStatusChanged?(state)
    }

    func stop() {
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, 0)
            self.manager = nil
        }
        resetPressedState()
        devices.removeAll()
        managerDenied = false
        onStatusChanged?(state)
    }

    func retryAfterPermissionChange() {
        guard state == .needsPermission else { return }
        let granted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        if granted && !lastAccessGranted { stop(); start() }
        lastAccessGranted = granted
    }

    func deviceAdded(_ id: UInt, result: IOReturn) {
        devices[id] = result
        onStatusChanged?(state)
    }

    func deviceRemoved(_ id: UInt) {
        devices.removeValue(forKey: id)
        if owner == id { resetPressedState() }
        onStatusChanged?(state)
    }

    func receive(_ data: Data, reportID: UInt32, from id: UInt) {
        guard devices[id] == kIOReturnSuccess, reportID == 2, owner == nil || owner == id else { return }
        let bytes = Array(data)
        guard bytes.count == 2 || (bytes.count == 3 && bytes[0] == 2) else { return }
        let usage = UInt16(bytes[bytes.count - 2]) | UInt16(bytes[bytes.count - 1]) << 8
        owner = usage == 0 ? nil : id
        handleUsagePacket(usage)
    }

    func resetPressedState() {
        owner = nil
        stopRepeatTimers()
        if let prev = activeUsage {
            activeUsage = nil
            onUsageReleased?(prev)
        }
    }

    private func handleUsagePacket(_ usage: UInt16) {
        if usage == 0x0000 {
            stopRepeatTimers()
            if let prev = activeUsage {
                activeUsage = nil
                onUsageReleased?(prev)
            }
            return
        }

        if activeUsage != usage {
            stopRepeatTimers()
            if let prev = activeUsage {
                activeUsage = nil
                onUsageReleased?(prev)
            }
            activeUsage = usage
            onUsageReceived?(usage, false)

            repeatInitialTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { [weak self] _ in
                guard let self, self.activeUsage == usage else { return }
                self.onUsageReceived?(usage, true)
                self.repeatIntervalTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                    guard let self, self.activeUsage == usage else { return }
                    self.onUsageReceived?(usage, true)
                }
            }

            repeatSafetyTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
                guard let self, self.activeUsage == usage else { return }
                self.stopRepeatTimers()
                self.activeUsage = nil
                self.owner = nil
                self.onUsageReleased?(usage)
            }
        }
    }

    private func stopRepeatTimers() {
        repeatInitialTimer?.invalidate()
        repeatInitialTimer = nil
        repeatIntervalTimer?.invalidate()
        repeatIntervalTimer = nil
        repeatSafetyTimer?.invalidate()
        repeatSafetyTimer = nil
    }
}

// MARK: - IMA-ADPCM Decoder & Speech Dictation

final class IMAADPCMDecoder {
    enum Codec: UInt8 {
        case narrowband = 1, wideband = 2
    }

    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]
    private static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    private var predictor = 0
    private var stepIndex = 0
    private var codec: Codec = .wideband
    private var legacyFrameLength: Int?
    private var pendingFrame = Data()
    // 8 kHz 升采样用对称半带滤波器抑制镜像频率，七个采样的前瞻跨蓝牙包保留。
    private static let midpoint: [Float] = [-0.0006311783, 0.0035354382, -0.010417469, 0.023978124,
                                             -0.048502174, 0.09317811, -0.18999003, 0.62884917]
    private var history = [Float](repeating: 0, count: 16)
    private var head = 0, pendingNarrow = 0

    func reset(codec: Codec = .wideband, legacyFrameLength: Int? = nil) {
        self.codec = codec
        self.legacyFrameLength = legacyFrameLength
        pendingFrame.removeAll(keepingCapacity: true)
        history = [Float](repeating: 0, count: 16)
        head = 0
        pendingNarrow = 0
        predictor = 0
        stepIndex = 0
    }

    @discardableResult func synchronize(_ bytes: [UInt8]) -> [Float] {
        if legacyFrameLength != nil, bytes.count == 3, bytes[0] == 0x0A {
            pendingFrame.removeAll(keepingCapacity: true)
            return []
        }
        guard bytes.count >= 7, bytes[0] == 0x0A, let codec = Codec(rawValue: bytes[1]),
              bytes[6] < Self.stepTable.count else { return [] }
        let tail = codec != self.codec ? finishAudio() : []
        self.codec = codec
        restorePredictor(high: bytes[4], low: bytes[5], index: bytes[6])
        return tail
    }

    private func restorePredictor(high: UInt8, low: UInt8, index: UInt8) {
        predictor = Int(Int16(bitPattern: UInt16(high) << 8 | UInt16(low)))
        stepIndex = Int(index)
    }

    func decode(_ data: Data) -> [Float] {
        var result: [Float] = []
        result.reserveCapacity(data.count * (codec == .narrowband ? 4 : 2))
        guard let length = legacyFrameLength else {
            decodePayload(data, into: &result)
            return result
        }
        guard length > 6 else { return result }
        if data.count == length { pendingFrame.removeAll(keepingCapacity: true) }
        pendingFrame.append(data)
        while pendingFrame.count >= length {
            let frame = pendingFrame.prefix(length)
            let header = Array(frame.prefix(6))
            if header[5] < Self.stepTable.count {
                restorePredictor(high: header[3], low: header[4], index: header[5])
                decodePayload(frame.dropFirst(6), into: &result)
            }
            pendingFrame.removeFirst(length)
        }
        return result
    }

    private func decodePayload(_ data: Data, into result: inout [Float]) {
        func stepSample(_ nibble: UInt8) {
            let step = Self.stepTable[stepIndex]
            var diff = step >> 3
            if (nibble & 4) != 0 { diff += step }
            if (nibble & 2) != 0 { diff += step >> 1 }
            if (nibble & 1) != 0 { diff += step >> 2 }
            if (nibble & 8) != 0 {
                predictor -= diff
            } else {
                predictor += diff
            }
            predictor = max(-32768, min(32767, predictor))
            stepIndex += Self.indexTable[Int(nibble & 0x0F)]
            stepIndex = max(0, min(88, stepIndex))
            // Speech 接收固定 16 kHz，8 kHz 切换时也要保持语速和跨包连续性。
            let sample = Float(predictor) / 32768
            if codec == .narrowband { interpolate(sample, into: &result) }
            else { result.append(sample) }
        }

        for byte in data {
            stepSample(byte >> 4)
            stepSample(byte & 0x0F)
        }
    }

    private func interpolate(_ sample: Float, into result: inout [Float]) {
        history[head] = sample
        head = (head + 1) & 15
        guard pendingNarrow == 7 else { pendingNarrow += 1; return }
        var mid: Float = 0
        for i in Self.midpoint.indices {
            mid += Self.midpoint[i] * (history[(head + i) & 15] + history[(head + 15 - i) & 15])
        }
        result.append(max(-1, min(32767.0 / 32768, mid)))
        result.append(history[(head + 8) & 15])
    }

    func finishAudio() -> [Float] {
        guard pendingNarrow > 0 else { return [] }
        var tail: [Float] = []
        for _ in 0..<7 { interpolate(0, into: &tail) }
        history = [Float](repeating: 0, count: 16)
        head = 0
        pendingNarrow = 0
        return tail
    }
}

final class RemoteVoiceDictationManager {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private lazy var qwen = QwenModelStore.libraryURL.map { QwenSpeech(libraryURL: $0) }
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var finishTimer: Timer?
    private var appleCompletion: ((SpeechOutput) -> Void)?
    private var generation = 0

    var enhanced: Bool {
        QwenModel.preferred.available() != nil && QwenModelStore.libraryURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }

    func prepare(onReady: @escaping (Bool, String?) -> Void) {
        if enhanced { onReady(true, nil); return }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            if let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition { onReady(true, nil) }
            else { onReady(false, "本机普通话听写不可用，请在偏好设置中下载增强模型") }
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    onReady(false, status == .authorized ? "语音权限已开启，请再按语音键开始说话" : "请允许语音识别，或下载增强模型")
                }
            }
        default: onReady(false, "请允许语音识别，或在偏好设置中下载增强模型")
        }
    }

    static func makeOnDeviceRequest(terms: [String] = []) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = terms
        return request
    }

    func recognize(_ samples: [Float], terms: [String], preview: Progress?, completion: @escaping (SpeechOutput) -> Void) {
        if let model = QwenModel.preferred.available(), let qwen {
            let epoch = generation
            qwen.transcribe(samples, model: model, terms: terms, preview: preview) { [weak self] output in
                guard let self, self.generation == epoch, preview?.isCancelled != true else { completion(.failed("听写已取消")); return }
                if case .failed = output, self.canUseApple {
                    self.recognizeWithApple(samples, terms: terms, preview: preview, completion: completion)
                } else { completion(output) }
            }
        } else { recognizeWithApple(samples, terms: terms, preview: preview, completion: completion) }
    }

    func warmUp() {
        if let model = QwenModel.preferred.available() { qwen?.warmUp(model) }
    }

    func retry(_ samples: [Float], prompt: String) async -> SpeechOutput {
        guard let model = QwenModel.preferred.available(), let qwen else { return .failed("请先在偏好设置中下载或修复增强模型") }
        return await withCheckedContinuation { continuation in
            qwen.transcribe(samples, model: model, prompt: prompt) { continuation.resume(returning: $0) }
        }
    }

    private var canUseApple: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && recognizer?.isAvailable == true && recognizer?.supportsOnDeviceRecognition == true
    }

    private func recognizeWithApple(_ samples: [Float], terms: [String], preview: Progress?, completion: @escaping (SpeechOutput) -> Void) {
        guard canUseApple, let recognizer else { completion(.failed("本机语音识别不可用")); return }
        guard !samples.isEmpty else { completion(.text("")); return }
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else { completion(.failed("无法准备音频")); return }
        buffer.frameLength = count
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let req = Self.makeOnDeviceRequest(terms: terms)
        request = req
        appleCompletion = completion
        preview?.cancellationHandler = { [weak self, weak req] in
            DispatchQueue.main.async {
                guard let self, let req, self.request === req else { return }
                self.finishApple(.failed("听写已取消"))
            }
        }
        task = recognizer.recognitionTask(with: req) { [weak self, weak req] result, error in
            DispatchQueue.main.async {
                guard let self, let req, self.request === req else { return }
                if error != nil { self.finishApple(.failed("系统听写中断，未输入未确认的文字")) }
                else if let result, result.isFinal { self.finishApple(.text(result.bestTranscription.formattedString)) }
            }
        }
        req.append(buffer)
        req.endAudio()
        // 中文句尾和同音词可能在最终回调中才校正，超时仅用于识别服务失去响应。
        finishTimer = Timer(timeInterval: max(5, Double(count) / 16000 + 3), repeats: false) { [weak self] _ in
            self?.finishApple(.failed("系统听写未返回最终结果"))
        }
        if let finishTimer { RunLoop.main.add(finishTimer, forMode: .common) }
    }

    func cancel() { generation += 1; finishApple(.failed("听写已取消")) }

    private func finishApple(_ result: SpeechOutput) {
        finishTimer?.invalidate()
        finishTimer = nil
        request = nil
        task?.cancel()
        task = nil
        let completion = appleCompletion
        appleCompletion = nil
        completion?(result)
    }
}

// MARK: - CoreBluetooth Voice Button Monitor

final class VoiceButtonMonitor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let deviceInfoUUID = CBUUID(string: "180A")
    private let pnpUUID = CBUUID(string: "2A50")
    private let voiceServiceUUID = CBUUID(string: "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    private let voiceTXCharUUID = CBUUID(string: "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
    private let voiceRXCharUUID = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
    private let voiceControlCharUUID = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var isVoicePressed = false
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectionDeadline: DispatchWorkItem?
    private var attempted = Set<UUID>()
    private var incompatible = Set<UUID>()
    private var running = false
    private var voiceReady = false {
        didSet { if voiceReady != oldValue { onConnectionChanged?(voiceReady) } }
    }
    private let decoder = IMAADPCMDecoder()
    private var capabilitiesRequested = false
    private var usesVersionOne = false
    private var legacyCodec = IMAADPCMDecoder.Codec.narrowband
    private var requestedLegacyCodec: IMAADPCMDecoder.Codec?
    private var legacyFrameLength: Int?
    private var usesStartSearch = true
    private var activeStreamID: UInt8?
    private var openingMicrophone = false
    private var extendTimer: Timer?
    private var drainTimeout: DispatchWorkItem?
    private var onDrained: (() -> Void)?

    var onVoicePressed: (() -> Void)?
    var onVoiceReleased: (() -> Void)?
    var onAudioSamples: (([Float]) -> Void)?
    var onStreamEnded: (() -> Void)?
    var onConnectionChanged: ((Bool) -> Void)?

    func start() {
        running = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        } else { connectIfAvailable() }
    }

    func stop() {
        running = false
        clearConnection()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard running else { return }
        if central.state == .poweredOn {
            connectIfAvailable()
        } else {
            clearConnection()
            attempted.removeAll()
            incompatible.removeAll()
            if central.state == .unauthorized { BridgeLogger.shared.log("蓝牙权限未授权：语音键暂不可用（不影响其它 14 个按键）") }
        }
    }

    private func connectIfAvailable() {
        guard running, peripheral == nil, let central, central.state == .poweredOn else { return }
        // 仅尝试系统当前已连接的设备，配对历史中的离线遥控器不会阻塞替换设备。
        var candidates = central.retrieveConnectedPeripherals(withServices: [voiceServiceUUID])
        let hidRemotes = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: "1812")])
        for remote in hidRemotes where ChromecastRemote.matchesName(remote.name) && !candidates.contains(remote) {
            candidates.append(remote)
        }
        let live = Set(candidates.map(\.identifier))
        incompatible.formIntersection(live)
        attempted.formIntersection(live)
        let next = ChromecastRemote.nextCandidate(candidates.map { ($0.identifier, $0.name) }, excluding: incompatible.union(attempted))
        guard let remote = candidates.first(where: { $0.identifier == next }) else {
            attempted.removeAll()
            scheduleReconnect(after: 4)
            return
        }
        attempted.insert(remote.identifier)
        peripheral = remote
        remote.delegate = self
        let deadline = DispatchWorkItem { [weak self, weak remote] in
            guard let self, let remote, self.peripheral === remote else { return }
            self.tryNext(remote)
        }
        connectionDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: deadline)
        central.connect(remote, options: nil)
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        guard running, central?.state == .poweredOn else { return }
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.connectIfAvailable() }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func clearConnection() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        connectionDeadline?.cancel()
        connectionDeadline = nil
        let previous = peripheral
        peripheral = nil
        previous?.delegate = nil
        if let previous, central?.state == .poweredOn, previous.state != .disconnected {
            central?.cancelPeripheralConnection(previous)
        }
        voiceReady = false
        resetAudioConnection()
    }

    private func tryNext(_ remote: CBPeripheral, incompatibleDevice: Bool = false) {
        guard remote === peripheral else { return }
        if incompatibleDevice { incompatible.insert(remote.identifier) }
        clearConnection()
        scheduleReconnect(after: 0.2)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        peripheral.discoverServices([voiceServiceUUID, deviceInfoUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        tryNext(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        tryNext(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil, let services = peripheral.services else { tryNext(peripheral); return }
        guard services.contains(where: { $0.uuid == voiceServiceUUID }) else {
            tryNext(peripheral, incompatibleDevice: true)
            return
        }
        if let info = services.first(where: { $0.uuid == deviceInfoUUID }) {
            peripheral.discoverCharacteristics([pnpUUID], for: info)
        } else { verifyIdentity(of: peripheral, pnp: nil) }
    }

    private func verifyIdentity(of remote: CBPeripheral, pnp: Data?) {
        let matches = pnp.map(ChromecastRemote.matchesPnP) ?? ChromecastRemote.matchesName(remote.name)
        guard matches, let service = remote.services?.first(where: { $0.uuid == voiceServiceUUID }) else {
            tryNext(remote, incompatibleDevice: true)
            return
        }
        remote.discoverCharacteristics([voiceTXCharUUID, voiceRXCharUUID, voiceControlCharUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil, let chars = service.characteristics else { tryNext(peripheral); return }
        if service.uuid == deviceInfoUUID {
            if let pnp = chars.first(where: { $0.uuid == pnpUUID }) { peripheral.readValue(for: pnp) }
            else { verifyIdentity(of: peripheral, pnp: nil) }
            return
        }
        guard service.uuid == voiceServiceUUID,
              let tx = chars.first(where: { $0.uuid == voiceTXCharUUID }),
              tx.properties.contains(.write) || tx.properties.contains(.writeWithoutResponse),
              let rx = chars.first(where: { $0.uuid == voiceRXCharUUID }),
              let control = chars.first(where: { $0.uuid == voiceControlCharUUID }) else {
            tryNext(peripheral, incompatibleDevice: true)
            return
        }
        txChar = tx
        for char in [rx, control] where !char.isNotifying { peripheral.setNotifyValue(true, for: char) }
        requestCapabilities(for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil, characteristic.isNotifying, let service = characteristic.service else { tryNext(peripheral); return }
        requestCapabilities(for: service)
    }

    private func requestCapabilities(for service: CBService) {
        guard !capabilitiesRequested, txChar != nil, let chars = service.characteristics,
              chars.contains(where: { $0.uuid == voiceRXCharUUID && $0.isNotifying }),
              chars.contains(where: { $0.uuid == voiceControlCharUUID && $0.isNotifying }) else { return }
        capabilitiesRequested = true
        sendCommand([0x0A, 0x01, 0x00, 0x00, 0x03, 0x03])
        connectionDeadline?.cancel()
        connectionDeadline = nil
        voiceReady = true
    }

    private func sendCommand(_ bytes: [UInt8]) {
        guard let peripheral, let txChar else { return }
        let writeType: CBCharacteristicWriteType = txChar.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data(bytes), for: txChar, type: writeType)
    }

    func startMicrophone() -> Bool {
        guard voiceReady, peripheral?.state == .connected, txChar != nil else { return false }
        if activeStreamID == nil && !openingMicrophone {
            openingMicrophone = true
            requestedLegacyCodec = usesVersionOne ? nil : legacyCodec
            decoder.reset(codec: usesVersionOne ? .wideband : legacyCodec, legacyFrameLength: legacyFrameLength)
            sendCommand(usesVersionOne ? [0x0C, 0x01] : [0x0C, 0x00, legacyCodec.rawValue])
        }
        if extendTimer == nil {
            extendTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                guard let self, self.usesVersionOne, let id = self.activeStreamID else { return }
                self.sendCommand([0x0E, id])
            }
        }
        return true
    }

    func stopMicrophone(completion: @escaping () -> Void) {
        extendTimer?.invalidate()
        extendTimer = nil
        drainTimeout?.cancel()
        drainTimeout = nil
        onDrained = completion
        guard activeStreamID != nil || openingMicrophone else {
            finishDraining()
            return
        }
        sendCommand(usesVersionOne ? [0x0D, activeStreamID ?? 0] : [0x0D])
        // 等遥控器送完尾包再结束识别。部分兼容固件不会确认关闭。
        let timeout = DispatchWorkItem { [weak self] in self?.finishDraining() }
        drainTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: timeout)
    }

    private func finishDraining() {
        drainTimeout?.cancel()
        drainTimeout = nil
        openingMicrophone = false
        activeStreamID = nil
        deliverDecoderTail()
        onAudioSamples = nil
        let completion = onDrained
        onDrained = nil
        completion?()
    }

    private func deliverDecoderTail() {
        let tail = decoder.finishAudio()
        if !tail.isEmpty { onAudioSamples?(tail) }
    }

    private func resetAudioConnection() {
        extendTimer?.invalidate()
        extendTimer = nil
        txChar = nil
        capabilitiesRequested = false
        usesVersionOne = false
        legacyCodec = .narrowband
        requestedLegacyCodec = nil
        usesStartSearch = true
        legacyFrameLength = nil
        isVoicePressed = false
        activeStreamID = nil
        openingMicrophone = false
        if onDrained != nil {
            finishDraining()
        } else if onAudioSamples != nil {
            deliverDecoderTail()
            onAudioSamples = nil
            onStreamEnded?()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        if characteristic.uuid == pnpUUID {
            guard error == nil, let data = characteristic.value else { tryNext(peripheral); return }
            verifyIdentity(of: peripheral, pnp: data)
            return
        }
        guard voiceReady, error == nil, let data = characteristic.value else { return }
        receive(data, from: characteristic.uuid)
    }

    func receive(_ data: Data, from characteristic: CBUUID) {
        if characteristic == voiceRXCharUUID {
            onAudioSamples?(decoder.decode(data))
            return
        }
        guard characteristic == voiceControlCharUUID else { return }
        let bytes = [UInt8](data)
        switch bytes.first {
        case 0x0B where bytes.count >= 9:
            usesVersionOne = bytes[1] == 1
            usesStartSearch = usesVersionOne && bytes[4] == 0
            if !usesVersionOne, bytes[1] == 0, bytes[2] == 4 {
                usesStartSearch = true
                legacyCodec = bytes[4] & 2 == 0 ? .narrowband : .wideband
                let length = Int(bytes[5]) << 8 | Int(bytes[6])
                legacyFrameLength = length > 6 ? length : nil
            }
        case 0x04:
            openingMicrophone = false
            if bytes.count >= 3, let codec = IMAADPCMDecoder.Codec(rawValue: bytes[2]) {
                let id: UInt8 = bytes.count >= 4 ? bytes[3] : (bytes[1] == 0 ? 0 : 0xFF)
                if bytes[1] == 3 && isVoicePressed && activeStreamID == id { return }
                if onDrained != nil && bytes[1] != 0 { finishDraining() }
                usesVersionOne = true
                legacyFrameLength = nil
                activeStreamID = id
                decoder.reset(codec: codec)
                if bytes[1] == 3 {
                    isVoicePressed = true
                    onVoicePressed?()
                } else if bytes[1] == 1 {
                    onVoicePressed?()
                }
            } else if bytes.count == 1 {
                activeStreamID = 0
                decoder.reset(codec: requestedLegacyCodec ?? legacyCodec, legacyFrameLength: legacyFrameLength)
            }
        case 0x0A:
            let tail = decoder.synchronize(bytes)
            if !tail.isEmpty { onAudioSamples?(tail) }
        case 0x08 where usesStartSearch:
            onVoicePressed?()
        case 0x00:
            deliverDecoderTail()
            activeStreamID = nil
            openingMicrophone = false
            let released = bytes.count >= 2 && bytes[1] == 2 && isVoicePressed
            isVoicePressed = false
            if onDrained != nil {
                finishDraining()
            } else if released {
                onVoiceReleased?()
            } else if bytes.count < 2 || bytes[1] != 4 {
                onStreamEnded?()
            }
        case 0x0C where openingMicrophone:
            openingMicrophone = false
            onStreamEnded?()
        default:
            break
        }
    }
}

// MARK: - SwiftUI Settings View & ViewModel

final class BridgeViewModel: ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var isForwardingEnabled = true
    @Published var keyState = RemoteKeyState.disconnected
    @Published var voiceConnected = false
    var connectionText: String {
        switch keyState {
        case .ready: return voiceConnected ? "遥控器已连接" : "按键已连接"
        case .needsPermission: return voiceConnected ? "语音已连接 · 按键需输入监控权限" : "按键需输入监控权限"
        case .unavailable: return voiceConnected ? "语音已连接 · 按键不可用" : "遥控器按键不可用"
        case .disconnected: return voiceConnected ? "语音已连接" : "遥控器未连接"
        }
    }
    @Published var isMouseMode = true
    @Published var lastSignalSummary = "按下遥控器任意键即可实时查看响应"
    @Published var keymap: [String: KeyMapping] = [:]

    var onRequestAccessibility: (() -> Void)?
    var onRequestInputMonitoring: (() -> Void)?
    var onToggleForwarding: (() -> Void)?
    var onToggleMouseMode: (() -> Void)?
    var onPresetSelected: ((String, ActionPreset) -> Void)?
    var onCustomShortcutSelected: ((String, UInt16, [String]) -> Void)?
    var onDoubleModifierSelected: ((String, String) -> Void)?
    var onOpenKeymapFile: (() -> Void)?
    var onTestMute: (() -> Void)?
    var onResetDefaults: (() -> Void)?
}

enum RecordedShortcut {
    case keyCombo(keyCode: UInt16, modifiers: [String])
    case doubleModifier(String)
}

final class ShortcutRecorderSession: ObservableObject {
    @Published var recordingCode: String?
    private var monitor: Any?
    private var activeSoloModifier: String?
    private var lastTappedModifier: String?
    private var lastModifierTapDate: Date?

    func toggleRecording(for code: String, onCaptured: @escaping (RecordedShortcut) -> Void) {
        if recordingCode == code {
            stop()
            return
        }
        start(for: code, onCaptured: onCaptured)
    }

    func start(for code: String, onCaptured: @escaping (RecordedShortcut) -> Void) {
        stop()
        recordingCode = code
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.recordingCode == code else { return event }

            if event.type == .flagsChanged {
                let relevantFlags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
                if let solo = KeymapStore.singleModifierName(from: relevantFlags) {
                    self.activeSoloModifier = solo
                } else if relevantFlags.isEmpty, let releasedSolo = self.activeSoloModifier {
                    self.activeSoloModifier = nil
                    let now = Date()
                    if self.lastTappedModifier == releasedSolo,
                       let lastDate = self.lastModifierTapDate,
                       now.timeIntervalSince(lastDate) <= 0.45 {
                        self.stop()
                        onCaptured(.doubleModifier(releasedSolo))
                        return nil
                    }
                    self.lastTappedModifier = releasedSolo
                    self.lastModifierTapDate = now
                } else {
                    self.activeSoloModifier = nil
                    self.lastTappedModifier = nil
                    self.lastModifierTapDate = nil
                }
                return nil
            }

            self.activeSoloModifier = nil
            self.lastTappedModifier = nil
            self.lastModifierTapDate = nil

            let relevantFlags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 && relevantFlags.isEmpty {
                self.stop()
                return nil
            }
            let modifiers = KeymapStore.modifierNames(from: relevantFlags)
            let keyCode = event.keyCode
            self.stop()
            onCaptured(.keyCombo(keyCode: keyCode, modifiers: modifiers))
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        activeSoloModifier = nil
        lastTappedModifier = nil
        lastModifierTapDate = nil
        recordingCode = nil
    }

    deinit {
        stop()
    }
}

private struct RemoteKeySection: Identifiable {
    let id: String
    let title: String
    let codes: [String]
}

struct QwenModelSettings: View {
    @AppStorage(QwenModel.preferenceKey) private var preferred = QwenModel.recommended
    @ObservedObject private var fast = QwenModelStore.fast
    @ObservedObject private var accurate = QwenModelStore.accurate
    var configureVoiceKey: (() -> Void)?

    var body: some View {
        let active = preferred.available { $0 == .accurate ? accurate.installed && !accurate.needsRepair : fast.installed && !fast.needsRepair }
        VStack(alignment: .leading, spacing: 6) {
            Picker("听写模型", selection: $preferred) {
                Text(QwenModel.accurate.title).tag(QwenModel.accurate)
                Text(QwenModel.fast.title).tag(QwenModel.fast)
            }
            .pickerStyle(.segmented)
            QwenDownloadView(store: preferred == .accurate ? accurate : fast, activeModel: active, configureVoiceKey: configureVoiceKey)
                .id(preferred)
        }
    }
}

struct QwenDownloadView: View {
    @ObservedObject var store: QwenModelStore
    var activeModel: QwenModel?
    var configureVoiceKey: (() -> Void)?
    @State private var confirmDiscard = false

    private func bytes(_ value: Int) -> String {
        value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .decimal)
    }

    private var status: String {
        switch store.phase {
        case .idle: return ""
        case .preparing: return "正在检查本机文件"
        case .transferring(let source): return "正在下载 · \(source)"
        case .waiting(let message), .failed(let message): return message
        case .verifying(let name): return name == "model.safetensors" ? "正在校验模型权重" : "正在校验 \(name)"
        case .installing: return "正在启用模型"
        case .pausing: return "正在保存进度"
        case .paused: return "已暂停，进度已保存"
        }
    }

    private var details: String {
        var text = "\(store.received * 100 / store.total)% · \(bytes(store.received)) / \(bytes(store.total))"
        if let rate = store.bytesPerSecond, rate >= 1, store.received < store.total {
            let seconds = Int(ceil(Double(store.total - store.received) / rate))
            let time = seconds < 60 ? "\(seconds) 秒" : "\((seconds + 59) / 60) 分钟"
            text += " · \(bytes(Int(rate)))/s · 约 \(time)"
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(store.needsRepair ? "所选模型需要修复" : activeModel.map { "当前听写 · \($0.title)" } ?? "当前听写 · Apple 本机识别")
                if let configureVoiceKey { Button("将语音键用于听写", action: configureVoiceKey) }
                Spacer()
                if store.active {
                    Button("暂停") { store.pause() }
                        .disabled(store.phase == .pausing || store.phase == .installing)
                } else {
                    if store.hasSavedDownload {
                        Button("清除下载…") { confirmDiscard = true }
                    }
                    Button(store.hasSavedDownload ? "继续下载" : (store.installed || store.needsRepair ? "校验并修复" : "下载增强模型（\(bytes(store.total))）")) {
                        store.install()
                    }
                }
            }
            if store.phase != .idle {
                ProgressView(value: Double(store.received), total: Double(store.total))
                    .accessibilityLabel("模型下载进度")
                HStack(alignment: .firstTextBaseline) {
                    Text(status).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Text(details).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .alert("清除未完成的模型下载？", isPresented: $confirmDiscard) {
            Button("保留进度", role: .cancel) {}
            Button("清除下载", role: .destructive) { store.discard() }
        } message: { Text("下次需要重新下载已清除的部分。") }
    }
}

struct SettingsRootView: View {
    @ObservedObject var model: BridgeViewModel
    @StateObject private var recorder = ShortcutRecorderSession()

    private let sections: [RemoteKeySection] = [
        RemoteKeySection(
            id: "nav",
            title: "方向与导航",
            codes: ["0x0042", "0x0043", "0x0044", "0x0045", "0x0041", "0x0224", "0x0223"]
        ),
        RemoteKeySection(
            id: "media",
            title: "音量与媒体",
            codes: ["0x00E9", "0x00EA", "0x00E2", "0x0077", "0x0078"]
        ),
        RemoteKeySection(
            id: "system",
            title: "系统与语音",
            codes: ["0x0189", "0x019E", "voice"]
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerCard

            HStack(alignment: .firstTextBaseline) {
                Text("按键功能设置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("点击右侧「录制」即可绑定自定义快捷键，按 Esc 取消")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(section.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            VStack(spacing: 0) {
                                ForEach(Array(section.codes.enumerated()), id: \.element) { index, code in
                                    let label = KeymapStore.orderedKeys.first(where: { $0.code == code })?.defaultLabel ?? code
                                    keyRow(code: code, label: label)
                                    if index < section.codes.count - 1 {
                                        Divider()
                                            .opacity(0.42)
                                            .padding(.leading, 48)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                            )
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 10) {
                Button {
                    model.onTestMute?()
                } label: {
                    Label("试一下静音效果", systemImage: "speaker.slash")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .focusEffectDisabled()

                Spacer()

                Button {
                    recorder.stop()
                    model.onResetDefaults?()
                } label: {
                    Label("恢复默认设置", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .focusEffectDisabled()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .frame(width: 640, height: 730)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear {
            recorder.stop()
        }
    }

    private var headerCard: some View {
        let forwardingBinding = Binding<Bool>(
            get: { model.isForwardingEnabled },
            set: { newValue in
                if newValue != model.isForwardingEnabled {
                    model.onToggleForwarding?()
                }
            }
        )
        let mouseModeBinding = Binding<Bool>(
            get: { model.isMouseMode },
            set: { newValue in
                if newValue != model.isMouseMode {
                    model.onToggleMouseMode?()
                }
            }
        )

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.75)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: model.isMouseMode ? "computermouse.fill" : "av.remote.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Chromecast 遥控器")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        statusPill(
                            color: model.keyState == .ready || model.voiceConnected ? .green : .orange,
                            text: model.connectionText
                        )
                        statusPill(
                            color: model.isAccessibilityTrusted ? .blue : .orange,
                            text: model.isAccessibilityTrusted ? "系统控制已就绪" : "需要辅助功能权限"
                        )
                    }
                }

                Spacer()

                if model.keyState == .needsPermission {
                    Button("授权输入监控") { model.onRequestInputMonitoring?() }
                        .controlSize(.small)
                }
                if !model.isAccessibilityTrusted {
                    Button("前往授权") {
                        model.onRequestAccessibility?()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .focusEffectDisabled()
                }
            }

            Divider().opacity(0.42)
            VStack(alignment: .leading, spacing: 6) {
                if QwenModelStore.libraryURL.map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
                    let preset = KeymapStore.presets.first { $0.type == "remote_dictation" && model.keymap["voice"]?.type.lowercased() != "remote_dictation" }
                    QwenModelSettings(configureVoiceKey: preset.map { item in { model.onPresetSelected?("voice", item) } })
                }
                DictationVocabularySettings()
            }
            Divider().opacity(0.42)

            HStack(spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: "computermouse")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(model.isMouseMode ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("飞鼠模式")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("方向键控制指针，OK 左键、返回右键")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: mouseModeBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .focusEffectDisabled()
                }
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 26)
                    .opacity(0.45)

                HStack(spacing: 8) {
                    Image(systemName: "bolt.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(model.isForwardingEnabled ? Color.green : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("启用遥控器控制")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(model.isForwardingEnabled ? "按键会实时控制你的 Mac" : "已暂停响应遥控器按键")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: forwardingBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .focusEffectDisabled()
                }
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
                Text(model.lastSignalSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
        )
    }

    private func statusPill(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.10))
        .clipShape(Capsule())
    }

    private func keyRow(code: String, label: String) -> some View {
        let mapping = model.keymap[code]
        let matchedPresetID = mapping.flatMap { current in
            KeymapStore.presets.first(where: { $0.matches(current) })?.id
        }
        let selectedTag = matchedPresetID ?? -1
        let isRecording = recorder.recordingCode == code
        let customShortcutSummary: String? = {
            guard selectedTag == -1, let mapping else { return nil }
            let kind = mapping.type.lowercased()
            if kind == "double_modifier", let mod = mapping.modifiers?.first {
                return KeymapStore.formatDoubleModifier(mod)
            }
            if kind == "key", let keyCode = mapping.keyCode {
                return KeymapStore.formatShortcut(keyCode: keyCode, modifiers: mapping.modifiers ?? [])
            }
            return nil
        }()

        let binding = Binding<Int>(
            get: { selectedTag },
            set: { newTag in
                recorder.stop()
                guard newTag >= 0,
                      let preset = KeymapStore.presets.first(where: { $0.id == newTag }) else {
                    return
                }
                model.onPresetSelected?(code, preset)
            }
        )

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(code == "voice" ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.055))
                Image(systemName: symbolName(for: code))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(code == "voice" ? Color.accentColor : Color.secondary)
            }
            .frame(width: 28, height: 28)

            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 118, alignment: .leading)
                .help("硬件键码：\(code)")

            Picker("", selection: binding) {
                if selectedTag == -1 {
                    if let customShortcutSummary {
                        Text("自定义：\(customShortcutSummary)").tag(-1)
                    } else {
                        Text("自定义动作").tag(-1)
                    }
                }
                ForEach(KeymapStore.presets) { preset in
                    Text(preset.title).tag(preset.id)
                }
            }
            .labelsHidden()
            .focusEffectDisabled()
            .frame(maxWidth: .infinity)

            Button {
                recorder.toggleRecording(for: code) { recorded in
                    switch recorded {
                    case .keyCombo(let keyCode, let modifiers):
                        model.onCustomShortcutSelected?(code, keyCode, modifiers)
                    case .doubleModifier(let modifier):
                        model.onDoubleModifierSelected?(code, modifier)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isRecording ? "record.circle.fill" : "keyboard")
                        .font(.system(size: 11, weight: .medium))
                    Text(isRecording ? "请按快捷键…" : (customShortcutSummary != nil ? "重录" : "录制"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(isRecording ? Color.white : (customShortcutSummary != nil ? Color.accentColor : Color.secondary))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isRecording
                        ? Color.accentColor
                        : (customShortcutSummary != nil ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.055))
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .frame(minWidth: 88, alignment: .trailing)
        }
        .padding(.vertical, 7)
    }

    private func symbolName(for code: String) -> String {
        switch code {
        case "0x0042": return "arrow.up"
        case "0x0043": return "arrow.down"
        case "0x0044": return "arrow.left"
        case "0x0045": return "arrow.right"
        case "0x0041": return "checkmark.circle"
        case "0x0224": return "arrow.uturn.backward"
        case "0x0223": return "house"
        case "0x00E9": return "speaker.wave.3"
        case "0x00EA": return "speaker.wave.1"
        case "0x00E2": return "speaker.slash"
        case "0x0077": return "play.rectangle"
        case "0x0078": return "forward.end"
        case "0x0189": return "computermouse"
        case "0x019E": return "power"
        case "voice": return "mic.fill"
        default: return "circle"
        }
    }
}

final class SettingsWindowController: NSWindowController {
    init(viewModel: BridgeViewModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 730),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Chromecast 遥控器助手"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsRootView(model: viewModel))
        window.setContentSize(NSSize(width: 640, height: 730))
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - AppDelegate & Menu Bar UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenuItem = NSMenuItem(title: "正在连接遥控器...", action: nil, keyEquivalent: "")
    private let lastKeyMenuItem = NSMenuItem(title: "最近操作：暂无", action: nil, keyEquivalent: "")
    private lazy var recoverDictationItem = NSMenuItem(title: "复制未确认输入的听写", action: #selector(copyUnconfirmedDictation), keyEquivalent: "")
    private lazy var retryDictationItem = NSMenuItem(title: "常用词重识别上一句…", action: #selector(retryLastDictation), keyEquivalent: "")
    private lazy var enabledMenuItem = NSMenuItem(title: "启用遥控器控制", action: #selector(toggleEnabled), keyEquivalent: "")
    private lazy var mouseModeMenuItem = NSMenuItem(title: "飞鼠鼠标模式", action: #selector(toggleMouseModeAction), keyEquivalent: "m")
    private lazy var accessibilityMenuItem = NSMenuItem(title: "授予辅助功能权限...", action: #selector(requestAccessibility), keyEquivalent: "")
    private lazy var launchAtLoginMenuItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")

    private let viewModel = BridgeViewModel()
    private lazy var settingsWindowController = SettingsWindowController(viewModel: viewModel)
    private let mouseController = MouseModeController()
    private let modeHUD = ModeHUDPanel()
    private let voiceOverlay = RemoteVoiceOverlayController()

    private var keymap: [String: KeyMapping] = [:]
    private var isForwardingEnabled = true
    private var isMouseMode = true
    private var lastTrustedState: Bool?
    private let keyMonitor = RemoteKeyMonitor()
    private let voiceMonitor = VoiceButtonMonitor()
    private let dictationManager = RemoteVoiceDictationManager()
    private lazy var dictation = DictationPipeline(decode: dictationManager.recognize)
    private enum DictationPhase { case idle, authorizing, recording, draining }
    private var dictationPhase = DictationPhase.idle
    private var dictationStartDate: Date?
    private var lastDictationStop: Date?
    private var queuedDictationPress: Date?
    private var consumingDictationBack = false
    private var lastAudioAt = Date()
    private var dictationGeneration = 0
    private var inputGeneration = 0
    private var pendingInput: Task<Void, Never>?
    private struct RecentDictation {
        let turn: Int
        let segments: [DictationSegment]
        var original: String
        var insertion: DictationTarget.Insertion?
        var lastPrompt: String?
        var candidate: String?
    }
    private var recent: RecentDictation?
    private var retryTask: Task<Void, Never>?
    private var deliveringTurn: Int?
    private var vocabulary: DictationVocabulary {
        DictationVocabulary(UserDefaults.standard.string(forKey: DictationVocabulary.key) ?? DictationVocabulary.initial)
    }
    private var canRetryLastDictation: Bool { recent?.segments.isEmpty == false && vocabulary.prompt != nil }
    private var unconfirmedText: [String] = []
    private var dictationTimeoutTimer: Timer?
    private var accessibilityPollTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        _ = QwenModelStore.fast
        _ = QwenModelStore.accurate
        keymap = KeymapStore.loadOrCreate()

        setupMenuBar()
        setupSettingsWindow()
        setupMonitors()

        let trusted = SystemEventPoster.isAccessibilityTrusted(prompt: true)
        lastTrustedState = trusted
        BridgeLogger.shared.log("ChromecastRemoteBridge 启动完成（默认鼠标模式），辅助功能权限: \(trusted ? "已授权" : "未授权")")
        refreshStatusUI()
        modeHUD.show(message: "🖱 鼠标模式已开启（方向键移光标 · OK 左键 · 返回右键 · 按右下角信号源键切普通模式）")

        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.keyMonitor.retryAfterPermissionChange()
            self?.refreshStatusUI()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        accessibilityPollTimer?.invalidate()
        cancelDictation()
        mouseController.stopMoving()
        keyMonitor.stop()
        voiceMonitor.stop()
        BridgeLogger.shared.log("ChromecastRemoteBridge 已退出")
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon()

        let menu = NSMenu()
        recoverDictationItem.target = self
        recoverDictationItem.isHidden = true
        retryDictationItem.target = self
        retryDictationItem.isHidden = true
        statusMenuItem.isEnabled = false
        statusMenuItem.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)
        lastKeyMenuItem.isEnabled = false
        lastKeyMenuItem.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)

        let openSettingsItem = NSMenuItem(title: "偏好设置与按键映射...", action: #selector(openSettingsWindow), keyEquivalent: ",")
        openSettingsItem.target = self
        openSettingsItem.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)

        enabledMenuItem.target = self
        enabledMenuItem.state = isForwardingEnabled ? .on : .off
        enabledMenuItem.image = NSImage(systemSymbolName: "bolt.circle", accessibilityDescription: nil)

        mouseModeMenuItem.target = self
        mouseModeMenuItem.state = isMouseMode ? .on : .off
        mouseModeMenuItem.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: nil)

        accessibilityMenuItem.target = self
        accessibilityMenuItem.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)

        launchAtLoginMenuItem.target = self
        launchAtLoginMenuItem.state = FileManager.default.fileExists(atPath: AppPaths.launchAgentURL.path) ? .on : .off
        launchAtLoginMenuItem.image = NSImage(systemSymbolName: "sunrise", accessibilityDescription: nil)

        let advancedItem = NSMenuItem(title: "高级", action: nil, keyEquivalent: "")
        advancedItem.image = NSImage(systemSymbolName: "gearshape.2", accessibilityDescription: nil)
        let advancedMenu = NSMenu()

        let editKeymapItem = NSMenuItem(title: "编辑按键配置文件", action: #selector(openKeymapFile), keyEquivalent: "")
        editKeymapItem.target = self
        editKeymapItem.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)

        let reloadKeymapItem = NSMenuItem(title: "重新载入配置", action: #selector(reloadKeymap), keyEquivalent: "")
        reloadKeymapItem.target = self
        reloadKeymapItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)

        let openLogItem = NSMenuItem(title: "查看运行日志", action: #selector(openLogFile), keyEquivalent: "")
        openLogItem.target = self
        openLogItem.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)

        advancedMenu.addItem(editKeymapItem)
        advancedMenu.addItem(reloadKeymapItem)
        advancedMenu.addItem(openLogItem)
        advancedItem.submenu = advancedMenu

        let quitItem = NSMenuItem(title: "退出遥控器助手", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)

        menu.addItem(statusMenuItem)
        menu.addItem(lastKeyMenuItem)
        menu.addItem(retryDictationItem)
        menu.addItem(recoverDictationItem)
        menu.addItem(.separator())
        menu.addItem(openSettingsItem)
        menu.addItem(mouseModeMenuItem)
        menu.addItem(enabledMenuItem)
        menu.addItem(accessibilityMenuItem)
        menu.addItem(.separator())
        menu.addItem(launchAtLoginMenuItem)
        menu.addItem(advancedItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupSettingsWindow() {
        viewModel.onRequestAccessibility = { [weak self] in
            self?.requestAccessibility()
        }
        viewModel.onRequestInputMonitoring = { [weak self] in self?.requestInputMonitoring() }
        viewModel.onToggleForwarding = { [weak self] in
            self?.toggleEnabled()
        }
        viewModel.onToggleMouseMode = { [weak self] in
            self?.toggleMouseMode(showHUD: true)
        }
        viewModel.onPresetSelected = { [weak self] code, preset in
            self?.updateKeyMapping(code: code, preset: preset)
        }
        viewModel.onCustomShortcutSelected = { [weak self] code, keyCode, modifiers in
            self?.updateCustomShortcutMapping(code: code, keyCode: keyCode, modifiers: modifiers)
        }
        viewModel.onDoubleModifierSelected = { [weak self] code, modifier in
            self?.updateDoubleModifierMapping(code: code, modifier: modifier)
        }
        viewModel.onOpenKeymapFile = { [weak self] in
            self?.openKeymapFile()
        }
        viewModel.onTestMute = { [weak self] in
            self?.runMuteTest()
        }
        viewModel.onResetDefaults = { [weak self] in
            self?.resetDefaultKeymap()
        }
    }

    private func setupMonitors() {
        keyMonitor.onStatusChanged = { [weak self] state in
            self?.viewModel.keyState = state
            self?.refreshStatusUI()
        }

        keyMonitor.onUsageReceived = { [weak self] usage, isRepeat in
            self?.handleHIDUsage(usage, isRepeat: isRepeat)
        }

        keyMonitor.onUsageReleased = { [weak self] usage in
            self?.handleHIDUsageRelease(usage)
        }

        voiceMonitor.onConnectionChanged = { [weak self] ready in
            self?.viewModel.voiceConnected = ready
            self?.refreshStatusUI()
        }
        voiceMonitor.onVoicePressed = { [weak self] in
            self?.handleVoiceButton()
        }

        voiceMonitor.onVoiceReleased = { [weak self] in
            self?.handleVoiceButtonRelease()
        }

        voiceMonitor.onStreamEnded = { [weak self] in
            self?.stopRemoteDictation()
        }

        dictation.onPreview = { [weak self] text in
            guard let self, self.dictationPhase == .recording else { return }
            self.voiceOverlay.updateTranscript(text, stablePrefix: self.dictation.stablePrefix)
        }

        voiceOverlay.onFinishAndPaste = { [weak self] in
            self?.stopRemoteDictation()
        }
        voiceOverlay.onCancel = { [weak self] in self?.cancelCurrentRecording() }
        voiceOverlay.onRetry = { [weak self] in self?.retryLastDictation() }
        voiceOverlay.onKeep = { [weak self] in
            self?.cancelRetry()
            self?.voiceOverlay.hideImmediately()
        }
        voiceOverlay.onReplace = { [weak self] in self?.replaceWithCandidate() }
        voiceOverlay.onCopyCandidate = { [weak self] in
            guard let self, let text = self.recent?.candidate else { return }
            if self.copyDictation(text) { self.voiceOverlay.showNotice("已复制新结果") }
            else { self.showCandidate(note: "复制失败，请重试") }
        }
        voiceOverlay.onCopy = { [weak self] text, dispatched in
            guard let self, self.copyDictation(text) else { return }
            if !dispatched, let index = self.unconfirmedText.lastIndex(of: text) { self.unconfirmedText.remove(at: index) }
            self.recoverDictationItem.isHidden = self.unconfirmedText.isEmpty
            self.voiceOverlay.hideImmediately()
        }

        keyMonitor.start()
        voiceMonitor.start()
    }

    private func handleHIDUsage(_ usage: UInt16, isRepeat: Bool) {
        if usage == 0x0224 {
            if consumingDictationBack { return }
            if !isRepeat, dictationPhase == .recording || dictationPhase == .authorizing {
                consumingDictationBack = true
                cancelCurrentRecording()
                return
            }
        }
        let codeKey = String(format: "0x%04X", usage)
        let defaultName = KeymapStore.orderedKeys.first(where: { $0.code == codeKey })?.defaultLabel ?? codeKey
        guard let mapping = keymap[codeKey] else {
            let summary = "\(defaultName) (\(codeKey)) → 未配置"
            viewModel.lastSignalSummary = summary
            lastKeyMenuItem.title = "最近按键：\(summary)"
            if !isRepeat {
                BridgeLogger.shared.log("收到未知按键 \(codeKey)，跳过")
            }
            refreshStatusUI()
            return
        }

        // 任何时候按下绑定为「切换鼠标模式」的按键
        if mapping.type.lowercased() == "mode_toggle" {
            if isRepeat { return }
            guard isForwardingEnabled else {
                viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → 跳过：转发已暂停"
                refreshStatusUI()
                return
            }
            toggleMouseMode(showHUD: true)
            viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → \(isMouseMode ? "已进入鼠标模式" : "已切回普通模式")"
            lastKeyMenuItem.title = "最近按键：\(viewModel.lastSignalSummary)"
            refreshStatusUI()
            return
        }

        let trusted = SystemEventPoster.isAccessibilityTrusted(prompt: false)

        // 鼠标模式下接管方向键、OK、返回键
        if isMouseMode {
            switch usage {
            case 0x0042, 0x0043, 0x0044, 0x0045:
                if isRepeat { return } // 60fps 平滑移指针由 MouseModeController 自行驱动
                let dir: (CGFloat, CGFloat, String) = switch usage {
                case 0x0042: (0, -1, "光标上移")
                case 0x0043: (0, 1, "光标下移")
                case 0x0044: (-1, 0, "光标左移")
                default: (1, 0, "光标右移")
                }
                let outcome = !isForwardingEnabled ? "跳过：转发已暂停" : (!trusted ? "跳过：辅助功能未授权" : dir.2)
                viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → \(outcome)"
                lastKeyMenuItem.title = "最近按键：\(viewModel.lastSignalSummary)"
                BridgeLogger.shared.log("鼠标模式 \(codeKey) -> \(outcome)")
                refreshStatusUI()
                if isForwardingEnabled && trusted {
                    mouseController.startMoving(dx: dir.0, dy: dir.1)
                }
                return

            case 0x0041:
                if isRepeat { return }
                let outcome = !isForwardingEnabled ? "跳过：转发已暂停" : (!trusted ? "跳过：辅助功能未授权" : "鼠标左键点击")
                viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → \(outcome)"
                lastKeyMenuItem.title = "最近按键：\(viewModel.lastSignalSummary)"
                BridgeLogger.shared.log("鼠标模式 \(codeKey) -> \(outcome)")
                refreshStatusUI()
                if isForwardingEnabled && trusted {
                    mouseController.postLeftClick()
                }
                return

            case 0x0224:
                if isRepeat { return }
                let outcome = !isForwardingEnabled ? "跳过：转发已暂停" : (!trusted ? "跳过：辅助功能未授权" : "鼠标右键点击")
                viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → \(outcome)"
                lastKeyMenuItem.title = "最近按键：\(viewModel.lastSignalSummary)"
                BridgeLogger.shared.log("鼠标模式 \(codeKey) -> \(outcome)")
                refreshStatusUI()
                if isForwardingEnabled && trusted {
                    mouseController.postRightClick()
                }
                return

            default:
                break
            }
        }

        if mapping.type.lowercased() == "remote_dictation" {
            if !isForwardingEnabled {
                viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → 跳过：转发已暂停"
                refreshStatusUI()
                return
            }
            if !isRepeat {
                toggleRemoteDictation()
            }
            return
        }

        if isRepeat && (mapping.repeatable != true) {
            return
        }

        let outcome: String
        if !isForwardingEnabled {
            outcome = "跳过：转发已暂停"
        } else if !trusted {
            outcome = "跳过：辅助功能未授权"
        } else {
            outcome = "已转发"
        }

        viewModel.lastSignalSummary = "\(mapping.label) (\(codeKey)) → \(outcome)"
        lastKeyMenuItem.title = "最近按键：\(mapping.label) (\(codeKey))"
        if !isRepeat {
            BridgeLogger.shared.log("收到按键 \(codeKey) (\(mapping.label)) -> \(outcome)")
        }
        refreshStatusUI()

        if isForwardingEnabled && trusted {
            SystemEventPoster.perform(mapping)
        }
    }

    private func handleHIDUsageRelease(_ usage: UInt16) {
        if usage == 0x0224 { consumingDictationBack = false }
        if usage == 0x0042 || usage == 0x0043 || usage == 0x0044 || usage == 0x0045 {
            mouseController.stopMoving()
        }
    }

    private func handleVoiceButton() {
        guard let mapping = keymap["voice"] else { return }
        if mapping.type.lowercased() == "mode_toggle" {
            if isForwardingEnabled {
                toggleMouseMode(showHUD: true)
            }
            return
        }
        if mapping.type.lowercased() == "remote_dictation" {
            guard isForwardingEnabled else {
                viewModel.lastSignalSummary = "\(mapping.label) (voice) → 跳过：转发已暂停"
                refreshStatusUI()
                return
            }
            toggleRemoteDictation()
            return
        }

        let trusted = SystemEventPoster.isAccessibilityTrusted(prompt: false)
        let outcome: String
        if !isForwardingEnabled {
            outcome = "跳过：转发已暂停"
        } else if !trusted {
            outcome = "跳过：辅助功能未授权"
        } else {
            outcome = "已转发"
        }

        viewModel.lastSignalSummary = "\(mapping.label) (voice) → \(outcome)"
        lastKeyMenuItem.title = "最近按键：\(mapping.label) (voice)"
        BridgeLogger.shared.log("收到语音键 -> \(outcome)")
        refreshStatusUI()

        if isForwardingEnabled && trusted {
            SystemEventPoster.perform(mapping)
        }
    }

    private func handleVoiceButtonRelease() {
        guard keymap["voice"]?.type.lowercased() == "remote_dictation", let start = dictationStartDate else { return }
        // 按住超过 0.45 秒后松开：自动结束录音并上屏；短按则保持持续聆听直到再次按语音键
        if Date().timeIntervalSince(start) >= 0.45 {
            stopRemoteDictation()
        } else if dictationPhase == .recording {
            // HTT 松键会关闭物理音频流；短按听写需要显式开启后续采集。
            if !voiceMonitor.startMicrophone() { stopRemoteDictation() }
        }
    }

    private func toggleRemoteDictation() {
        switch dictationPhase {
        case .idle: startRemoteDictation()
        case .recording: stopRemoteDictation()
        case .authorizing: cancelCurrentRecording()
        case .draining: queuedDictationPress = queuedDictationPress == nil ? Date() : nil
        }
    }

    private func startRemoteDictation(at press: Date = Date()) {
        guard isForwardingEnabled else { return }
        guard SystemEventPoster.isAccessibilityTrusted() else {
            voiceOverlay.showFailed("请先授予辅助功能权限，以便输入听写文字")
            return
        }
        cancelRetry()
        dictationPhase = .authorizing
        dictationStartDate = press
        let pause = lastDictationStop.map { press.timeIntervalSince($0) }
        dictationGeneration += 1
        let epoch = dictationGeneration
        voiceOverlay.showPreparing()
        dictationManager.prepare { [weak self] ready, message in
            guard let self, self.dictationGeneration == epoch, self.dictationPhase == .authorizing else { return }
            guard ready else {
                self.dictationPhase = .idle
                self.dictationStartDate = nil
                self.voiceOverlay.showFailed(message ?? "遥控器麦克风未连接")
                return
            }
            let vocabulary = self.vocabulary
            let terms = vocabulary.firstPassTerms(enabled: UserDefaults.standard.bool(forKey: DictationVocabulary.firstPassKey))
            self.dictation.begin(keepingAudio: self.dictationManager.enhanced && vocabulary.prompt != nil, terms: terms) { [weak self] output, segments in
                self?.completeRemoteDictation(output, segments: segments, turn: epoch, pause: pause)
            }
            self.voiceMonitor.onAudioSamples = { [weak self] samples in
                guard let self, !samples.isEmpty else { return }
                self.lastAudioAt = Date()
                self.voiceOverlay.updateLevels(samples)
                self.dictation.append(samples)
            }
            guard self.voiceMonitor.startMicrophone() else {
                self.voiceMonitor.onAudioSamples = nil
                self.dictation.abandonUnopenedTurn()
                self.dictationPhase = .idle
                self.dictationStartDate = nil
                self.voiceOverlay.showFailed("遥控器麦克风未连接")
                return
            }
            self.dictationPhase = .recording
            self.voiceOverlay.showRecording()
            self.dictationManager.warmUp()
            self.lastAudioAt = Date()
            self.viewModel.lastSignalSummary = "遥控器麦克风 → 正在聆听..."
            self.lastKeyMenuItem.title = "最近按键：🎙 遥控器听写中"
            BridgeLogger.shared.log("开始遥控器麦克风听写")
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                guard let self, Date().timeIntervalSince(self.lastAudioAt) >= 8 else { return }
                self.stopRemoteDictation()
            }
            self.dictationTimeoutTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopRemoteDictation() {
        if dictationPhase == .authorizing { cancelCurrentRecording(); return }
        guard dictationPhase == .recording else { return }
        dictationPhase = .draining
        lastDictationStop = Date()
        dictationStartDate = nil
        dictationTimeoutTimer?.invalidate()
        dictationTimeoutTimer = nil
        voiceOverlay.showFinalizing()
        dictation.prepareToFinish()
        voiceMonitor.stopMicrophone { [weak self] in self?.didDrainMicrophone(commit: true) }
    }

    private func didDrainMicrophone(commit: Bool) {
        guard dictationPhase == .draining else { return }
        dictationPhase = .idle
        if commit { dictation.finish() }
        if let press = queuedDictationPress {
            queuedDictationPress = nil
            startRemoteDictation(at: press)
        }
    }

    private func cancelCurrentRecording() {
        let recording = dictationPhase == .recording
        guard recording || dictationPhase == .authorizing else { return }
        dictationGeneration += 1
        dictationPhase = recording ? .draining : .idle
        dictationStartDate = nil
        voiceOverlay.hideImmediately()
        viewModel.lastSignalSummary = "已取消这次听写"
        if recording {
            dictationTimeoutTimer?.invalidate()
            dictationTimeoutTimer = nil
            dictation.cancelCurrent()
            voiceMonitor.onAudioSamples = nil
            voiceMonitor.stopMicrophone { [weak self] in self?.didDrainMicrophone(commit: false) }
        }
        refreshStatusUI()
    }

    private func cancelDictation() {
        let closing = dictationPhase == .recording || dictationPhase == .draining
        dictationGeneration += 1
        queuedDictationPress = nil
        inputGeneration += 1
        pendingInput?.cancel()
        pendingInput = nil
        deliveringTurn = nil
        cancelRetry()
        recent = nil
        lastDictationStop = nil
        dictationStartDate = nil
        dictationTimeoutTimer?.invalidate()
        dictationTimeoutTimer = nil
        dictation.cancel()
        dictationManager.cancel()
        voiceMonitor.onAudioSamples = nil
        if closing {
            dictationPhase = .draining
            voiceMonitor.stopMicrophone { [weak self] in self?.didDrainMicrophone(commit: false) }
        } else { dictationPhase = .idle }
        voiceOverlay.hideImmediately()
    }

    private func completeRemoteDictation(_ output: SpeechOutput, segments: [DictationSegment], turn: Int, pause: TimeInterval?) {
        guard isForwardingEnabled else { return }
        let showStatus = dictationPhase == .idle && dictationGeneration == turn
        switch output {
        case .failed(let message):
            if showStatus { voiceOverlay.showFailed(message) }
            viewModel.lastSignalSummary = message
        case .text(let text) where text.isEmpty:
            if showStatus { voiceOverlay.showFailed("未识别到语音内容") }
            viewModel.lastSignalSummary = "遥控器麦克风 → 未识别到内容"
        case .text(let text):
            if showStatus { voiceOverlay.showWriting(text) }
            let previous = pendingInput
            let epoch = inputGeneration
            deliveringTurn = turn
            pendingInput = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.inputGeneration == epoch else { return }
                let continuing = self.recent.flatMap { last in
                    DictationPunctuation.follows(turn: turn, previous: last.turn, pause: pause) ? last.insertion : nil
                }
                var receipt: DictationTarget.Insertion?
                let delivery = await SystemEventPoster.pasteText(text, continuing: continuing, onConfirmed: { receipt = $0 }) { self.inputGeneration == epoch }
                guard self.inputGeneration == epoch else { return }
                if self.deliveringTurn == turn { self.deliveringTurn = nil }
                self.cancelRetry()
                self.recent = segments.isEmpty && receipt == nil ? nil : RecentDictation(turn: turn, segments: segments, original: text, insertion: receipt)
                let canRetry = self.canRetryLastDictation
                if delivery == .confirmed {
                    if self.dictationPhase == .idle, self.dictationGeneration == turn { self.voiceOverlay.showCompleted(text, canRetry: canRetry) }
                    self.viewModel.lastSignalSummary = "遥控器听写 → 已输入 \(text.count) 个字符"
                } else {
                    if delivery == .unconfirmed {
                        self.unconfirmedText.append(text)
                        self.recoverDictationItem.isHidden = false
                    }
                    if self.dictationPhase == .idle, self.dictationGeneration == turn {
                        self.voiceOverlay.showUnconfirmed(text, dispatched: delivery == .dispatched, canRetry: canRetry)
                    }
                    self.viewModel.lastSignalSummary = delivery == .dispatched ? "听写文字已发送到当前光标" : "听写已保留，可从菜单复制"
                }
                self.refreshStatusUI()
            }
        }
        BridgeLogger.shared.log("遥控器听写结束")
        refreshStatusUI()
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    @objc private func retryLastDictation() {
        guard retryTask == nil, dictationPhase == .idle, !dictation.isProcessing, deliveringTurn == nil, let last = recent, !last.segments.isEmpty else { return }
        let words = vocabulary
        guard let prompt = words.prompt else { voiceOverlay.showNotice("请先设置听写常用词"); return }
        if last.lastPrompt == prompt, last.candidate != nil { showCandidate(); return }
        voiceOverlay.showRetrying()
        retryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await DictationPipeline.retry(last.segments, vocabulary: words, decode: self.dictationManager.retry)
            guard !Task.isCancelled, self.recent?.turn == last.turn else { return }
            self.retryTask = nil
            switch result {
            case .failed(let message): self.voiceOverlay.showFailed(message)
            case .text(let text):
                self.recent?.candidate = text
                self.recent?.lastPrompt = prompt
                self.showCandidate()
            }
        }
    }

    private func showCandidate(note: String? = nil) {
        guard let last = recent, let candidate = last.candidate else { return }
        guard candidate != last.original else { voiceOverlay.showNotice("重识别结果与原句一致"); return }
        let canReplace = last.insertion?.canReplace == true
        voiceOverlay.showReview(original: last.original, candidate: candidate, canReplace: canReplace,
                                note: note ?? (canReplace ? nil : "原输入位置未确认，可复制新结果。"))
    }

    private func replaceWithCandidate() {
        guard retryTask == nil, let last = recent, let text = last.candidate else { return }
        guard let insertion = last.insertion, insertion.canReplace else { showCandidate(note: "原输入位置已变化，可复制新结果。"); return }
        voiceOverlay.showNotice("正在替换原句…")
        retryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var receipt: DictationTarget.Insertion?
            let replaced = await SystemEventPoster.pasteText(text, replacing: insertion, onConfirmed: { receipt = $0 }) {
                !Task.isCancelled && self.recent?.turn == last.turn
            }
            guard !Task.isCancelled, self.recent?.turn == last.turn else { return }
            self.retryTask = nil
            if replaced == .confirmed {
                self.recent?.original = text
                self.recent?.insertion = receipt
                self.voiceOverlay.showNotice("已替换原句")
            } else {
                self.recent?.insertion = nil
                self.showCandidate(note: "替换未确认，可复制新结果。")
            }
        }
    }

    @objc private func copyUnconfirmedDictation() {
        guard !unconfirmedText.isEmpty else { return }
        if copyDictation(unconfirmedText.joined(separator: "\n")) {
            unconfirmedText.removeAll()
            recoverDictationItem.isHidden = true
            voiceOverlay.dismissUnconfirmed()
        }
    }

    private func copyDictation(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        return board.setString(text, forType: .string)
    }

    private func toggleMouseMode(showHUD: Bool) {
        isMouseMode.toggle()
        if !isMouseMode {
            mouseController.stopMoving()
        }
        mouseModeMenuItem.state = isMouseMode ? .on : .off
        updateStatusBarIcon()
        BridgeLogger.shared.log("模式切换: \(isMouseMode ? "鼠标模式（飞鼠）" : "普通按键模式")")
        if showHUD {
            modeHUD.show(message: isMouseMode
                ? "🖱 鼠标模式已开启（方向键移光标 · OK 左键 · 返回右键）"
                : "⌨️ 已切回普通按键模式")
        }
        refreshStatusUI()
    }

    private func updateStatusBarIcon() {
        guard let button = statusItem.button else { return }
        let symbolName = isMouseMode ? "computermouse.fill" : "av.remote"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Chromecast Remote")
            ?? NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: "Chromecast Remote")
        image?.isTemplate = true
        button.image = image
        button.toolTip = isMouseMode
            ? "Chromecast 遥控器（当前：鼠标模式）"
            : "Chromecast 遥控器（当前：普通按键模式）"
    }

    private func updateKeyMapping(code: String, preset: ActionPreset) {
        let baseName = KeymapStore.orderedKeys.first(where: { $0.code == code })?.defaultLabel ?? code
        keymap[code] = preset.makeMapping(label: baseName)
        KeymapStore.save(keymap)
        BridgeLogger.shared.log("已修改按键映射 \(code) (\(baseName)) -> \(preset.title)")
        refreshStatusUI()
    }

    private func updateCustomShortcutMapping(code: String, keyCode: UInt16, modifiers: [String]) {
        let baseName = KeymapStore.orderedKeys.first(where: { $0.code == code })?.defaultLabel ?? code
        let shortcutText = KeymapStore.formatShortcut(keyCode: keyCode, modifiers: modifiers)
        keymap[code] = KeyMapping(
            label: "\(baseName) (\(shortcutText))",
            type: "key",
            keyCode: keyCode,
            modifiers: modifiers,
            mediaKey: nil,
            repeatable: false
        )
        KeymapStore.save(keymap)
        BridgeLogger.shared.log("已录制自定义快捷键 \(code) (\(baseName)) -> \(shortcutText)")
        refreshStatusUI()
    }

    private func updateDoubleModifierMapping(code: String, modifier: String) {
        let baseName = KeymapStore.orderedKeys.first(where: { $0.code == code })?.defaultLabel ?? code
        let shortcutText = KeymapStore.formatDoubleModifier(modifier)
        keymap[code] = KeyMapping(
            label: "\(baseName) (\(shortcutText))",
            type: "double_modifier",
            keyCode: nil,
            modifiers: [modifier],
            mediaKey: nil,
            repeatable: false
        )
        KeymapStore.save(keymap)
        BridgeLogger.shared.log("已录制双击修饰键 \(code) (\(baseName)) -> \(shortcutText)")
        refreshStatusUI()
    }

    private func resetDefaultKeymap() {
        keymap = KeymapStore.defaultMappings
        KeymapStore.save(keymap)
        BridgeLogger.shared.log("已恢复默认按键映射")
        refreshStatusUI()
    }

    private func runMuteTest() {
        let trusted = SystemEventPoster.isAccessibilityTrusted(prompt: true)
        refreshStatusUI()
        guard trusted else {
            let alert = NSAlert()
            alert.messageText = "需要先授予「辅助功能」权限"
            alert.informativeText = "请在系统设置 → 隐私与安全性 → 辅助功能 中勾选 ChromecastRemoteBridge，再点击「测试发送静音」。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "去系统设置授权")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                requestAccessibility()
            }
            return
        }
        SystemEventPoster.postMuteTest()
        viewModel.lastSignalSummary = "手动测试 → 已发送系统静音"
        BridgeLogger.shared.log("已执行手动测试发送静音")
        refreshStatusUI()
    }

    private func refreshStatusUI() {
        let trusted = SystemEventPoster.isAccessibilityTrusted(prompt: false)
        if let prev = lastTrustedState, prev != trusted {
            BridgeLogger.shared.log("辅助功能权限变更: \(trusted ? "已授权" : "未授权")")
        }
        lastTrustedState = trusted

        let streamText = viewModel.connectionText
        let modeText = isForwardingEnabled ? (isMouseMode ? "飞鼠模式" : "按键模式") : "已暂停"
        let axText = trusted ? "" : " · 需授权"
        statusMenuItem.title = "\(streamText) · \(modeText)\(axText)"
        accessibilityMenuItem.isHidden = trusted
        retryDictationItem.isHidden = !canRetryLastDictation || dictationPhase != .idle || dictation.isProcessing || deliveringTurn != nil

        viewModel.isAccessibilityTrusted = trusted
        viewModel.isForwardingEnabled = isForwardingEnabled
        viewModel.isMouseMode = isMouseMode
        viewModel.keymap = keymap
    }

    @objc private func openSettingsWindow() {
        refreshStatusUI()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindowController.showWindow(nil)
        settingsWindowController.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleEnabled() {
        isForwardingEnabled.toggle()
        enabledMenuItem.state = isForwardingEnabled ? .on : .off
        if !isForwardingEnabled {
            cancelDictation()
            mouseController.stopMoving()
            keyMonitor.resetPressedState()
        }
        BridgeLogger.shared.log("按键转发状态变更: \(isForwardingEnabled ? "启用" : "暂停")")
        refreshStatusUI()
    }

    @objc private func toggleMouseModeAction() {
        toggleMouseMode(showHUD: true)
    }

    @objc private func requestAccessibility() {
        _ = SystemEventPoster.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshStatusUI()
    }

    @objc private func requestInputMonitoring() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openKeymapFile() {
        _ = KeymapStore.loadOrCreate()
        NSWorkspace.shared.open(AppPaths.keymapURL)
    }

    @objc private func openLogFile() {
        NSWorkspace.shared.open(AppPaths.logURL)
    }

    @objc private func reloadKeymap() {
        keymap = KeymapStore.loadOrCreate()
        BridgeLogger.shared.log("已重新加载 keymap.json")
        refreshStatusUI()
    }

    @objc private func toggleLaunchAtLogin() {
        let agentURL = AppPaths.launchAgentURL
        if FileManager.default.fileExists(atPath: agentURL.path) {
            try? FileManager.default.removeItem(at: agentURL)
            launchAtLoginMenuItem.state = .off
            BridgeLogger.shared.log("已关闭开机自动启动")
        } else {
            let dir = agentURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "Label": "com.marzer.chromecast-remote-bridge",
                "ProgramArguments": [AppPaths.appExecutablePath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: agentURL, options: .atomic)
                launchAtLoginMenuItem.state = .on
                BridgeLogger.shared.log("已开启开机自动启动: \(agentURL.path)")
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

signal(SIGINT) { _ in
    DispatchQueue.main.async { NSApp.terminate(nil) }
}
signal(SIGTERM) { _ in
    DispatchQueue.main.async { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
