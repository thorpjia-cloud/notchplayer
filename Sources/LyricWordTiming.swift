import Foundation

enum LyricWordTiming {
    // Normalize only for correspondence. The displayed text keeps its original punctuation.
    static func matchText(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0) }
            .map(String.init).joined().lowercased()
    }

    private struct Fields {
        var text: String?
        var start: Int?
        var end: Int?

        mutating func read(_ field: Substring) {
            guard let colon = field.firstIndex(of: ":") else { return }
            let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch field[..<colon] {
            case "text": text = LyricWordTiming.scalar(value)
            case "start_ms": start = Int(value)
            case "end_ms": end = Int(value)
            default: break
            }
        }

        var word: LyricCue.Word? {
            guard let text, let start, start >= 0 else { return nil }
            return .init(text: text, time: Double(start) / 1000)
        }
    }

    // Read the block sequence emitted by LRCLIB. Unsupported YAML constructs leave
    // the affected text field unset so the caller can use the corresponding LRC.
    static func lyricsfile(_ document: String, duration: TimeInterval) -> [LyricCue] {
        var result: [LyricCue] = []
        var inLines = false
        var lineIndent: Int?
        var wordIndent: Int?
        var inWords = false
        var line = Fields()
        var word = Fields()
        var words: [LyricCue.Word] = []
        var wordStarted = false
        var invalidWord = false

        func finishWord() {
            guard wordStarted else { return }
            if let timed = word.word { words.append(timed) }
            else { invalidWord = true }
            word = Fields()
            wordStarted = false
        }

        func finishLine() {
            finishWord()
            if let text = line.text, let start = line.start, start >= 0 {
                let end = line.end.map { Double($0) / 1000 }
                result.append(cue(time: Double(start) / 1000, text: text,
                                  words: invalidWord ? [] : words, end: end))
            }
            line = Fields()
            words = []
            wordIndent = nil
            inWords = false
            invalidWord = false
        }

        for raw in document.split(whereSeparator: \.isNewline) {
            let indent = raw.prefix { $0 == " " }.count
            let content = raw.dropFirst(indent)
            if !inLines {
                if indent == 0, content == "lines:" { inLines = true }
                continue
            }
            if content.hasPrefix("#") { continue }
            if indent == 0, !content.hasPrefix("- ") { break }
            if content.hasPrefix("- ") {
                if lineIndent == nil { lineIndent = indent }
                if indent == lineIndent {
                    finishLine()
                    line.read(content.dropFirst(2))
                } else if inWords, let lineIndent, indent > lineIndent {
                    if wordIndent == nil { wordIndent = indent }
                    guard indent == wordIndent else { invalidWord = true; continue }
                    finishWord()
                    wordStarted = true
                    word.read(content.dropFirst(2))
                }
            } else if let lineIndent, indent == lineIndent + 2 {
                finishWord()
                inWords = content == "words:"
                if !inWords { line.read(content) }
            } else if let wordIndent, indent == wordIndent + 2, inWords {
                word.read(content)
            }
        }
        finishLine()
        return checkedSequence(result, duration: duration)
    }

    private static let yrcLine = try! NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#)
    private static let yrcWord = try! NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)"#)

    static func yrc(_ document: String, duration: TimeInterval) -> [LyricCue] {
        let result: [LyricCue] = document.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw)
            let source = line as NSString
            let range = NSRange(location: 0, length: source.length)
            guard let header = yrcLine.firstMatch(in: line, range: range),
                  let start = Double(source.substring(with: header.range(at: 1))),
                  let span = Double(source.substring(with: header.range(at: 2))) else { return nil }
            let headerEnd = NSMaxRange(header.range)
            let tokens = yrcWord.matches(in: line, range: NSRange(location: headerEnd, length: range.length - headerEnd))
            guard tokens.first?.range.location == headerEnd else { return nil }
            let words = tokens.enumerated().compactMap { index, token -> LyricCue.Word? in
                guard let time = Double(source.substring(with: token.range(at: 1))) else { return nil }
                let end = index + 1 < tokens.count ? tokens[index + 1].range.location : range.length
                let content = NSRange(location: NSMaxRange(token.range), length: end - NSMaxRange(token.range))
                return .init(text: source.substring(with: content), time: time / 1000)
            }
            let text = words.map(\.text).joined()
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return cue(time: start / 1000, text: text, words: words, end: (start + span) / 1000)
        }
        return checkedSequence(result, duration: duration)
    }

    static func overlay(_ timed: [LyricCue], on plain: [LyricCue]) -> [LyricCue] {
        guard !timed.isEmpty else { return plain }
        guard !plain.isEmpty else { return timed }
        let wordLines = Dictionary(grouping: timed.filter { !$0.words.isEmpty }, by: { matchText($0.text) })
        let result = plain.map { cue in
            let candidates = wordLines[matchText(cue.text), default: []].filter { abs($0.time - cue.time) <= 1.5 }
            return candidates.count == 1 ? candidates[0] : cue
        }
        return zip(result, result.dropFirst()).allSatisfy { $0.time < $1.time } ? result : plain
    }

    static func fragmentStarts(for cue: LyricCue, phrases: [LyricPhrase], before limit: TimeInterval) -> [TimeInterval]? {
        guard !cue.words.isEmpty, let first = cue.words.first, first.time < limit else { return nil }
        let parts = phrases.map { matchText($0.text).count }
        let words = cue.words.map { matchText($0.text).count }
        guard parts.allSatisfy({ $0 > 0 }), parts.reduce(0, +) == words.reduce(0, +) else { return nil }
        var starts: [TimeInterval] = []
        var offset = 0
        var wordStart = 0
        var index = 0
        for part in parts {
            while index < words.count, wordStart + words[index] <= offset {
                wordStart += words[index]
                index += 1
            }
            guard index < words.count,
                  cue.words[index].time < limit,
                  starts.last.map({ $0 < cue.words[index].time }) ?? true else { return nil }
            starts.append(cue.words[index].time)
            offset += part
        }
        return starts
    }

    private static func cue(time: TimeInterval, text: String, words: [LyricCue.Word], end: TimeInterval?) -> LyricCue {
        let ordered = zip(words, words.dropFirst()).allSatisfy { $0.time <= $1.time }
        let wordText = matchText(words.map(\.text).joined())
        let validEnd = end.flatMap { $0 > time && $0 >= (words.last?.time ?? time) ? $0 : nil }
        let fitsLine = ordered && !wordText.isEmpty && wordText == matchText(text)
            && words.first.map { $0.time >= time } == true
            && (end == nil || validEnd != nil)
        return LyricCue(time: time, text: text.trimmingCharacters(in: .whitespaces),
                        words: fitsLine ? words : [], end: fitsLine ? validEnd : nil)
    }

    private static func checkedSequence(_ cues: [LyricCue], duration: TimeInterval) -> [LyricCue] {
        guard cues.filter({ !$0.text.isEmpty }).count >= 2,
              zip(cues, cues.dropFirst()).allSatisfy({ $0.time < $1.time }),
              duration <= 0 || (cues.last?.time ?? 0) <= duration + 2 else { return [] }
        return cues
    }

    private static func scalar(_ value: String) -> String? {
        if value.hasPrefix("'") {
            guard value.count >= 2, value.hasSuffix("'") else { return nil }
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if value.hasPrefix("\"") { return try? JSONDecoder().decode(String.self, from: Data(value.utf8)) }
        if let first = value.first, "[{|>&*!]}".contains(first) { return nil }
        return value
    }
}
