import Foundation
import NaturalLanguage

enum SpeechOutput: Equatable {
    case text(String)
    case failed(String)
}

struct DictationSegment {
    let samples: [Float]
    let original: String
}

enum DictationPunctuation {
    private static let openEndings: Set<Substring> = [
        "地", "得", "这", "那", "个", "位", "本", "份", "款", "种", "想", "要", "能", "去", "让",
        "觉得", "认为", "希望", "打算", "准备", "可以", "决定", "需要", "知道", "记得", "听说", "喜欢"
    ]
    private static let connectives: Set<Substring> = [
        "然后", "但是", "所以", "不过", "而且", "另外", "接着", "接下来", "否则", "因此"
    ]

    static func follows(turn: Int, previous: Int, pause: TimeInterval?) -> Bool {
        guard let pause else { return false }
        return turn == previous + 1 && (0...20).contains(pause)
    }

    static func needsComma(after previous: String, before next: String) -> Bool {
        guard let last = previous.last, let first = next.first,
              last.isLetter, first.isLetter, !last.isNumber, !first.isNumber || next.hasPrefix("一会"),
              [last, first].contains(where: { $0.unicodeScalars.first?.properties.isIdeographic == true }) else { return false }

        let clauseBreak: (Character) -> Bool = { $0.isPunctuation || $0.isNewline }
        guard let left = previous.suffix(48).split(whereSeparator: clauseBreak).last,
              let right = next.prefix(48).split(whereSeparator: clauseBreak).first, right.count >= 2 else { return false }
        let context = String(left) + right
        let seam = context.index(context.startIndex, offsetBy: left.count)
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = context
        tagger.setLanguage(.simplifiedChinese, range: context.startIndex..<context.endIndex)
        let (lastTag, lastWord) = tagger.tag(at: context.index(before: seam), unit: .word, scheme: .lexicalClass)
        let (firstTag, firstWord) = tagger.tag(at: seam, unit: .word, scheme: .lexicalClass)
        let tail = context[lastWord], head = context[firstWord]
        let acknowledgement = ["好", "好的", "行", "对", "嗯", "是的", "没错"].contains(left)
        // 松键有时恰好落在一个词、动词的补语或数量短语中间。
        guard firstWord.lowerBound == seam, lastWord.upperBound == seam,
              !["的", "地", "得", "着", "了", "吗", "呢", "吧"].contains(head) else { return false }
        if !acknowledgement,
           openEndings.contains(tail) || [.adverb, .conjunction, .preposition].contains(lastTag)
            || tail.first?.isNumber == true || (tail == "的" && !left.contains("是")) { return false }
        if connectives.contains(head) {
            return left.count >= 2 || acknowledgement
        }
        let likelyObject = lastTag == .verb && (firstTag == .noun || head.hasPrefix("这") || head.hasPrefix("那"))
        guard firstTag != .conjunction, !likelyObject, !(lastTag == .pronoun && firstTag == .verb) else { return false }
        func hasPredicate(_ range: Range<String.Index>) -> Bool {
            var found = false
            tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass) { tag, word in
                if context[word] == "的", word.upperBound < range.upperBound {
                    // “你推荐的耳机”整体仍是宾语，前面的动词属于定语。
                    found = false
                } else if tag == .verb || tag == .adjective || (context[word] == "在" && word.upperBound < range.upperBound) {
                    found = true
                }
                return true
            }
            return found
        }
        return (acknowledgement || left.hasSuffix("的话") || hasPredicate(context.startIndex..<seam))
            && (hasPredicate(seam..<context.endIndex) || right.hasSuffix("呢") || right.hasSuffix("吗"))
    }
}

struct DictationVocabulary {
    static let key = "dictationRetryWords"
    static let firstPassKey = "dictationUseWordsOnFirstPass"
    static let initial = "Mac, macOS, Safari, Chrome, Finder, Codex, GitHub, Xcode, 飞书, 微信"
    let terms: [String]

    init(_ raw: String) {
        var seen: Set<String> = []
        terms = raw.components(separatedBy: CharacterSet(charactersIn: ",，、;；\r\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    var validationError: String? {
        if terms.count > 32 || terms.joined().count > 320 { return "最多 32 个词，共 320 个字符" }
        if terms.joined(separator: "\n").utf8.count > 4096 { return "词语编码过长，请缩短后保存" }
        if terms.contains(where: { $0.rangeOfCharacter(from: .controlCharacters) != nil }) { return "词语中含有控制字符" }
        return nil
    }

    var prompt: String? {
        guard !terms.isEmpty, validationError == nil else { return nil }
        return "Preserve spelling: " + terms.joined(separator: ", ") + "."
    }

    func firstPassTerms(enabled: Bool) -> [String] {
        guard enabled, validationError == nil else { return [] }
        return terms.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    func candidate(_ text: String, original: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.contains(where: { $0.isLetter || $0.isNumber }) else { return original }
        // 纯噪声有时会让模型照读整份提示；单个专名本身仍可能是有效的听写。
        func letters(_ string: String) -> String { string.lowercased().filter { $0.isLetter || $0.isNumber } }
        let output = letters(clean), list = letters(terms.joined())
        if output == "preservespelling" + list || (terms.count > 1 && output == list) { return original }
        return clean
    }
}

struct DictationLevelMeter {
    private var energy: Float = 0
    private var frames = 0
    private(set) var levels = Array(repeating: Float.zero, count: 9)

    mutating func append(_ samples: [Float]) -> Bool {
        var updated = false
        for sample in samples {
            energy += sample * sample
            frames += 1
            if frames == 960 {
                let db = 10 * log10(max(energy / 960, 1e-9))
                levels.removeFirst()
                levels.append(max(0, min(1, (db + 64) / 54)))
                energy = 0
                frames = 0
                updated = true
            }
        }
        return updated
    }
}

/// 录音按键不能等待上一次推理。所有状态都由主线程推进，识别结果按录音顺序提交。
final class DictationPipeline {
    typealias Decode = ([Float], [String], Progress?, @escaping (SpeechOutput) -> Void) -> Void
    private final class Turn {
        let terms: [String]
        let onResult: (SpeechOutput, [DictationSegment]) -> Void
        var recorded: [DictationSegment]?
        var recordedFrames = 0
        init(keepingAudio: Bool, terms: [String], onResult: @escaping (SpeechOutput, [DictationSegment]) -> Void) {
            self.terms = terms
            self.onResult = onResult
            recorded = keepingAudio ? [] : nil
        }
        var samples: [Float] = []
        var confirmed = ""
        var error: String?
        var part = 0
        var nextPreview = 9_600
        var previewCount = 0
        var previewText: String?
        var cancelled = false
        var closing = false
    }
    private struct Part {
        let turn: Turn
        let samples: [Float]
        let last: Bool
    }
    private let decode: Decode
    private var active: Turn?
    private var runningPreview: (turn: Turn, frames: Int, progress: Progress)?
    private var pending: [Part] = []
    private var busy = false
    var isProcessing: Bool { active != nil || busy || !pending.isEmpty }
    private var generation = 0
    private(set) var stablePrefix = ""
    var onPreview: ((String) -> Void)?
    var onResult: ((SpeechOutput) -> Void)?

    init(decode: @escaping Decode) { self.decode = decode }

    func begin(onResult handler: ((SpeechOutput) -> Void)? = nil) {
        let result = handler ?? onResult
        begin(keepingAudio: false) { output, _ in result?(output) }
    }

    func begin(keepingAudio: Bool, terms: [String] = [], completion: @escaping (SpeechOutput, [DictationSegment]) -> Void) {
        precondition(active == nil)
        stablePrefix = ""
        active = Turn(keepingAudio: keepingAudio, terms: terms, onResult: completion)
    }

    func abandonUnopenedTurn() {
        assert(active?.samples.isEmpty == true)
        active = nil
    }

    func append(_ samples: [Float]) {
        guard let turn = active, !samples.isEmpty else { return }
        turn.samples.append(contentsOf: samples)
        // 在最近的低能量音频处切段，保留切点两侧的全部采样。
        while turn.samples.count >= 24 * 16_000 {
            if runningPreview?.turn === turn { runningPreview?.progress.cancel() }
            let cut = Self.quietBoundary(turn.samples)
            pending.append(Part(turn: turn, samples: Array(turn.samples[..<cut]), last: false))
            turn.samples.removeFirst(cut)
            turn.part += 1
            turn.nextPreview = turn.closing ? Int.max : 9_600
            turn.previewText = nil
            turn.previewCount = 0
        }
        pump()
    }

    func finish() {
        guard let turn = active else { return }
        cancelStalePreview(for: turn)
        active = nil
        pending.append(Part(turn: turn, samples: turn.samples, last: true))
        turn.samples = []
        pump()
    }

    func prepareToFinish() {
        guard let turn = active, !turn.closing else { return }
        cancelStalePreview(for: turn)
        turn.closing = true
        turn.nextPreview = turn.samples.count
        pump()
    }

    func cancel() {
        generation += 1
        runningPreview?.progress.cancel()
        active = nil
        pending.removeAll()
    }

    func cancelCurrent() {
        guard let turn = active else { return }
        turn.cancelled = true
        if runningPreview?.turn === turn { runningPreview?.progress.cancel() }
        pending.removeAll { $0.turn === turn }
        active = nil
    }

    private func cancelStalePreview(for turn: Turn) {
        if let preview = runningPreview, preview.turn === turn, preview.frames != turn.samples.count {
            preview.progress.cancel()
        }
    }

    private static func quietBoundary(_ samples: [Float]) -> Int {
        let window = 2_560
        var best = 0, lowest = Float.infinity
        for i in stride(from: 20 * 16_000, through: 24 * 16_000 - window, by: 320) {
            let energy = samples[i ..< i + window].reduce(Float.zero) { $0 + $1 * $1 }
            if energy <= lowest { lowest = energy; best = i + window / 2 }
        }
        return best
    }

    private static func join(_ prefix: String, _ suffix: String) -> String {
        let next = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = prefix.last, let first = next.first else { return prefix + next }
        let space = last.isASCII && first.isASCII && (last.isLetter || last.isNumber || ".?!,:;".contains(last)) && (first.isLetter || first.isNumber)
        return prefix + (space ? " " : "") + next
    }

    // 后续语音可能让末尾的句号变成句间断句，因此只处理展示和写入的整句。
    private static func omittingFinalFullStop(_ text: String) -> String {
        guard text.last == "。" else { return text }
        let body = text.dropLast()
        guard let end = body.lastIndex(where: { !$0.isWhitespace }), body[end] != "。" else { return text }
        return String(body[...end])
    }

    @MainActor static func retry(_ segments: [DictationSegment], vocabulary: DictationVocabulary,
                                 decode: ([Float], String) async -> SpeechOutput) async -> SpeechOutput {
        guard let prompt = vocabulary.prompt, !segments.isEmpty else { return .failed("请先设置听写常用词") }
        var result = ""
        for segment in segments {
            if Task.isCancelled { return .failed("已取消重识别") }
            switch await decode(segment.samples, prompt) {
            case .failed(let message): return .failed(message)
            case .text(let text): result = join(result, vocabulary.candidate(text, original: segment.original))
            }
        }
        return .text(omittingFinalFullStop(result))
    }

    private func pump() {
        guard !busy else { return }
        let epoch = generation
        if !pending.isEmpty {
            let part = pending.removeFirst()
            busy = true
            let finishPart: (SpeechOutput) -> Void = { [weak self] output in
                guard let self else { return }
                self.busy = false
                if self.generation == epoch, !part.turn.cancelled {
                    switch output {
                    case .text(let text):
                        part.turn.confirmed = Self.join(part.turn.confirmed, text)
                        if part.turn.recorded != nil {
                            part.turn.recordedFrames += part.samples.count
                            // 为第二遍识别最多保留五分钟音频，超长听写仍完整提交第一遍结果。
                            if part.turn.recordedFrames > 5 * 60 * 16_000 { part.turn.recorded = nil }
                            else if !text.isEmpty { part.turn.recorded?.append(DictationSegment(samples: part.samples, original: text)) }
                        }
                    case .failed(let error): part.turn.error = error
                    }
                    if part.last {
                        if let error = part.turn.error { part.turn.onResult(.failed(error), []) }
                        else { part.turn.onResult(.text(Self.omittingFinalFullStop(part.turn.confirmed)), part.turn.recorded ?? []) }
                    } else if self.active === part.turn {
                        self.stablePrefix = Self.omittingFinalFullStop(part.turn.confirmed)
                        self.onPreview?(self.stablePrefix)
                    }
                }
                self.pump()
            }
            // 预览也使用整段离线识别。只有最后一帧完全相同时才复用结果。
            if part.last, part.turn.previewCount == part.samples.count, let text = part.turn.previewText {
                finishPart(.text(text))
            } else { recognize(part.samples, terms: part.turn.terms, completion: finishPart) }
        } else if let turn = active, turn.samples.count >= turn.nextPreview {
            let part = turn.part
            let count = turn.samples.count
            if turn.closing, count == 0 || (turn.previewCount == count && turn.previewText != nil) { return }
            // 长句降低重算频率，让已松键的录音优先完成。
            turn.nextPreview = turn.closing ? Int.max : count + min(48_000, max(17_600, count / 2))
            busy = true
            let progress = Progress(parent: nil, userInfo: nil)
            runningPreview = (turn, count, progress)
            recognize(turn.samples, terms: turn.terms, preview: progress) { [weak self, weak turn] output in
                guard let self else { return }
                self.busy = false
                self.runningPreview = nil
                if let turn, !progress.isCancelled, self.generation == epoch, !turn.cancelled, turn.part == part, case .text(let text) = output {
                    let previous = Self.omittingFinalFullStop(Self.join(turn.confirmed, turn.previewText ?? ""))
                    turn.previewCount = count
                    turn.previewText = text
                    if self.active === turn, !turn.closing {
                        let current = Self.omittingFinalFullStop(Self.join(turn.confirmed, text))
                        self.stablePrefix = String(zip(previous, current).prefix(while: { $0 == $1 }).map(\.0))
                        self.onPreview?(current)
                    }
                }
                self.pump()
            }
        }
    }

    private func recognize(_ samples: [Float], terms: [String], preview: Progress? = nil, completion: @escaping (SpeechOutput) -> Void) {
        guard samples.contains(where: { abs($0) > 1 / 32768.0 }) else { completion(.text("")); return }
        decode(samples, terms, preview, completion)
    }
}
