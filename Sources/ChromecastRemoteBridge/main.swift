import AppKit
import ApplicationServices
import AVFoundation
import CoreBluetooth
import CoreGraphics
import Foundation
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
        "voice": KeyMapping(label: "语音键 (聚焦搜索)", type: "key", keyCode: 49, modifiers: ["command"], mediaKey: nil, repeatable: false)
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

    static func pasteText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let pasteboard = NSPasteboard.general
        let previousString = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            postKey(keyCode: 9, modifierNames: ["command"]) // Cmd + V
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if let previousString {
                    pasteboard.clearContents()
                    pasteboard.setString(previousString, forType: .string)
                }
            }
        }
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
    case recording
    case finalizing
    case completed(String)
    case failed(String)
}

final class RemoteVoiceOverlayModel: ObservableObject {
    @Published var state: RemoteVoiceOverlayState = .hidden
    @Published var transcript: String = ""
    var onFinishAndPaste: (() -> Void)?
}

private enum RemoteVoiceOverlayLayout {
    static let designWidth: CGFloat = 940
    static let fixedHeight: CGFloat = 450
    static let compactScale: CGFloat = 0.5
    static let compactInset: CGFloat = 24
    static let controlsWidth: CGFloat = 54 + 70 * 2 + 8 * 2
    static let messageWidth: CGFloat = 342
    static let previewWidth: CGFloat = 596
}

final class RemoteVoiceOverlayController {
    private let model = RemoteVoiceOverlayModel()
    private var panel: RemoteVoiceFloatingPanel?
    private var hideWorkItem: DispatchWorkItem?

    var onFinishAndPaste: (() -> Void)? {
        didSet { model.onFinishAndPaste = onFinishAndPaste }
    }

    func showRecording(transcript: String = "") {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.transcript = transcript
        model.state = .recording
        presentPanel()
    }

    func updateTranscript(_ text: String) {
        model.transcript = text
        if case .hidden = model.state { return }
        presentPanel()
    }

    func showFinalizing() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.state = .finalizing
        presentPanel()
    }

    func showCompleted(_ text: String) {
        hideWorkItem?.cancel()
        model.transcript = text
        model.state = .completed(text)
        presentPanel()
        scheduleAutoHide(after: 1.35)
    }

    func showFailed(_ message: String) {
        hideWorkItem?.cancel()
        model.state = .failed(message)
        presentPanel()
        scheduleAutoHide(after: 2.0)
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
        let size = NSSize(
            width: RemoteVoiceOverlayLayout.designWidth * RemoteVoiceOverlayLayout.compactScale + RemoteVoiceOverlayLayout.compactInset * 2,
            height: RemoteVoiceOverlayLayout.fixedHeight * RemoteVoiceOverlayLayout.compactScale + RemoteVoiceOverlayLayout.compactInset * 2
        )

        if !(panel.contentView is NSHostingView<AnyView>) {
            let content = AnyView(
                RemoteVoiceOverlayView(model: model)
                    .frame(
                        width: RemoteVoiceOverlayLayout.designWidth,
                        height: RemoteVoiceOverlayLayout.fixedHeight
                    )
                    .scaleEffect(RemoteVoiceOverlayLayout.compactScale)
                    .frame(
                        width: RemoteVoiceOverlayLayout.designWidth * RemoteVoiceOverlayLayout.compactScale,
                        height: RemoteVoiceOverlayLayout.fixedHeight * RemoteVoiceOverlayLayout.compactScale
                    )
                    .padding(RemoteVoiceOverlayLayout.compactInset)
                    .frame(width: size.width, height: size.height)
            )
            panel.contentView = NSHostingView(rootView: content)
        }

        if !panel.isVisible {
            let mouseLocation = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
            if let visibleFrame = screen?.visibleFrame {
                let origin = NSPoint(
                    x: visibleFrame.midX - size.width / 2,
                    y: visibleFrame.minY + 24 - RemoteVoiceOverlayLayout.compactInset
                )
                panel.setFrame(NSRect(origin: origin, size: size), display: true)
            }
            panel.orderFrontRegardless()
        }
    }

    private func makePanel() -> RemoteVoiceFloatingPanel {
        let panel = RemoteVoiceFloatingPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .utilityWindow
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

    private var hasLivePreview: Bool {
        let trimmed = model.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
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
                    Label("已输入 · 遥控器语音", systemImage: "checkmark")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
            default:
                VStack(spacing: 8) {
                    if hasLivePreview {
                        transcriptPreview
                    }
                    unifiedCapsule
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var transcriptPreview: some View {
        RemoteVoiceSurface(form: .preview) {
            Text(model.transcript)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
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
                    Button {
                        model.onFinishAndPaste?()
                    } label: {
                        Label("完成", systemImage: "checkmark")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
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
            RemoteVoiceWaveformDecoration(isActive: isAnimating)
                .frame(width: 70, height: 44)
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
            RemoteVoiceWaveformDecoration(isActive: isAnimating)
                .frame(width: 70, height: 44)
        }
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
    var isActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isActive || reduceMotion)) { context in
            waveform(phase: isActive && !reduceMotion
                     ? context.date.timeIntervalSinceReferenceDate * .pi * 2 : 0)
        }
        .allowsHitTesting(false)
    }

    private func waveform(phase: Double) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let middle = size.height / 2
            let step: CGFloat = 8

            Path { path in
                for x in stride(from: CGFloat.zero, through: size.width, by: step) {
                    let progress = x / max(size.width, 1)
                    let envelope = sin(progress * .pi)
                    let pulse = 0.35 + abs(sin(progress * .pi * 3.5 + phase)) * 0.65
                    let halfHeight = 3 + envelope * 15 * pulse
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

final class LogStreamMonitor {
    private var process: Process?
    private var outputPipe: Pipe?
    private var errorPipe: Pipe?
    private var buffer = Data()
    private var isStopped = false
    private var didLogFirstReportLine = false

    private var activeUsage: UInt16?
    private var repeatInitialTimer: Timer?
    private var repeatIntervalTimer: Timer?
    private var repeatSafetyTimer: Timer?

    var onUsageReceived: ((UInt16, Bool) -> Void)?
    var onUsageReleased: ((UInt16) -> Void)?
    var onStatusChanged: ((Bool) -> Void)?

    private let reportRegex = try! NSRegularExpression(
        pattern: #"Updated input report for ID #2: \{length = 2, bytes = 0x([0-9a-fA-F]{4})\}"#,
        options: []
    )

    func start() {
        isStopped = false
        launchLogProcess()
    }

    func stop() {
        isStopped = true
        resetPressedState()
        terminateLogProcess()
    }

    func resetPressedState() {
        stopRepeatTimers()
        if let prev = activeUsage {
            activeUsage = nil
            onUsageReleased?(prev)
        }
    }

    private func launchLogProcess() {
        guard !isStopped else { return }
        terminateLogProcess()
        didLogFirstReportLine = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        let predicate = "subsystem == \"com.apple.bluetooth\" AND process == \"BTLEServer\" AND eventMessage CONTAINS \"Updated input report\""
        proc.arguments = [
            "stream",
            "--style", "compact",
            "--level", "debug",
            "--predicate", predicate
        ]

        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                return
            }
            DispatchQueue.main.async {
                self?.consume(data: data)
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty,
               let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                BridgeLogger.shared.log("log stream stderr: \(text)")
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            DispatchQueue.main.async {
                guard let self else { return }
                self.outputPipe?.fileHandleForReading.readabilityHandler = nil
                self.errorPipe?.fileHandleForReading.readabilityHandler = nil
                self.outputPipe = nil
                self.errorPipe = nil
                self.process = nil
                self.onStatusChanged?(false)
                if !self.isStopped {
                    BridgeLogger.shared.log("log stream 进程退出(status=\(terminated.terminationStatus))，2 秒后重连")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        self?.launchLogProcess()
                    }
                }
            }
        }

        do {
            try proc.run()
            self.process = proc
            self.outputPipe = pipe
            self.errorPipe = errPipe
            onStatusChanged?(true)
            BridgeLogger.shared.log("已启动蓝牙按键日志流监听")
        } catch {
            BridgeLogger.shared.log("启动 /usr/bin/log stream 失败: \(error.localizedDescription)")
            onStatusChanged?(false)
        }
    }

    private func terminateLogProcess() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        errorPipe?.fileHandleForReading.readabilityHandler = nil
        outputPipe = nil
        errorPipe = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
    }

    private func consume(data: Data) {
        buffer.append(data)
        while let newlineRange = buffer.firstRange(of: Data([0x0A])) {
            let lineData = buffer.subdata(in: 0..<newlineRange.lowerBound)
            buffer.removeSubrange(0..<newlineRange.upperBound)
            if let line = String(data: lineData, encoding: .utf8) {
                processLine(line)
            }
        }
    }

    private func processLine(_ line: String) {
        if !didLogFirstReportLine && line.contains("Updated input report") {
            didLogFirstReportLine = true
            BridgeLogger.shared.log("日志流已接收到首条 BTLEServer 报文")
        }

        let nsLine = line as NSString
        let range = NSRange(location: 0, length: nsLine.length)
        guard let match = reportRegex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges >= 2 else {
            return
        }

        let hexStr = nsLine.substring(with: match.range(at: 1))
        guard let rawBE = UInt16(hexStr, radix: 16) else { return }
        let usage = ((rawBE & 0xFF00) >> 8) | ((rawBE & 0x00FF) << 8)
        handleUsagePacket(usage)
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
    private let gain: Float = 4.5

    func reset() {
        predictor = 0
        stepIndex = 0
    }

    func decode(_ data: Data) -> [Float] {
        var result: [Float] = []
        result.reserveCapacity(data.count * 2)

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
            let normalized = (Float(predictor) / 32768.0) * gain
            result.append(max(-1.0, min(1.0, normalized)))
        }

        for byte in data {
            stepSample(byte & 0x0F)
            stepSample((byte >> 4) & 0x0F)
        }
        return result
    }
}

final class RemoteVoiceDictationManager {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) ?? SFSpeechRecognizer()
    private let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let decoder = IMAADPCMDecoder()

    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestTranscript = ""
    private var finishTimer: Timer?
    private var completionHandler: ((String) -> Void)?

    var onPartialText: ((String) -> Void)?

    func beginSession(onReady: @escaping (Bool, String?) -> Void) {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            startRecognitionTask()
            onReady(true, nil)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { authStatus in
                DispatchQueue.main.async {
                    if authStatus == .authorized {
                        self.startRecognitionTask()
                        onReady(true, nil)
                    } else {
                        onReady(false, "请在「系统设置 → 隐私与安全性 → 语音识别」中允许本应用")
                    }
                }
            }
        default:
            onReady(false, "语音识别权限未开启，请在系统设置中允许")
        }
    }

    private func startRecognitionTask() {
        cancel()
        decoder.reset()
        latestTranscript = ""

        guard let recognizer, recognizer.isAvailable else {
            BridgeLogger.shared.log("语音识别服务当前不可用")
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        self.request = req

        self.task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                self.latestTranscript = text
                DispatchQueue.main.async {
                    self.onPartialText?(text)
                }
                if result.isFinal {
                    self.completeIfWaiting()
                }
            } else if error != nil {
                self.completeIfWaiting()
            }
        }
    }

    func appendADPCM(_ data: Data) {
        guard let request else { return }
        let samples = decoder.decode(data)
        guard !samples.isEmpty else { return }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount
        if let channel = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    channel.update(from: base, count: samples.count)
                }
            }
        }
        request.append(buffer)
    }

    func finishSession(completion: @escaping (String) -> Void) {
        self.completionHandler = completion
        request?.endAudio()
        finishTimer?.invalidate()
        finishTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            self?.completeIfWaiting()
        }
    }

    private func completeIfWaiting() {
        guard let handler = completionHandler else { return }
        completionHandler = nil
        finishTimer?.invalidate()
        finishTimer = nil
        let finalText = latestTranscript
        cancel()
        DispatchQueue.main.async {
            handler(finalText)
        }
    }

    func cancel() {
        finishTimer?.invalidate()
        finishTimer = nil
        completionHandler = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }
}

// MARK: - CoreBluetooth Voice Button Monitor

final class VoiceButtonMonitor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let targetUUID = UUID(uuidString: "6187539C-5028-4ECD-2DD1-5F4FC38A19AB")!
    private let voiceServiceUUID = CBUUID(string: "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    private let voiceTXCharUUID = CBUUID(string: "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
    private let voiceRXCharUUID = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
    private let voiceControlCharUUID = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var isVoicePressed = false
    private var reconnectWorkItem: DispatchWorkItem?

    var onVoicePressed: (() -> Void)?
    var onVoiceReleased: (() -> Void)?
    var onAudioData: ((Data) -> Void)?

    func start() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    func stop() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        if let p = peripheral {
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        isVoicePressed = false
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            connectIfAvailable()
        case .unauthorized:
            BridgeLogger.shared.log("蓝牙权限未授权：语音键暂不可用（不影响其它 14 个按键）")
        case .poweredOff, .unsupported, .resetting, .unknown:
            break
        @unknown default:
            break
        }
    }

    private func connectIfAvailable() {
        guard let central, central.state == .poweredOn else { return }
        if let known = central.retrievePeripherals(withIdentifiers: [targetUUID]).first {
            peripheral = known
            known.delegate = self
            central.connect(known, options: nil)
            return
        }
        let connected = central.retrieveConnectedPeripherals(withServices: [voiceServiceUUID])
        if let found = connected.first(where: { $0.identifier == targetUUID }) ?? connected.first {
            peripheral = found
            found.delegate = self
            central.connect(found, options: nil)
            return
        }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.connectIfAvailable()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: item)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        BridgeLogger.shared.log("CoreBluetooth 已连接遥控器语音服务")
        peripheral.discoverServices([voiceServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isVoicePressed = false
        scheduleReconnect()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        scheduleReconnect()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for service in services where service.uuid == voiceServiceUUID {
            peripheral.discoverCharacteristics([voiceTXCharUUID, voiceRXCharUUID, voiceControlCharUUID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        for char in chars {
            if char.uuid == voiceTXCharUUID {
                txChar = char
                let writeType: CBCharacteristicWriteType = char.properties.contains(.write) ? .withResponse : .withoutResponse
                peripheral.writeValue(Data([0x0A, 0x01, 0x00, 0x00, 0x03]), for: char, type: writeType)
            } else if char.uuid == voiceRXCharUUID {
                peripheral.setNotifyValue(true, for: char)
                BridgeLogger.shared.log("已订阅遥控器麦克风音频通道 (AB5E0003)")
            } else if char.uuid == voiceControlCharUUID {
                peripheral.setNotifyValue(true, for: char)
                BridgeLogger.shared.log("已订阅遥控器语音按键通知 (AB5E0004)")
            }
        }
    }

    func startMicrophone() {
        guard let peripheral, let txChar else { return }
        let writeType: CBCharacteristicWriteType = txChar.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data([0x0C, 0x00, 0x01]), for: txChar, type: writeType)
    }

    func stopMicrophone() {
        guard let peripheral, let txChar else { return }
        let writeType: CBCharacteristicWriteType = txChar.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data([0x0D]), for: txChar, type: writeType)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        if characteristic.uuid == voiceRXCharUUID {
            onAudioData?(data)
            return
        }
        guard characteristic.uuid == voiceControlCharUUID else { return }
        let bytes = [UInt8](data)
        if bytes.count >= 3 && bytes[0] == 0x04 && bytes[1] == 0x03 && bytes[2] == 0x02 {
            if !isVoicePressed {
                isVoicePressed = true
                onVoicePressed?()
            }
        } else if bytes.count >= 2 && bytes[0] == 0x00 && bytes[1] == 0x02 {
            if isVoicePressed {
                isVoicePressed = false
                onVoiceReleased?()
            }
        }
    }
}

// MARK: - SwiftUI Settings View & ViewModel

final class BridgeViewModel: ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var isForwardingEnabled = true
    @Published var isStreamRunning = false
    @Published var isMouseMode = true
    @Published var lastSignalSummary = "按下遥控器任意键即可实时查看响应"
    @Published var keymap: [String: KeyMapping] = [:]

    var onRequestAccessibility: (() -> Void)?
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
                            color: model.isStreamRunning ? .green : .orange,
                            text: model.isStreamRunning ? "遥控器已连接" : "正在连接遥控器"
                        )
                        statusPill(
                            color: model.isAccessibilityTrusted ? .blue : .orange,
                            text: model.isAccessibilityTrusted ? "系统控制已就绪" : "需要辅助功能权限"
                        )
                    }
                }

                Spacer()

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
    private var isStreamRunning = false
    private var lastTrustedState: Bool?
    private let logMonitor = LogStreamMonitor()
    private let voiceMonitor = VoiceButtonMonitor()
    private let dictationManager = RemoteVoiceDictationManager()
    private var isDictating = false
    private var dictationStartDate: Date?
    private var dictationTimeoutTimer: Timer?
    private var accessibilityPollTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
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
            self?.refreshStatusUI()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        accessibilityPollTimer?.invalidate()
        mouseController.stopMoving()
        logMonitor.stop()
        voiceMonitor.stop()
        BridgeLogger.shared.log("ChromecastRemoteBridge 已退出")
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon()

        let menu = NSMenu()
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
        logMonitor.onStatusChanged = { [weak self] running in
            self?.isStreamRunning = running
            self?.refreshStatusUI()
        }

        logMonitor.onUsageReceived = { [weak self] usage, isRepeat in
            self?.handleHIDUsage(usage, isRepeat: isRepeat)
        }

        logMonitor.onUsageReleased = { [weak self] usage in
            self?.handleHIDUsageRelease(usage)
        }

        voiceMonitor.onVoicePressed = { [weak self] in
            self?.handleVoiceButton()
        }

        voiceMonitor.onVoiceReleased = { [weak self] in
            self?.handleVoiceButtonRelease()
        }

        voiceMonitor.onAudioData = { [weak self] data in
            guard let self, self.isDictating else { return }
            self.dictationManager.appendADPCM(data)
        }

        dictationManager.onPartialText = { [weak self] text in
            guard let self, self.isDictating else { return }
            self.voiceOverlay.updateTranscript(text)
        }

        voiceOverlay.onFinishAndPaste = { [weak self] in
            self?.stopRemoteDictation()
        }

        logMonitor.start()
        voiceMonitor.start()
    }

    private func handleHIDUsage(_ usage: UInt16, isRepeat: Bool) {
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
        guard let mapping = keymap["voice"],
              mapping.type.lowercased() == "remote_dictation",
              isDictating,
              let start = dictationStartDate else {
            return
        }
        // 按住超过 0.45 秒后松开：自动结束录音并上屏；短按则保持持续聆听直到再次按语音键
        if Date().timeIntervalSince(start) >= 0.45 {
            stopRemoteDictation()
        }
    }

    private func toggleRemoteDictation() {
        if isDictating {
            stopRemoteDictation()
        } else {
            startRemoteDictation()
        }
    }

    private func startRemoteDictation() {
        dictationManager.beginSession { [weak self] ready, errorMessage in
            guard let self else { return }
            guard ready else {
                self.voiceOverlay.showFailed(errorMessage ?? "语音识别未授权")
                BridgeLogger.shared.log("遥控器听写启动失败: \(errorMessage ?? "未授权")")
                return
            }
            self.isDictating = true
            self.dictationStartDate = Date()
            self.voiceMonitor.startMicrophone()
            self.voiceOverlay.showRecording()
            self.viewModel.lastSignalSummary = "遥控器麦克风 → 正在聆听..."
            self.lastKeyMenuItem.title = "最近按键：🎙 遥控器听写中"
            BridgeLogger.shared.log("开始遥控器麦克风听写")

            self.dictationTimeoutTimer?.invalidate()
            self.dictationTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: false) { [weak self] _ in
                self?.stopRemoteDictation()
            }
        }
    }

    private func stopRemoteDictation() {
        guard isDictating else { return }
        isDictating = false
        dictationStartDate = nil
        dictationTimeoutTimer?.invalidate()
        dictationTimeoutTimer = nil
        voiceMonitor.stopMicrophone()
        voiceOverlay.showFinalizing()

        dictationManager.finishSession { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.voiceOverlay.showFailed("未识别到语音内容")
                self.viewModel.lastSignalSummary = "遥控器麦克风 → 未识别到内容"
                BridgeLogger.shared.log("遥控器听写结束：未识别到内容")
            } else {
                self.voiceOverlay.hideImmediately()
                SystemEventPoster.pasteText(trimmed)
                self.voiceOverlay.showCompleted(trimmed)
                self.viewModel.lastSignalSummary = "遥控器听写 → \(trimmed)"
                BridgeLogger.shared.log("遥控器听写输入: \(trimmed)")
            }
            self.refreshStatusUI()
        }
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

        let streamText = isStreamRunning ? "遥控器已连接" : "连接中"
        let modeText = isForwardingEnabled ? (isMouseMode ? "飞鼠模式" : "按键模式") : "已暂停"
        let axText = trusted ? "" : " · 需授权"
        statusMenuItem.title = "\(streamText) · \(modeText)\(axText)"
        accessibilityMenuItem.isHidden = trusted

        viewModel.isAccessibilityTrusted = trusted
        viewModel.isForwardingEnabled = isForwardingEnabled
        viewModel.isStreamRunning = isStreamRunning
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
            mouseController.stopMoving()
            logMonitor.resetPressedState()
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
