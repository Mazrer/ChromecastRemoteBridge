import AppKit
import ApplicationServices
import Carbon

struct DictationTarget {
    let pid: pid_t
    private let window: AXUIElement?
    private let responder: AXUIElement?
    private let frontmostPID: () -> pid_t?

    static func capture(frontmostPID: @escaping () -> pid_t?) -> Self? {
        guard !IsSecureEventInputEnabled(), let pid = frontmostPID(),
              pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        // Chromium 可能在辅助功能客户端首次请求时才创建编辑器节点。
        let focus = elementAttribute(app, kAXFocusedUIElementAttribute)
        guard allowsPaste(in: focus) else { return nil }
        return Self(pid: pid, window: elementAttribute(app, kAXFocusedWindowAttribute), responder: focus, frontmostPID: frontmostPID)
    }

    private func currentApp(checkWindow: Bool = true) -> AXUIElement? {
        guard !IsSecureEventInputEnabled(), frontmostPID() == pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if checkWindow, let window {
            guard let current = Self.elementAttribute(app, kAXFocusedWindowAttribute), CFEqual(window, current) else { return nil }
        }
        return app
    }

    var acceptsKeyboardInput: Bool {
        guard let app = currentApp(checkWindow: false) else { return false }
        return Self.allowsPaste(in: Self.elementAttribute(app, kAXFocusedUIElementAttribute))
    }

    func focusedField() -> AXUIElement? {
        guard let responder, let app = currentApp(), let current = Self.elementAttribute(app, kAXFocusedUIElementAttribute),
              CFEqual(responder, current), Self.allowsPaste(in: current) else { return nil }
        let role = Self.attribute(current, kAXRoleAttribute) as? String
        if Self.attribute(current, kAXIsEditableAttribute) as? Bool == true ||
            [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return current }
        // 旧版曾尝试替用户选中输入框：
        // Codex 有时把焦点留在页面本身。只接管当前页面唯一可见且明确为空的编辑器。
        // 现在只核对当前响应者及其可编辑祖先，由系统决定粘贴位置。
        guard let parent = Self.elementAttribute(current, kAXEditableAncestorAttribute),
              Self.allowsPaste(in: parent) else { return nil }
        return parent
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func allowsPaste(in focus: AXUIElement?) -> Bool {
        guard let focus else { return true }
        guard attribute(focus, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              attribute(focus, kAXEnabledAttribute) as? Bool != false else { return false }
        let role = attribute(focus, kAXRoleAttribute) as? String
        return ![kAXButtonRole, kAXCheckBoxRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole, kAXRadioButtonRole].contains(role)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    struct Position: Equatable {
        let location: Int
        let length: Int
        let count: Int?
        var emptyParagraph = false
    }

    struct Confirmation {
        private var firstMatch: ContinuousClock.Instant?

        mutating func observe(_ matches: Bool, at now: ContinuousClock.Instant) -> Bool {
            guard matches else { firstMatch = nil; return false }
            guard let firstMatch else { firstMatch = now; return false }
            return now - firstMatch >= .milliseconds(220)
        }
    }

    struct Insertion {
        let target: DictationTarget
        let original: String
        let location: Int
        let after: Position

        private var range: CFRange { CFRange(location: location, length: original.utf16.count) }

        private func hasOriginal(in field: AXUIElement) -> Bool {
            var span = range
            guard let parameter = AXValueCreate(.cfRange, &span) else { return false }
            var value: CFTypeRef?
            return AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success && value as? String == original
        }

        var canReplace: Bool {
            guard let field = target.focusedField(), DictationTarget.position(in: field) == after else { return false }
            return hasOriginal(in: field)
        }

        func ends(in field: AXUIElement?, at position: Position?) -> Bool {
            guard let field, position == after, let focused = target.focusedField(), CFEqual(focused, field) else { return false }
            return hasOriginal(in: field)
        }

        func selectOriginal(in field: AXUIElement) -> Bool {
            guard let focused = target.focusedField(), CFEqual(field, focused), canReplace else { return false }
            var span = range
            guard let value = AXValueCreate(.cfRange, &span),
                  AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success,
                  let selection = DictationTarget.position(in: field),
                  selection.location == span.location, selection.length == span.length,
                  target.focusedField() != nil else { return false }
            return hasOriginal(in: field)
        }
    }

    func insertion(of text: String, afterPrefixOfLength prefixLength: Int = 0, from before: Position, in field: AXUIElement) -> Insertion? {
        guard let after = Self.position(in: field), after.length == 0 else { return nil }
        let length = prefixLength + text.utf16.count
        let start = (before.emptyParagraph || before.count == before.length) && after.count == length ? 0 : before.location
        guard after.location == start + length else { return nil }
        // 段间逗号属于两段的边界，重识别替换只选中本次说出的文字。
        let insertion = Insertion(target: self, original: text, location: start + prefixLength, after: after)
        return insertion.canReplace ? insertion : nil
    }

    private static func showsPlaceholder(_ field: AXUIElement, at position: Position) -> Bool {
        // 网页占位提示也会被计入字符数。只有编辑器明确标记为空时才能整段写入。
        guard position.length == 0, let placeholder = attribute(field, kAXPlaceholderValueAttribute) as? String,
              !placeholder.isEmpty, position.count == placeholder.utf16.count else { return false }
        return attribute(field, kAXValueAttribute) as? String == placeholder
    }

    static func position(in field: AXUIElement, checkPlaceholder: Bool = false) -> Position? {
        var selection = attribute(field, kAXSelectedTextRangeAttribute)
        if selection == nil, let ranges = attribute(field, kAXSelectedTextRangesAttribute) as? [AXValue], ranges.count == 1 {
            selection = ranges[0]
        }
        guard let value = selection, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        var position = Position(location: range.location, length: range.length, count: attribute(field, kAXNumberOfCharactersAttribute) as? Int)
        if checkPlaceholder, position.count == 1, range.length == 0, range.location == 1 {
            // Chromium 的范围有时忽略占位符，此时字段中最多只有这一个字符。
            position.emptyParagraph = attribute(field, kAXValueAttribute) as? String == "\n"
        }
        if checkPlaceholder, !position.emptyParagraph {
            position.emptyParagraph = showsPlaceholder(field, at: position)
        }
        return position
    }

    static func containsInsertedText(_ text: String, in field: AXUIElement, from before: Position, changedDuringInput: Bool) -> Bool {
        guard let after = position(in: field) else { return false }
        if before.emptyParagraph, showsPlaceholder(field, at: after) { return false }
        func parameterized(_ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyParameterizedAttributeValue(field, name as CFString, parameter, &value) == .success ? value : nil
        }
        func read(_ range: CFRange) -> String? {
            var range = range
            guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
            return parameterized(kAXStringForRangeParameterizedAttribute, parameter) as? String
        }
        let exact = confirms(text, before: before, after: after, changedDuringInput: changedDuringInput) { range in
            let raw = read(range)
            guard raw != text, text.contains("\n") else { return raw }
            // Chromium 可能从范围文本中省略段落分隔符；逐行核对可以保留输入框里已有的草稿。
            var offset = range.location
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                if index > 0 {
                    let separator = read(CFRange(location: offset, length: 1))
                    if separator != "\n" {
                        guard separator == "",
                              let a = parameterized(kAXLineForIndexParameterizedAttribute, NSNumber(value: offset)) as? Int,
                              let b = parameterized(kAXLineForIndexParameterizedAttribute, NSNumber(value: offset + 1)) as? Int,
                              b == a + 1 else { return raw }
                    }
                    offset += 1
                }
                let size = line.utf16.count
                if size > 0, read(CFRange(location: offset, length: size)) != line { return raw }
                offset += size
            }
            return text
        }
        if exact { return true }
        if text.contains(where: { $0.isNewline }), after != before, after.count == text.utf16.count,
           before.emptyParagraph || before.count == before.length {
            return attribute(field, kAXValueAttribute) as? String == text
        }
        return false
    }

    static func confirms(_ text: String, before: Position, after: Position, changedDuringInput: Bool = false, read: (CFRange) -> String?) -> Bool {
        guard after != before || before.emptyParagraph || changedDuringInput else { return false }
        let length = text.utf16.count
        // 空的网页段落可能有一个占位换行，第一次输入会把它替换掉。
        // Codex 也会把整段占位提示计入字符数。此时输入后整个字段应当恰好等于听写原文。
        if after.count == length, before.emptyParagraph || before.count == before.length {
            return read(CFRange(location: 0, length: length)) == text
        }
        if let count = before.count, let newCount = after.count, newCount != count - before.length + length { return false }
        if let count = after.count, before.location + length > count { return false }
        return read(CFRange(location: before.location, length: length)) == text
    }
}
