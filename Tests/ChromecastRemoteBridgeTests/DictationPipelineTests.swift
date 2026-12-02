import CoreBluetooth
import XCTest
@testable import ChromecastRemoteBridge

final class DictationPipelineTests: XCTestCase {
    func testEachFinalGoesToTheDestinationCapturedForItsOwnRecording() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var first: [SpeechOutput] = [], second: [SpeechOutput] = []
        pipeline.begin { first.append($0) }
        pipeline.append([0.1]); pipeline.finish()
        pipeline.begin { second.append($0) }
        pipeline.append([0.2]); pipeline.finish()
        callbacks.removeFirst()(.text("甲"))
        callbacks.removeFirst()(.text("乙"))
        XCTAssertEqual(first, [.text("甲")]); XCTAssertEqual(second, [.text("乙")])
    }

    func testBackToBackRemoteStreamsKeepAudioAndSubmitInOrder() {
        let monitor = VoiceButtonMonitor()
        let control = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")
        let audio = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
        var requests: [[Float]] = [], callbacks: [(SpeechOutput) -> Void] = []
        var results: [SpeechOutput] = []
        let pipeline = DictationPipeline { requests.append($0); callbacks.append($3) }
        pipeline.onResult = { results.append($0) }
        monitor.onVoicePressed = {
            pipeline.begin()
            monitor.onAudioSamples = pipeline.append
        }
        monitor.onVoiceReleased = { monitor.stopMicrophone(completion: pipeline.finish) }
        for (stream, packet): (UInt8, UInt8) in [(1, 0x77), (2, 0xFF)] {
            monitor.receive(Data([4, 3, 2, stream]), from: control)
            monitor.receive(Data([packet]), from: audio)
            monitor.receive(Data([0, 2]), from: control)
        }
        XCTAssertEqual(requests.count, 1)
        callbacks.removeFirst()(.text("第一句"))
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].map { $0 * 32768 }, [11, 41])
        XCTAssertEqual(requests[1].map { $0 * 32768 }, [-11, -41])
        callbacks.removeFirst()(.text("第二句"))
        XCTAssertEqual(results, [.text("第一句"), .text("第二句")])
    }

    func testClosedAndCancelledTurnsDiscardLatePreviewsAndResults() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var results: [SpeechOutput] = [], previews: [String] = []
        pipeline.onResult = { results.append($0) }
        pipeline.onPreview = { previews.append($0) }
        pipeline.begin()
        pipeline.append(Array(repeating: 0.1, count: 16_000))
        pipeline.append([0.2])
        pipeline.finish()
        callbacks.removeFirst()(.text("过期预览"))
        pipeline.cancel()
        pipeline.begin()
        pipeline.append([0.2])
        pipeline.finish()
        callbacks.removeFirst()(.text("已取消的句子"))
        callbacks.removeFirst()(.text("新句子"))
        XCTAssertEqual(previews, [])
        XCTAssertEqual(results, [.text("新句子")])
    }

    func testMinuteLongUtterancePreservesEverySampleAndCommitsOnce() {
        var samples = (0..<61 * 16_000).map { Float($0 % 257 + 1) / 512 }
        let pause = 21 * 16_000
        samples.replaceSubrange(pause..<pause + 3_200, with: repeatElement(0, count: 3_200))
        let shortGap = 23 * 16_000
        samples.replaceSubrange(shortGap..<shortGap + 320, with: repeatElement(0, count: 320))
        var requests: [[Float]] = [], callbacks: [(SpeechOutput) -> Void] = []
        var results: [SpeechOutput] = []
        let pipeline = DictationPipeline { requests.append($0); callbacks.append($3) }
        pipeline.onResult = { results.append($0) }
        pipeline.begin()
        pipeline.append(samples)
        XCTAssertTrue(results.isEmpty)
        pipeline.finish()
        var parts = 0
        while !callbacks.isEmpty {
            parts += 1
            callbacks.removeFirst()(.text("段"))
        }
        XCTAssertGreaterThanOrEqual(parts, 3)
        XCTAssertTrue((pause..<pause + 3_200).contains(requests[0].count))
        XCTAssertTrue(requests.joined().elementsEqual(samples))
        XCTAssertEqual(results, [.text(String(repeating: "段", count: parts))])
    }

    func testAFailedSegmentDoesNotSubmitAnIncompleteUtterance() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var results: [SpeechOutput] = []
        pipeline.onResult = { results.append($0) }
        pipeline.begin()
        pipeline.append(Array(repeating: 0.2, count: 24 * 16_000))
        pipeline.finish()
        callbacks.removeFirst()(.failed("识别中断"))
        callbacks.removeFirst()(.text("后半句"))
        XCTAssertEqual(results, [.failed("识别中断")])
    }

    func testSilenceAndAnUnopenedMicrophoneDoNotLoseThePriorTurn() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var results: [SpeechOutput] = []
        pipeline.onResult = { results.append($0) }
        pipeline.begin()
        pipeline.append([0.1])
        pipeline.finish()
        pipeline.begin()
        pipeline.abandonUnopenedTurn()
        pipeline.begin()
        pipeline.append([0, 0, 0])
        pipeline.finish()
        callbacks.removeFirst()(.text("保留"))
        XCTAssertTrue(callbacks.isEmpty)
        XCTAssertEqual(results, [.text("保留"), .text("")])
    }

    func testIdenticalPreviewCanFinishEvenWhenReleasedDuringInference() {
        for releaseFirst in [false, true] {
            var callbacks: [(SpeechOutput) -> Void] = []
            let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
            var results: [SpeechOutput] = []
            pipeline.begin { results.append($0) }
            pipeline.append(Array(repeating: 0.01, count: 9_600))
            if releaseFirst { pipeline.finish() }
            callbacks.removeFirst()(.text("同一段音频"))
            if !releaseFirst { pipeline.finish() }
            XCTAssertTrue(callbacks.isEmpty)
            XCTAssertEqual(results, [.text("同一段音频")])
        }
    }

    func testPreviewAgreementDoesNotFreezeWrongWordsOrDropTheLastFrame() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var result: SpeechOutput?
        pipeline.begin { result = $0 }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        callbacks.removeFirst()(.text("明天出发"))
        XCTAssertEqual(pipeline.stablePrefix, "")
        pipeline.append(Array(repeating: 0.1, count: 17_600))
        callbacks.removeFirst()(.text("明天上午"))
        XCTAssertEqual(pipeline.stablePrefix, "明天")
        pipeline.append([0.0001])
        pipeline.finish()
        callbacks.removeFirst()(.text("明天下午出发。"))
        XCTAssertEqual(result, .text("明天下午出发"))
    }

    func testDictationOmitsOnlyAnOrdinaryTrailingChineseFullStop() {
        let cases = [
            ("我马上到。", "我马上到"), ("我先走了。你慢慢来。", "我先走了。你慢慢来"),
            ("你到了吗？", "你到了吗？"), ("太好了！", "太好了！"), ("好……", "好……"),
            ("好。。。", "好。。。"), ("。", "。"), ("他说「好。」", "他说「好。」"),
            ("请看 notes.md，版本 1.2.3。", "请看 notes.md，版本 1.2.3"),
            ("Meet at 3 p.m.", "Meet at 3 p.m."), ("  好 。\n", "好")
        ]
        for (raw, expected) in cases {
            let pipeline = DictationPipeline { _, _, _, done in done(.text(raw)) }
            var result: SpeechOutput?
            pipeline.begin { result = $0 }
            pipeline.append([0.1])
            pipeline.finish()
            XCTAssertEqual(result, .text(expected), raw)
        }
    }

    func testAdjacentSpokenClausesTakeOneComma() {
        let pairs = [
            ("我现在这样的话", "我其实是分几段在回复"), ("我先去开会", "等会儿给你回电话"),
            ("你先走", "我马上到"), ("我到楼下了", "你下来吧"), ("我刚下班", "路上有点堵"),
            ("资料我看过了", "然后我们一起讨论"), ("好的", "我明天再来"),
            ("我已经出发了", "你呢？"), ("明天下午三点见", "记得带伞！"),
            ("我先打开 App", "然后再试一次"), ("第一件事说完了", "第二件事明天再聊"),
            ("我在楼下", "你下来吧"), ("其实是这样的", "我们可以分两次说"),
            ("我已经到家了", "你推荐的那家店真不错"), ("我先把饭做上", "一会儿你回来就能吃")
        ]
        for (left, right) in pairs {
            XCTAssertTrue(DictationPunctuation.needsComma(after: left, before: right), "\(left) | \(right)")
        }
    }

    func testContinuationKeepsPunctuationWordsAndQuantitiesIntact() {
        let pairs = [
            ("你到了吗？", "我在楼下"), ("真好！", "我马上到"), ("我在楼下，", "你下来吧"),
            ("我在楼下", "，你下来吧"), ("明天见\n", "我先走了"), ("先到这里", "\n下一段再讲"),
            ("明天去北", "京开会"), ("改进语音识", "别效果"), ("我觉得", "你说得对"),
            ("我想", "明天去公园"), ("我们明天一起去", "看下午的电影"), ("帮我打开", "这个文档"),
            ("我买了个", "可以充电的台灯"), ("今天下午", "三点开会"), ("定在十二", "月三日"),
            ("这件事说得挺好", "的"), ("我刚买了", "苹果"), ("更新到 1.", "2.3"), ("https://", "example.com"),
            ("send me", "the file"), ("", "明天出发"), ("我出发了", ""),
            ("我已经买了", "你推荐的那款耳机"), ("我想借一台", "可以投屏的电脑"),
            ("我感觉稍微有一点", "不太方便"), ("我记得", "你说过这件事"),
            ("我在认真研究", "这个功能怎么实现"), ("请打开", "蓝牙设置"), ("你能不能帮我", "拿个快递")
        ]
        for (left, right) in pairs {
            XCTAssertFalse(DictationPunctuation.needsComma(after: left, before: right), "\(left) | \(right)")
        }
    }

    func testContinuationUsesThePauseBetweenRecordingsAndOnlyTheAdjacentTurn() {
        XCTAssertTrue(DictationPunctuation.follows(turn: 9, previous: 8, pause: 0))
        XCTAssertTrue(DictationPunctuation.follows(turn: 9, previous: 8, pause: 20))
        XCTAssertFalse(DictationPunctuation.follows(turn: 9, previous: 8, pause: 21))
        XCTAssertFalse(DictationPunctuation.follows(turn: 9, previous: 7, pause: 1))
        XCTAssertFalse(DictationPunctuation.follows(turn: 9, previous: 8, pause: nil))
        XCTAssertFalse(DictationPunctuation.follows(turn: 9, previous: 8, pause: -1))
    }

    func testPreviewRestoresAFullStopWhenSpeechContinues() {
        var outputs = ["我到了。", "我到了。你在哪？"].makeIterator()
        let pipeline = DictationPipeline { _, _, _, done in done(outputs.next().map(SpeechOutput.text) ?? .failed("unexpected decode")) }
        var previews: [String] = [], final: SpeechOutput?
        pipeline.onPreview = { previews.append($0) }
        pipeline.begin { final = $0 }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        pipeline.append(Array(repeating: 0.1, count: 17_600))
        pipeline.finish()
        XCTAssertEqual(previews, ["我到了", "我到了。你在哪？"])
        XCTAssertEqual(pipeline.stablePrefix, "我到了")
        XCTAssertEqual(final, .text("我到了。你在哪？"))
    }

    @MainActor func testSegmentBoundariesKeepTheirPunctuationThroughRetry() async {
        var outputs = ["我出发了。", "马上到。"].makeIterator()
        let pipeline = DictationPipeline { _, _, _, done in done(outputs.next().map(SpeechOutput.text) ?? .failed("unexpected decode")) }
        var segments: [DictationSegment] = [], previews: [String] = []
        pipeline.onPreview = { previews.append($0) }
        pipeline.begin(keepingAudio: true) { output, parts in
            XCTAssertEqual(output, .text("我出发了。马上到"))
            segments = parts
        }
        pipeline.append(Array(repeating: 0.1, count: 24 * 16_000))
        pipeline.finish()
        XCTAssertEqual(previews, ["我出发了"])
        XCTAssertEqual(segments.map(\.original), ["我出发了。", "马上到。"])
        var retried = ["。", "马上就到。"].makeIterator()
        let result = await DictationPipeline.retry(segments, vocabulary: DictationVocabulary("Mac")) { _, _ in
            retried.next().map(SpeechOutput.text) ?? .failed("unexpected retry")
        }
        XCTAssertEqual(result, .text("我出发了。马上就到"))
    }

    func testReleaseInterruptsOnlyAnOutdatedPreviewAndKeepsTheEntireFinal() {
        var requests: [(Int, Progress?, (SpeechOutput) -> Void)] = []
        var results: [SpeechOutput] = []
        let pipeline = DictationPipeline { audio, _, preview, done in requests.append((audio.count, preview, done)) }
        pipeline.begin { results.append($0) }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        pipeline.prepareToFinish()
        XCTAssertEqual(requests[0].1?.isCancelled, false)
        pipeline.append([0.2])
        pipeline.finish()
        XCTAssertEqual(requests[0].1?.isCancelled, true)
        requests[0].2(.text("旧预览"))
        XCTAssertEqual(requests[1].0, 9_601)
        XCTAssertNil(requests[1].1)
        pipeline.begin()
        pipeline.cancelCurrent()
        requests[1].2(.text("包含尾音"))
        XCTAssertEqual(results, [.text("包含尾音")])
    }

    func testNextTurnDoesNotCancelAnIdenticalPreviewAwaitingDelivery() {
        var requests: [(Progress?, (SpeechOutput) -> Void)] = []
        let pipeline = DictationPipeline { _, _, preview, done in requests.append((preview, done)) }
        var result: SpeechOutput?
        pipeline.begin { result = $0 }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        pipeline.finish()
        pipeline.begin()
        pipeline.cancelCurrent()
        XCTAssertEqual(requests[0].0?.isCancelled, false)
        requests[0].1(.text("完整句"))
        XCTAssertEqual(result, .text("完整句"))
        XCTAssertEqual(requests.count, 1)
    }

    func testReleaseStartsTheLatestAudioWhileWaitingForTheRemoteToClose() {
        var requests: [(Int, Progress?, (SpeechOutput) -> Void)] = []
        let pipeline = DictationPipeline { audio, _, preview, done in requests.append((audio.count, preview, done)) }
        var result: SpeechOutput?
        pipeline.begin { result = $0 }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        pipeline.append([0.3])
        pipeline.prepareToFinish()
        XCTAssertEqual(requests[0].1?.isCancelled, true)
        requests[0].2(.failed("已取消"))
        XCTAssertEqual(requests[1].0, 9_601)
        pipeline.finish()
        XCTAssertEqual(requests[1].1?.isCancelled, false)
        requests[1].2(.text("整句"))
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(result, .text("整句"))
    }

    func testCancellingRecordingKeepsEarlierSubmittedTurn() {
        var callbacks: [(SpeechOutput) -> Void] = []
        let pipeline = DictationPipeline { _, _, _, done in callbacks.append(done) }
        var results: [SpeechOutput] = []
        pipeline.onResult = { results.append($0) }
        pipeline.begin(); pipeline.append([0.1]); pipeline.finish()
        pipeline.begin(); pipeline.append(Array(repeating: 0.1, count: 24 * 16_000)); pipeline.cancelCurrent()
        pipeline.begin(); pipeline.append([0.2]); pipeline.finish()
        callbacks.removeFirst()(.text("第一句"))
        callbacks.removeFirst()(.text("第三句"))
        XCTAssertTrue(callbacks.isEmpty)
        XCTAssertEqual(results, [.text("第一句"), .text("第三句")])
    }

    func testReleaseOverlapsTransportDrainAndAlwaysIncludesAnyLateAudio() {
        for late in [false, true] {
            var requests: [[Float]] = [], callbacks: [(SpeechOutput) -> Void] = []
            let pipeline = DictationPipeline { requests.append($0); callbacks.append($3) }
            var result: SpeechOutput?
            pipeline.begin { result = $0 }
            pipeline.append([0.2])
            pipeline.prepareToFinish()
            if late { pipeline.append([0.001]) }
            callbacks.removeFirst()(.text("候选"))
            XCTAssertNil(result)
            pipeline.finish()
            if late { callbacks.removeFirst()(.text("完整")) }
            XCTAssertEqual(requests, late ? [[0.2], [0.2, 0.001]] : [[0.2]])
            XCTAssertEqual(result, .text(late ? "完整" : "候选"))
        }
    }

    func testMeterFollowsQuietSpeechAndReturnsToSilence() {
        var meter = DictationLevelMeter()
        XCTAssertFalse(meter.append(Array(repeating: 0, count: 959)))
        XCTAssertTrue(meter.append([0]))
        XCTAssertEqual(meter.levels.last, 0)
        _ = meter.append(Array(repeating: 0.002, count: 960))
        let quiet = meter.levels.last!
        _ = meter.append(Array(repeating: 0.2, count: 960))
        XCTAssertGreaterThan(quiet, 0)
        XCTAssertGreaterThan(meter.levels.last!, quiet)
        _ = meter.append(Array(repeating: 0, count: 9 * 960))
        XCTAssertEqual(meter.levels, Array(repeating: 0, count: 9))
    }

    func testVocabularyAcceptsNamesWithSpacesAndRejectsAnUnusablePrompt() {
        let words = DictationVocabulary(" Safari，飞书、safari\nVisual Studio Code； GitHub ")
        XCTAssertEqual(words.terms, ["Safari", "飞书", "Visual Studio Code", "GitHub"])
        XCTAssertEqual(words.prompt, "Preserve spelling: Safari, 飞书, Visual Studio Code, GitHub.")
        XCTAssertNil(DictationVocabulary("，\n ").prompt)
        XCTAssertNil(DictationVocabulary(String(repeating: "字", count: 321)).prompt)
        XCTAssertNil(DictationVocabulary("foo\0bar").prompt)
    }

    func testFirstPassOnlyUsesEnabledValidVocabulary() {
        let words = DictationVocabulary("Safari，飞书、safari\nVisual Studio Code；…")
        XCTAssertEqual(words.firstPassTerms(enabled: false), [])
        XCTAssertEqual(words.firstPassTerms(enabled: true), ["Safari", "飞书", "Visual Studio Code"])
        XCTAssertEqual(DictationVocabulary("，").firstPassTerms(enabled: true), [])
        XCTAssertEqual(DictationVocabulary("bad\0term").firstPassTerms(enabled: true), [])
        XCTAssertNotNil(DictationVocabulary("a" + String(repeating: "\u{301}", count: 2100)).validationError)
    }

    func testPreviewAndQueuedFinalUseTheVocabularyFromTheirOwnTurn() {
        var requests: [[String]] = [], callbacks: [(SpeechOutput) -> Void] = []
        var delivered: [SpeechOutput] = []
        let pipeline = DictationPipeline { _, terms, _, done in requests.append(terms); callbacks.append(done) }
        pipeline.begin(keepingAudio: false, terms: ["Safari"]) { output, _ in delivered.append(output) }
        pipeline.append(Array(repeating: 0.1, count: 9_600))
        pipeline.append([0.2])
        pipeline.finish()
        pipeline.begin(keepingAudio: false, terms: ["GitLab"]) { output, _ in delivered.append(output) }
        pipeline.append([0.3])
        pipeline.finish()
        XCTAssertEqual(requests, [["Safari"]])
        callbacks.removeFirst()(.text("预览"))
        callbacks.removeFirst()(.text("上一句"))
        callbacks.removeFirst()(.text("下一句"))
        XCTAssertEqual(requests, [["Safari"], ["Safari"], ["GitLab"]])
        XCTAssertEqual(delivered, [.text("上一句"), .text("下一句")])
    }

    func testOnlySpeechBearingFinalAudioIsAvailableForRetry() {
        let pipeline = DictationPipeline { samples, _, _, done in done(.text(samples.count > 16_000 ? "长句" : "句尾")) }
        var captured: [DictationSegment] = []
        pipeline.begin(keepingAudio: true) { text, parts in
            XCTAssertEqual(text, .text("长句句尾"))
            captured = parts
        }
        let audio = Array(repeating: Float(0.1), count: 24 * 16_000)
        pipeline.append(audio)
        pipeline.prepareToFinish()
        pipeline.append([-0.9])
        pipeline.finish()
        XCTAssertEqual(captured.map(\.original), ["长句", "句尾"])
        XCTAssertTrue(captured.flatMap(\.samples).elementsEqual(audio + [-0.9]))
        pipeline.begin(keepingAudio: true) { text, parts in
            XCTAssertEqual(text, .text(""))
            XCTAssertTrue(parts.isEmpty)
        }
        pipeline.append([0, 0])
        pipeline.finish()
    }

    func testOverlongOrFailedTurnDoesNotExposePartialAudioForRetry() {
        let pipeline = DictationPipeline { _, _, _, done in done(.text("句子")) }
        var delivered = false
        pipeline.begin(keepingAudio: true) { output, parts in
            guard case .text(let text) = output else { return XCTFail() }
            XCTAssertFalse(text.isEmpty)
            XCTAssertTrue(parts.isEmpty)
            delivered = true
        }
        let block = Array(repeating: Float(0.1), count: 16_000)
        for _ in 0...300 { pipeline.append(block) }
        pipeline.finish()
        XCTAssertTrue(delivered)

        let failing = DictationPipeline { samples, _, _, done in done(samples.count > 16_000 ? .text("第一段") : .failed("失败")) }
        failing.begin(keepingAudio: true) { output, parts in
            XCTAssertEqual(output, .failed("失败"))
            XCTAssertTrue(parts.isEmpty)
        }
        failing.append(Array(repeating: 0.1, count: 24 * 16_000))
        failing.finish()
    }

    @MainActor func testRetryPreservesSegmentOrderIgnoresPromptEchoAndKeepsLegitimateSingleTerm() async {
        let words = DictationVocabulary("Safari, Mac")
        let segments = ["原甲", "原乙", "沙发"].enumerated().map { DictationSegment(samples: [Float($0.offset)], original: $0.element) }
        let result = await DictationPipeline.retry(segments, vocabulary: words) { audio, prompt in
            XCTAssertEqual(prompt, words.prompt)
            return .text(["Safari，Mac。", "。", "Safari"][Int(audio[0])])
        }
        XCTAssertEqual(result, .text("原甲原乙Safari"))
        XCTAssertEqual(DictationVocabulary("Safari").candidate("Safari", original: "沙发"), "Safari")
        XCTAssertEqual(words.candidate("Preserve spelling: Safari, Mac.", original: "甲"), "甲")
    }

    @MainActor func testRetryReportsFailureAfterEarlierValidSegment() async {
        let parts = [DictationSegment(samples: [0.1], original: "甲"), DictationSegment(samples: [0.2], original: "乙")]
        let result = await DictationPipeline.retry(parts, vocabulary: DictationVocabulary("Mac")) { samples, _ in
            samples == [0.1] ? .text("Mac") : .failed("本机引擎不可用")
        }
        XCTAssertEqual(result, .failed("本机引擎不可用"))
    }
}
