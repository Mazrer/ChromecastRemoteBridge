import AppKit
import ApplicationServices

struct DictationTarget {
    let pid: pid_t
    private let field: AXUIElement

    static func capture() -> Self? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var field = editableField(in: app, pid: pid)
        if field == nil {
            // Chromium 可能在辅助功能客户端首次请求时才创建编辑器节点。
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            field = editableField(in: app, pid: pid)
        }
        if field == nil, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.openai.codex" {
            field = focusEmptyComposer(in: app, pid: pid)
        }
        guard let field else { return nil }
        AXUIElementSetMessagingTimeout(field, 0.3)
        return Self(pid: pid, field: field)
    }

    private static func focusEmptyComposer(in app: AXUIElement, pid: pid_t) -> AXUIElement? {
        guard let ref = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let page = ref as! AXUIElement
        guard attribute(page, kAXRoleAttribute) as? String == "AXWebArea" else { return nil }
        // Codex 有时把焦点留在页面本身。只接管当前页面唯一可见且明确为空的编辑器。
        let query = ["AXSearchKey": "AXTextFieldSearchKey", "AXResultsLimit": 2, "AXVisibleOnly": true] as CFDictionary
        var answer: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString, query, &answer) == .success,
              let fields = answer as? [AXUIElement], fields.count == 1, let field = fields.first,
              attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              attribute(field, kAXEnabledAttribute) as? Bool != false,
              let position = position(in: field), isEmptyWebEditor(field, at: position),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focus = attribute(app, kAXFocusedUIElementAttribute), CFEqual(focus, page),
              AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return nil }
        return field
    }

    func focusedField() -> AXUIElement? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = Self.editableField(in: AXUIElementCreateApplication(pid), pid: pid),
              CFEqual(field, current) else { return nil }
        return field
    }

    private static func editableField(in app: AXUIElement, pid: pid_t) -> AXUIElement? {
        for source in [app, AXUIElementCreateSystemWide()] {
            guard let ref = attribute(source, kAXFocusedUIElementAttribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
            let element = ref as! AXUIElement
            if !CFEqual(source, app) {
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { continue }
            }
            guard attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                  attribute(element, kAXEnabledAttribute) as? Bool != false else { return nil }
            let role = attribute(element, kAXRoleAttribute) as? String
            let editable = attribute(element, kAXIsEditableAttribute) as? Bool
            if editable != false, editable == true || [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return element }
        }
        return nil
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

    func insertion(of text: String, from before: Position, in field: AXUIElement) -> Insertion? {
        guard let after = Self.position(in: field), after.length == 0 else { return nil }
        let length = text.utf16.count
        let start = (before.emptyParagraph || before.count == before.length) && after.count == length ? 0 : before.location
        guard after.location == start + length else { return nil }
        let insertion = Insertion(target: self, original: text, location: start, after: after)
        return insertion.canReplace ? insertion : nil
    }

    static func isEmptyWebEditor(_ field: AXUIElement, at position: Position) -> Bool {
        guard position.length == 0,
              let classes = attribute(field, kAXDOMClassListAttribute) as? [String],
              classes.contains("ProseMirror"),
              let children = attribute(field, kAXChildrenAttribute) as? [AXUIElement], children.count == 1,
              let paragraph = attribute(children[0], kAXDOMClassListAttribute) as? [String] else { return false }
        // 网页占位提示也会被计入字符数。只有编辑器明确标记为空时才能整段写入。
        return paragraph.contains("is-editor-empty") ||
            (paragraph.contains("placeholder") && paragraph.contains("before:composer-placeholder"))
    }

    static func position(in field: AXUIElement, checkPlaceholder: Bool = false) -> Position? {
        guard let value = attribute(field, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        var position = Position(location: range.location, length: range.length, count: attribute(field, kAXNumberOfCharactersAttribute) as? Int)
        if checkPlaceholder, position.count == 1, range.length == 0, range.location == 1 {
            // Chromium 的范围有时忽略占位符，此时字段中最多只有这一个字符。
            position.emptyParagraph = attribute(field, kAXValueAttribute) as? String == "\n"
        }
        if checkPlaceholder, !position.emptyParagraph {
            position.emptyParagraph = isEmptyWebEditor(field, at: position)
        }
        return position
    }

    static func containsInsertedText(_ text: String, in field: AXUIElement, from before: Position, changedDuringInput: Bool) -> Bool {
        guard let after = position(in: field) else { return false }
        if before.emptyParagraph, isEmptyWebEditor(field, at: after) { return false }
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
