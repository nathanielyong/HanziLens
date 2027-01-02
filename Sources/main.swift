import Cocoa
import AVFoundation
import Vision
import ScreenCaptureKit
import Carbon.HIToolbox

// ===== Config =====
// Toggle shortcut: ⌥D. Change keyCode/modifiers here.
let hotKeyCode = UInt32(kVK_ANSI_D)
let hotKeyMods = UInt32(optionKey)
let hotKeyLabel = "⌥D"
// Global shortcuts are left-hand reachable.
// Live subtitle mode: ⌥S toggles, ⌥⇧S re-picks the subtitle area. While a word is pinned in live mode the
// overlay borrows keyboard focus, so the same plain keys as scan mode work; unpinning hands focus back.
let liveKeyCode = UInt32(kVK_ANSI_S), liveKeyMods = UInt32(optionKey), liveKeyLabel = "⌥S"
let liveFPS: Int32 = 6
// Shift lookup mode (Yomitan-style): ⌥X toggles; then Shift looks up the word under the mouse.
let lookupKeyCode = UInt32(kVK_ANSI_X), lookupKeyMods = UInt32(optionKey), lookupKeyLabel = "⌥X"
// Switch between Chinese and Japanese: ⌥A.
let langKeyCode = UInt32(kVK_ANSI_A), langKeyMods = UInt32(optionKey), langKeyLabel = "⌥A"
let ankiDeck = "Mandarin: HanziLens"
let ankiModel = "HanziLens"

// ===== Dictionary (CC-CEDICT) =====
/// A dictionary entry. Chinese: simp/trad/pinyin. Japanese: simp = headword, trad = other spellings,
/// pinyin = kana reading, labels = part-of-speech line per sense ("" = same as the previous sense).
struct Entry {
    let trad: String; let simp: String; let pinyin: String; let defs: [String]
    var labels: [String] = []; var kinds: Set<String> = []; var prio = 0; var pitch = ""
    var rank = Int.max   // Japanese: frequency rank (JPDB), lower = more common
}

/// A dictionary word at some position: `len` characters on screen, its dictionary form `base`, and for an
/// inflected Japanese word, how it was inflected (`note`, e.g. "食べる ← negative ← past").
struct Match { let len: Int; let entries: [Entry]; let base: String; let note: String }

class CEDict {
    var lang: Lang { .zh }
    var loaded = false

    /// Longest-first dictionary words starting at `i`.
    func matches(_ chars: [Character], _ i: Int) -> [Match] {
        guard i < chars.count, isCJK(chars[i]) else { return [] }
        var out: [Match] = []
        for L in stride(from: min(maxLen, chars.count - i), through: 1, by: -1) {
            let w = String(chars[i..<i + L])
            if let e = map[w] { out.append(Match(len: L, entries: e, base: w, note: "")) }
        }
        return out
    }

    /// Reading + short meaning of one character, for the character breakdown.
    func charInfo(_ c: Character) -> (reading: String, meaning: String)? {
        guard let e = map[String(c)]?.first else { return nil }
        return (e.pinyin, e.defs.prefix(3).joined(separator: "; "))
    }

    /// Reading label shown above a word in the overlay.
    func surfaceReading(_ surface: String, _ m: Match) -> String { m.entries.first?.pinyin ?? "" }

    var map: [String: [Entry]] = [:]
    var maxLen = 1
    var examples: [(zh: String, en: String)] = []   // Tatoeba sentence pairs
    var exampleIndex: [Character: [Int32]] = [:]     // char -> indices of examples containing it
    private var exampleCache: [String: (zh: String, en: String)?] = [:]
    private let cacheLock = NSLock()

    /// A natural-length example sentence (~11 chars) where `word` stands alone as a word (not inside a longer
    /// word, e.g. 打 in 打算) and that's written in the same script (simplified/traditional) as `word`.
    func example(for word: String) -> (zh: String, en: String)? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let c = exampleCache[word] { return c }
        let wantTrad = isTraditional(word)
        var cands: [(score: Int, ex: (zh: String, en: String))] = []
        let pool = word.compactMap { exampleIndex[$0] }.min { $0.count < $1.count } ?? []
        for idx in pool {
            let ex = examples[Int(idx)]
            guard ex.zh.contains(word) else { continue }
            let n = ex.zh.count
            guard n >= word.count + 3 else { continue }
            cands.append((abs(n - 11), ex))
        }
        cands.sort { $0.score < $1.score }
        var best: (zh: String, en: String)? = cands.first?.ex, bestScore = Int.max
        for c in cands.prefix(300) {
            var score = c.score
            if !segment(c.ex.zh).contains(word) { score += 20 }
            if isTraditional(c.ex.zh) != wantTrad { score += 10 }
            if score < bestScore { best = c.ex; bestScore = score; if score == c.score && score <= 1 { break } }
        }
        exampleCache[word] = best
        return best
    }

    /// True if the text contains characters that only occur in traditional writing.
    func isTraditional(_ s: String) -> Bool {
        s.contains { c in map[String(c)]?.first.map { $0.trad == String(c) && $0.simp != $0.trad } ?? false }
    }

    /// Longest-match segmentation into dictionary words.
    func segment(_ s: String) -> [String] {
        let chars = Array(s)
        var out: [String] = [], i = 0
        while i < chars.count {
            var L = 1
            if isCJK(chars[i]) {
                for l in stride(from: min(maxLen, chars.count - i), through: 1, by: -1) where map[String(chars[i..<i + l])] != nil { L = l; break }
            }
            out.append(String(chars[i..<i + L])); i += L
        }
        return out
    }

    func load(path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) else { NSLog("dict missing: \(path)"); return }
        var m: [String: [Entry]] = [:]
        m.reserveCapacity(130_000)
        text.enumerateLines { line, _ in
            if line.hasPrefix("#") { return }
            guard let sp1 = line.firstIndex(of: " ") else { return }
            let rest = line[line.index(after: sp1)...]
            guard let sp2 = rest.firstIndex(of: " "),
                  let lb = rest.firstIndex(of: "["), let rb = rest.firstIndex(of: "]") else { return }
            let trad = String(line[..<sp1])
            let simp = String(rest[..<sp2])
            let py = String(rest[rest.index(after: lb)..<rb])
            let defs = rest[rest.index(after: rb)...].split(separator: "/")
                .map { prettyRefs($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
            let e = Entry(trad: trad, simp: simp, pinyin: prettyPinyin(py), defs: defs)
            m[trad, default: []].append(e)
            if simp != trad { m[simp, default: []].append(e) }
        }
        // Rank readings: single characters by real-world reading frequency (Unihan kHanyuPinlu),
        // then common readings before proper nouns (surnames etc.), then CEDICT order.
        var freq: [Character: [String: Int]] = [:]
        let rp = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("readings.txt")
        if let rt = try? String(contentsOfFile: rp, encoding: .utf8) {
            rt.enumerateLines { line, _ in
                let parts = line.split(separator: "\t")
                guard parts.count == 2, let c = parts[0].first else { return }
                var d: [String: Int] = [:]
                for r in parts[1].split(separator: " ") {
                    let kv = r.split(separator: ":")
                    if kv.count == 2 { d[String(kv[0])] = Int(kv[1]) ?? 0 }
                }
                freq[c] = d
            }
        }
        for (k, v) in m where v.count > 1 {
            let f = k.count == 1 ? freq[k.first!] : nil
            func score(_ e: Entry) -> Int { f?[e.pinyin.lowercased()] ?? -1 }
            func proper(_ e: Entry) -> Bool { e.pinyin.first?.isUppercase ?? false }
            m[k] = v.enumerated().sorted { a, b in
                let (sa, sb) = (score(a.element), score(b.element))
                if sa != sb { return sa > sb }
                if proper(a.element) != proper(b.element) { return !proper(a.element) }
                return a.offset < b.offset
            }.map { $0.element }
        }
        map = m
        maxLen = min(m.keys.map { $0.count }.max() ?? 1, 10)
        defer { loaded = true }
        let ep = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("examples.tsv")
        if let et = try? String(contentsOfFile: ep, encoding: .utf8) {
            var ex: [(zh: String, en: String)] = []
            et.enumerateLines { line, _ in
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2 { ex.append((String(parts[0]), String(parts[1]))) }
            }
            examples = ex
            var index: [Character: [Int32]] = [:]
            for (i, e) in ex.enumerated() { for c in Set(e.zh) where isCJK(c) { index[c, default: []].append(Int32(i)) } }
            exampleIndex = index
        }
    }
}

// CEDICT cross-refs: "打傘|打伞[da3 san3]" -> "打伞 (dǎ sǎn)", "打[da3]" -> "打 (dǎ)"
let refRegex = try! NSRegularExpression(pattern: "(?:[^\\s|\\[,;:\"(（]+\\|)?([^\\s|\\[,;:\"(（]+)\\[([^\\]]+)\\]")
func prettyRefs(_ d: String) -> String {
    guard d.contains("[") else { return d }
    let ns = d as NSString
    var out = "", last = 0
    for m in refRegex.matches(in: d, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        out += ns.substring(with: m.range(at: 1)) + " (" + prettyPinyin(ns.substring(with: m.range(at: 2))) + ")"
        last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)
    // bare pinyin, e.g. "Taiwan pr. [da3]" -> "Taiwan pr. [dǎ]"
    let o = out as NSString
    var res = "", l2 = 0
    for m in bareRegex.matches(in: out, range: NSRange(location: 0, length: o.length)) {
        res += o.substring(with: NSRange(location: l2, length: m.range.location - l2))
        res += "[" + prettyPinyin(o.substring(with: m.range(at: 1))) + "]"
        l2 = m.range.location + m.range.length
    }
    return res + o.substring(from: l2)
}
let bareRegex = try! NSRegularExpression(pattern: "\\[([A-Za-z:]+[1-5](?: [A-Za-z:]+[1-5])*)\\]")

func prettyPinyin(_ s: String) -> String {
    s.split(separator: " ").map { toneMark(String($0)) }.joined(separator: " ")
}

func toneMark(_ syl: String) -> String {
    var chars = Array(syl.replacingOccurrences(of: "u:", with: "ü").replacingOccurrences(of: "U:", with: "Ü"))
    guard let last = chars.last, let tone = last.wholeNumberValue, (1...5).contains(tone) else { return String(chars) }
    chars.removeLast()
    if tone == 5 { return String(chars) }
    let marks: [Character: String] = ["a": "āáǎà", "e": "ēéěè", "i": "īíǐì", "o": "ōóǒò", "u": "ūúǔù", "ü": "ǖǘǚǜ",
                                      "A": "ĀÁǍÀ", "E": "ĒÉĚÈ", "O": "ŌÓǑÒ"]
    let lower = chars.map { Character($0.lowercased()) }
    var idx: Int? = lower.firstIndex(of: "a") ?? lower.firstIndex(of: "e")
    if idx == nil, let o = lower.firstIndex(of: "o"), o + 1 < lower.count, lower[o + 1] == "u" { idx = o }
    if idx == nil { idx = lower.lastIndex(where: { "aeiouü".contains($0) }) }
    if let i = idx, let set = marks[chars[i]] { chars[i] = Array(set)[tone - 1] }
    return String(chars)
}

/// CJK ideographs plus CJK/fullwidth punctuation: these join without spaces.
func joinsTight(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value else { return false }
    return isCJK(c) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
}

func isCJK(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value else { return false }
    return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) ||
           (0x20000...0x2EBEF).contains(v) || (0xF900...0xFAFF).contains(v)
}

// ===== OCR + segmentation =====
struct WordHit {
    let text: String; let rect: CGRect; let entries: [Entry]; let sentence: String  // rect normalized, bottom-left origin
    var base = ""      // dictionary form (Japanese: 食べた → 食べる)
    var note = ""      // how it was inflected, e.g. "食べる ← past"
    var reading = ""   // label above the word: pinyin, or the kana reading of the text as written
    var shorter: [Match] = []  // lookup mode: shorter words starting at the same char, longest first

    /// Word n of the popup: 1 = this word, 2... = the shorter ones (same sentence, highlight narrowed).
    func word(_ n: Int) -> WordHit? {
        if n == 1 { return self }
        guard n >= 2, n - 2 < shorter.count else { return nil }
        let m = shorter[n - 2]
        let w = String(text.prefix(m.len)), rest = String(text.dropFirst(m.len))
        let s = sentence.replacingOccurrences(of: "<b>\(text)</b>", with: "<b>\(w)</b>\(rest)")
        var h = WordHit(text: w, rect: rect, entries: m.entries, sentence: s)
        h.base = m.base; h.note = m.note
        return h
    }
    var shorterTexts: [String] { shorter.map { String(text.prefix($0.len)) } }
    /// The form that goes on cards and dictionary links.
    /// Chinese: the word as written. Japanese: the dictionary form (食べた → 食べる; たべる → 食べる).
    var headword: String {
        if base.isEmpty { return text }
        if base != text || text.allSatisfy(isKana) { return entries.first?.simp ?? base }
        return text
    }
}

func recognize(_ image: CGImage, dict: CEDict) throws -> [WordHit] {
    try recognize(handler: VNImageRequestHandler(cgImage: image), dict: dict,
                  aspect: CGFloat(image.width) / CGFloat(max(image.height, 1)))
}

/// The context around a word for "Seen in": the whole sentence if it's short (≤ 20 characters for Chinese,
/// 28 for Japanese), otherwise the clause with the word plus as many neighbouring clauses as fit, nearest and
/// shortest first. At least 6 characters of context even if that runs over. Never crosses a sentence ending
/// (。！？); quoted speech counts as part of its sentence. Returns [a, b) into `t`.
func clauseAround(_ t: [Character], _ ws: Int, _ we: Int, ja: Bool = false) -> (Int, Int) {
    let limit = ja ? 28 : 20, minContext = 6
    let ends: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    let closers: Set<Character> = ["」", "』", "”", "）", ")", "\""]
    var breaks: Set<Character> = ["，", ",", "；", ";", "：", ":"]
    if ja { breaks.insert("、") }   // Chinese 、 separates list items, which belong together
    // 。！？ right before a closing quote ends the quoted speech, not the sentence (「行こう！」と彼は言った。).
    func endsAt(_ i: Int) -> Bool {
        guard ends.contains(t[i]) else { return false }
        var j = i + 1
        while j < t.count && ends.contains(t[j]) { j += 1 }
        return !(j < t.count && closers.contains(t[j]) && j + 1 < t.count && !ends.contains(t[j + 1]))
    }
    // The sentence: [sa, sb), with its closing punctuation.
    var sa = ws; while sa > 0 && !endsAt(sa - 1) { sa -= 1 }
    while sa < ws && closers.contains(t[sa]) { sa += 1 }
    var sb = we; while sb < t.count && !endsAt(sb) { sb += 1 }
    let body = sb
    while sb < t.count && ends.contains(t[sb]) { sb += 1 }
    while sb < t.count && closers.contains(t[sb]) { sb += 1 }
    if sb - sa <= limit { return (sa, sb) }

    // Clauses inside the sentence; a subtitle-style gap between words also separates clauses.
    func isBreak(_ i: Int) -> Bool {
        breaks.contains(t[i]) || (t[i] == " " && i > 0 && i + 1 < t.count && isWordChar(t[i - 1]) && isWordChar(t[i + 1]))
    }
    var a = ws; while a > sa && !isBreak(a - 1) { a -= 1 }
    var b = we; while b < body && !isBreak(b) { b += 1 }
    func prevClause() -> Int? {   // new start if we take in the clause before
        guard a > sa else { return nil }
        var x = a - 1; while x > sa && !isBreak(x - 1) { x -= 1 }; return x
    }
    func nextClause() -> Int? {   // new end if we take in the clause after
        guard b < body else { return nil }
        var x = b + 1; while x < body && !isBreak(x) { x += 1 }; return x
    }
    while true {
        let l = prevClause(), r = nextClause()
        let lw = l.map { a - $0 } ?? Int.max, rw = r.map { $0 - b } ?? Int.max
        if lw == Int.max && rw == Int.max { break }
        let needMore = (b - a) - (we - ws) < minContext
        if rw <= lw, let r, needMore || (r - a) <= limit { b = r; continue }
        if let l, needMore || (b - l) <= limit { a = l; continue }
        if let r, needMore || (r - a) <= limit { b = r; continue }
        break
    }
    if b >= body { b = sb }   // reached the end: keep the 。 and any closing quote
    return (a, b)
}

/// Re-clips a stored "…<b>word</b>…" sentence to the sentence around the word. Returns nil if there's nothing to change.
func clauseSentence(_ html: String) -> String? {
    guard let o = html.range(of: "<b>"), let c = html.range(of: "</b>", range: o.upperBound..<html.endIndex) else { return nil }
    let pre = Array(html[..<o.lowerBound]), word = Array(html[o.upperBound..<c.lowerBound]), post = Array(html[c.upperBound...])
    let t = pre + word + post
    let (a, b) = clauseAround(t, pre.count, pre.count + word.count)
    let out = (String(t[a..<pre.count]) + "<b>" + String(word) + "</b>" + String(t[(pre.count + word.count)..<b]))
        .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、；;：:")))
    return out == html ? nil : out
}

/// `aspect` = image width / height, so layout comparisons between x and y distances are in real proportions.
/// With `anchor` (a point in normalized image coordinates, bottom-left origin), returns only the word that
/// starts at the character under that point, Yomitan-style: the longest dictionary match from there.
func recognize(handler: VNImageRequestHandler, dict: CEDict, aspect: CGFloat, anchor: CGPoint? = nil) throws -> [WordHit] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.recognitionLanguages = dict.lang == .ja ? ["ja-JP", "en-US"] : ["zh-Hans", "zh-Hant", "en-US"]
    req.usesLanguageCorrection = true
    try handler.perform([req])

    // Vision often splits one visual line into several observations (e.g. at the spaces subtitles use
    // instead of commas) and treats each line of a wrapped paragraph separately. Rebuild reading order so
    // each word's "Seen in" sentence is the sentence a human sees.
    struct Obs { let chars: [Character]; let box: CGRect; let vbox: CGRect; let cand: VNRecognizedText; let str: String }
    var obs: [Obs] = []
    for o in req.results ?? [] {
        guard let c = o.topCandidates(1).first else { continue }
        let b = o.boundingBox
        obs.append(Obs(chars: Array(c.string), box: b, vbox: CGRect(x: b.minX * aspect, y: b.minY, width: b.width * aspect, height: b.height),
                       cand: c, str: c.string))
    }

    // 1. Group observations into visual lines (vertical overlap, similar height), left to right,
    //    splitting where a big horizontal gap suggests a separate column.
    var lines: [[Int]] = []
    for k in obs.indices.sorted(by: { obs[$0].vbox.midY > obs[$1].vbox.midY }) {
        let b = obs[k].vbox
        if let li = lines.firstIndex(where: { line in
            let r = obs[line[0]].vbox
            let overlap = min(r.maxY, b.maxY) - max(r.minY, b.minY)
            return overlap > 0.5 * min(r.height, b.height) && max(r.height, b.height) < 1.6 * min(r.height, b.height)
        }) { lines[li].append(k) } else { lines.append([k]) }
    }
    var rows: [[Int]] = []
    for var line in lines {
        line.sort { obs[$0].vbox.minX < obs[$1].vbox.minX }
        var cur: [Int] = []
        for k in line {
            if let last = cur.last, obs[k].vbox.minX - obs[last].vbox.maxX > 3 * obs[last].vbox.height { rows.append(cur); cur = [] }
            cur.append(k)
        }
        if !cur.isEmpty { rows.append(cur) }
    }
    func rowBox(_ r: [Int]) -> CGRect { r.map { obs[$0].vbox }.reduce(obs[r[0]].vbox) { $0.union($1) } }
    rows.sort { rowBox($0).midY > rowBox($1).midY }

    // 2. Chain rows into paragraphs: the previous row is long enough to be a wrapped line (not a list item),
    //    and the next row starts just below it with similar height and horizontal overlap.
    var paragraphs: [[[Int]]] = []
    for r in rows {
        let b = rowBox(r)
        if let pi = paragraphs.indices.last(where: { pi in
            let prev = rowBox(paragraphs[pi].last!)
            let gap = prev.minY - b.maxY
            // Wrapped lines sit close together; pages with wide line spacing (room for pinyin/ruby) up to ~2 lines
            // apart still count when the line above runs at least as far right as this one, as wrapped text does.
            let wrapsInto = prev.maxX >= b.maxX - 0.5 * b.height
            return prev.width >= 8 * prev.height && gap >= -0.2 * b.height && gap < (wrapsInto ? 2.0 : 0.9) * b.height &&
                max(prev.height, b.height) < 1.5 * min(prev.height, b.height) &&
                min(prev.maxX, b.maxX) - max(prev.minX, b.minX) > 0
        }) { paragraphs[pi].append(r) } else { paragraphs.append([r]) }
    }

    // 3. Paragraph text with each observation's offset into it.
    var paraText: [[Character]] = []
    var where_: [Int: (para: Int, offset: Int)] = [:]
    for (pi, para) in paragraphs.enumerated() {
        var text: [Character] = []
        var prevBox: CGRect?
        for row in para {
            for (oi, k) in row.enumerated() {
                let o = obs[k]
                // Join pieces: Chinese text joins tight; Latin needs a space; a wide gap on one row (subtitle-style
                // clause break) becomes a space.
                if let last = text.last, let first = o.chars.first, !last.isWhitespace, !first.isWhitespace {
                    let tight = joinsTight(last) && joinsTight(first)
                    if oi > 0 {
                        let gapBig = prevBox.map { o.vbox.minX - $0.maxX > 0.6 * o.vbox.height } ?? false
                        if !tight || (gapBig && isWordChar(last) && isWordChar(first)) { text.append(" ") }
                    } else if !(joinsTight(last) || joinsTight(first)) {
                        text.append(" ")  // wrapped Latin text
                    }
                }
                where_[k] = (pi, text.count)
                text.append(contentsOf: o.chars)
                prevBox = o.vbox
            }
        }
        paraText.append(text)
    }

    // 4. Segment each observation into dictionary words; take context from the paragraph.
    let softBreaks: Set<Character> = [" ", "，", ",", "、", "：", ":"]
    var hits: [WordHit] = []
    for (k, o) in obs.enumerated() {
        let chars = o.chars, str = o.str
        guard chars.contains(where: isWordChar), let loc = where_[k] else { continue }
        let ptext = paraText[loc.para]
        let paraFrom = Array(ptext[loc.offset...])   // this observation's text, then the rest of its paragraph
        var indices: [String.Index] = []
        var i0 = str.startIndex
        for _ in chars { indices.append(i0); i0 = str.index(after: i0) }
        indices.append(str.endIndex)
        let line = o.box
        // Anchor: which character of this observation is under the point (nil if it isn't on this line).
        var anchorChar: Int? = nil
        if let ap = anchor {
            let charW = line.width / CGFloat(max(chars.count, 1))
            if ap.y >= line.minY - line.height * 0.15, ap.y <= line.maxY + line.height * 0.15,
               ap.x >= line.minX - charW / 2, ap.x <= line.maxX + charW / 2 {
                var best: (Int, CGFloat)? = nil
                for c in chars.indices where isWordChar(chars[c]) {
                    var b = CGRect(x: line.minX + charW * CGFloat(c), y: line.minY, width: charW, height: line.height)
                    if let vb = (try? o.cand.boundingBox(for: indices[c]..<indices[c + 1]))?.boundingBox,
                       vb.width > 0, vb.width < line.width * 0.5 { b = vb }
                    let d = ap.x < b.minX ? b.minX - ap.x : (ap.x > b.maxX ? ap.x - b.maxX : 0)
                    if best == nil || d < best!.1 { best = (c, d) }
                }
                if let (c, d) = best, d <= charW * 0.6 { anchorChar = c }
            }
            if anchorChar == nil { continue }
        }
        var i = anchorChar ?? 0
        while i < chars.count {
            guard isWordChar(chars[i]) else { i += 1; continue }
            // Match against the paragraph text from here, so a word split by a line wrap (但重 / 庆人) is still
            // found whole. The box covers only the part on this line.
            let ms = dict.matches(paraFrom, i)
            let len = ms.first?.len ?? 1
            let entries = ms.first?.entries ?? []
            let onLine = min(len, chars.count - i)
            let range = indices[i]..<indices[i + onLine]
            // Proportional fallback; use Vision's per-range box when it looks sane.
            let n = CGFloat(chars.count)
            var r = CGRect(x: line.minX + line.width * CGFloat(i) / n, y: line.minY,
                           width: line.width * CGFloat(onLine) / n, height: line.height)
            if let b = (try? o.cand.boundingBox(for: range))?.boundingBox,
               b.width > 0, !(onLine < chars.count && b.width > line.width * 0.95) {
                r = b
            }
            // Sentence: the full sentence around the word (see clauseAround); if that's still very long
            // (no punctuation, e.g. a row of menu items), trim to ~80 chars each side at a soft break.
            let ws = loc.offset + i, we = ws + len
            var (a, b) = clauseAround(ptext, ws, we, ja: dict.lang == .ja)
            let span = 80
            if ws - a > span { var na = ws - span; while na < ws && !softBreaks.contains(ptext[na]) { na += 1 }; a = na < ws ? na + 1 : ws - span }
            if b - we > span { var nb = we + span; while nb > we && !softBreaks.contains(ptext[nb - 1]) { nb -= 1 }; b = nb > we ? nb : we + span }
            let sentence = (String(ptext[a..<ws]) + "<b>" + String(ptext[ws..<we]) + "</b>" + String(ptext[we..<b]))
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、；;：:")))
            var hit = WordHit(text: String(paraFrom[i..<i + len]), rect: r, entries: entries, sentence: sentence)
            if let m = ms.first {
                hit.base = m.base; hit.note = m.note
                hit.reading = dict.surfaceReading(hit.text, m)
            }
            if anchorChar != nil {
                // Yomitan-style: also list the shorter dictionary words starting here (图书馆 → 图书, 图).
                hit.shorter = Array(ms.dropFirst())
                return [hit]
            }
            hits.append(hit)
            i += len
        }
    }
    return hits
}

// ===== Overlay UI =====
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Popup body: real text view so definitions can be selected / copied (⌘C). Other keys go to the overlay.
final class PopupTextView: NSTextView {
    weak var overlay: OverlayView?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command) { super.keyDown(with: e) } else { overlay?.keyDown(with: e) }
    }
    override func flagsChanged(with e: NSEvent) { overlay?.flagsChanged(with: e) }
    override func mouseMoved(with e: NSEvent) { overlay?.mouseMoved(with: e) }  // overlay picks the cursor (hand on links)
    override func cursorUpdate(with e: NSEvent) { overlay?.mouseMoved(with: e) }
    override func mouseDown(with e: NSEvent) {
        overlay?.pinActive()  // selecting text pins the popup so it doesn't vanish
        super.mouseDown(with: e)
    }
}

final class OverlayView: NSView, NSTextViewDelegate {
    typealias Item = (hit: WordHit, rect: CGRect)
    var hits: [Item] = []
    var hovered: Int?
    var pinnedItem: Item? {        // word whose popup stays open (survives live updates)
        didSet { if (oldValue == nil) != (pinnedItem == nil) { onPinChange?(pinnedItem != nil) } }
    }
    var showPinyin = true
    var status: String? = "Scanning…"
    var onClose: (() -> Void)?
    var onAnki: ((WordHit) -> Void)?
    var onPinChange: ((Bool) -> Void)?
    var added: Set<String> = [] { didSet { needsDisplay = true } }
    var isLive = false
    var isLookup = false           // Shift lookup mode: just the popup, no boxes/labels; hover is set by the controller
    var region: CGRect = .zero     // live mode: subtitle area in view coords
    var lang: Lang = .zh

    // popup state (computed in viewWillDraw)
    let scroll = NSScrollView()
    let text = PopupTextView()
    var popupRect: CGRect = .zero
    var bodyRect: CGRect = .zero
    var linkRects: [(CGRect, URL)] = []
    var footerLinks: [(NSAttributedString, URL)] = []
    var footerHints = NSAttributedString()
    var shownKey: String?, shownPinned = false, shownAdded = false, shownAddedSig = ""
    let pad: CGFloat = 14, gap: CGFloat = 10

    var activeItem: Item? { pinnedItem ?? hovered.flatMap { $0 < hits.count ? hits[$0] : nil } }
    func same(_ a: Item, _ b: Item) -> Bool { a.hit.text == b.hit.text && a.rect.intersects(b.rect) }
    func isPinned(_ i: Int) -> Bool { pinnedItem.map { same($0, hits[i]) } ?? false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.overlay = self
        text.delegate = self
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.maxSize = CGSize(width: 10_000, height: 1_000_000)
        text.linkTextAttributes = [.foregroundColor: NSColor.systemBlue, .cursor: NSCursor.pointingHand]
        text.selectedTextAttributes = [.backgroundColor: NSColor.systemOrange.withAlphaComponent(0.45)]
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        scroll.isHidden = true
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    func flash(_ s: String, seconds: Double = 1.6) {
        status = s
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.status == s { self?.status = nil; self?.needsDisplay = true }
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    /// Maps hits (normalized to `frame`) into view coordinates.
    func layout(_ words: [WordHit], in frame: CGRect) -> [Item] {
        words.map { w in
            (w, CGRect(x: frame.minX + w.rect.minX * frame.width, y: frame.minY + w.rect.minY * frame.height,
                       width: w.rect.width * frame.width, height: w.rect.height * frame.height))
        }
    }

    func set(_ words: [WordHit]) {
        hits = layout(words, in: bounds)
        status = words.isEmpty ? "No \(lang == .ja ? "Japanese" : "Chinese") text found  (Esc to close)" : nil
        hovered = nil
        pinnedItem = nil
        needsDisplay = true
    }

    /// Live mode: replace hits but keep the pinned popup and the hovered word.
    func liveUpdate(_ words: [WordHit], mouse: CGPoint) {
        let old = hovered.flatMap { $0 < hits.count ? hits[$0] : nil }
        hits = layout(words, in: region)
        if activeItem != nil && popupRect.contains(mouse) || old != nil && index(at: mouse) == nil {
            hovered = old.flatMap { o in hits.firstIndex { same($0, o) } }
        } else {
            hovered = index(at: mouse)
        }
        needsDisplay = true
    }

    func index(at p: CGPoint) -> Int? { hits.firstIndex { $0.rect.insetBy(dx: -1, dy: -2).contains(p) } }

    func updateHover(_ p: CGPoint) {
        if isLookup { return }
        if activeItem != nil && popupRect.contains(p) { return }  // keep popup open while the mouse is inside it
        let i = index(at: p)
        if i != hovered { hovered = i; needsDisplay = true }
    }

    func togglePin(_ i: Int) {
        pinnedItem = isPinned(i) ? nil : hits[i]
        needsDisplay = true
    }

    func pinActive() {
        if pinnedItem == nil, let a = activeItem { pinnedItem = a; needsDisplay = true }
    }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if activeItem != nil && linkRects.contains(where: { $0.0.contains(p) }) { NSCursor.pointingHand.set() }
        else if !scroll.isHidden && bodyRect.contains(p) { (bodyLink(at: e) ? NSCursor.pointingHand : NSCursor.iBeam).set() }
        else { NSCursor.arrow.set() }
        updateHover(p)
    }

    // Shift (press): pin the hovered word; if it's already pinned, or nothing else is hovered, unpin.
    var shiftDown = false
    override func flagsChanged(with e: NSEvent) { if !isLookup { shiftChanged(e.modifierFlags.contains(.shift)) } }
    func shiftChanged(_ down: Bool) {
        defer { shiftDown = down }
        guard down, !shiftDown else { return }
        if let i = hovered, i < hits.count, !isPinned(i) { pinnedItem = hits[i] }
        else if pinnedItem != nil { pinnedItem = nil }
        needsDisplay = true
    }

    // Click a word: pin its popup (click again to unpin). Click elsewhere: unpin. Only Esc exits.
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if activeItem != nil && popupRect.contains(p) {
            if let (_, url) = linkRects.first(where: { $0.0.contains(p) }) { open(url) } else { pinActive() }
            return
        }
        if let i = index(at: p) { togglePin(i) } else { pinnedItem = nil; needsDisplay = true }
    }

    /// Is the mouse over a link (e.g. "＋ Anki") inside the popup body text?
    func bodyLink(at e: NSEvent) -> Bool {
        guard let lm = text.layoutManager, let tc = text.textContainer, let ts = text.textStorage, ts.length > 0 else { return false }
        let p = text.convert(e.locationInWindow, from: nil)
        let g = lm.glyphIndex(for: p, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(p) else { return false }
        let c = lm.characterIndexForGlyph(at: g)
        return c < ts.length && ts.attribute(.link, at: c, effectiveRange: nil) != nil
    }

    // Share a single speaker across scan, subtitle and Shift lookup windows.
    static let speaker = AVSpeechSynthesizer()

    func pronounce(_ word: WordHit) {
        let language = lang == .ja ? "ja-JP" : "zh-CN"
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            flash("Install a macOS speech voice for \(language)")
            return
        }
        // Use the kana reading of the inflected form when available.
        let spoken = lang == .ja && !word.reading.isEmpty ? word.reading : word.text
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = voice
        Self.speaker.stopSpeaking(at: .immediate)
        Self.speaker.speak(utterance)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.scheme == "hanzilens", let n = Int(url.lastPathComponent),
              let word = activeItem?.hit.word(n) else { return false }
        switch url.host {
        case "play": pronounce(word)
        case "add": onAnki?(word)
        default: return false
        }
        return true
    }

    func open(_ url: URL) {
        if isLive { pinnedItem = nil; hovered = nil; needsDisplay = true }  // live overlay stays; just clear the popup
        else { onClose?() }  // the overlay sits above every window, so get out of the way of the browser
        NSWorkspace.shared.open(url)
    }

    static func links(for word: String, _ lang: Lang) -> [(String, URL)] {
        let q = word.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? word
        let path = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        if lang == .ja {
            return [("Jisho", URL(string: "https://jisho.org/search/\(path)")!),
                    ("Wiktionary", URL(string: "https://en.wiktionary.org/wiki/\(path)#Japanese")!)]
        }
        return [("MDBG", URL(string: "https://www.mdbg.net/chinese/dictionary?page=worddict&wdrst=0&wdqb=\(q)")!),
                ("Wiktionary", URL(string: "https://en.wiktionary.org/wiki/\(path)#Chinese")!)]
    }

    func copy(_ h: WordHit) {
        let txt = ([h.text] + h.entries.map { "\($0.pinyin): \($0.defs.joined(separator: "; "))" }).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(txt, forType: .string)
        flash("Copied \(h.text)")
    }

    func scrollPopup(_ dy: CGFloat) {
        guard !scroll.isHidden else { return }
        let clip = scroll.contentView
        let maxY = max(0, text.frame.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: 0, y: min(max(clip.bounds.origin.y + dy, 0), maxY)))
        scroll.reflectScrolledClipView(clip)
    }

    override func keyDown(with e: NSEvent) {
        let a = activeItem?.hit
        switch e.charactersIgnoringModifiers {
        case "\u{1b}":
            if isLookup { (NSApp.delegate as? AppDelegate)?.hideLookup() }  // Esc closes a lookup popup
            else if pinnedItem != nil { pinnedItem = nil; needsDisplay = true } else if !isLive { onClose?() }
        case "r", "p": showPinyin.toggle(); needsDisplay = true          // r: readings
        case "s":
            if !e.isARepeat, let a { pronounce(a) }
        case "a":
            if let a { onAnki?(a) } else { flash("Hover or click a word, then press a") }
        case let k? where k.count == 1 && "123456789".contains(k):   // add word n of the popup (2+ = shorter ones)
            if let w = a?.word(Int(k)!) { onAnki?(w) }
        case "c": if let a { copy(a) }
        case "q": if let a { open(Self.links(for: a.headword, lang)[0].1) }   // q: MDBG / Jisho
        case "w": if let a { open(Self.links(for: a.headword, lang)[1].1) }   // w: Wiktionary
        case "j": scrollPopup(40)
        case "k": scrollPopup(-40)
        default: super.keyDown(with: e)
        }
    }

    // ----- popup layout (before drawing, so the text view's frame is set outside draw) -----
    override func viewWillDraw() {
        refreshPopup()
        super.viewWillDraw()
    }

    func refreshPopup() {
        guard let a = activeItem else {
            if !scroll.isHidden {
                scroll.isHidden = true
                if window?.firstResponder === text { window?.makeFirstResponder(self) }
            }
            popupRect = .zero; bodyRect = .zero; linkRects = []; shownKey = nil
            return
        }
        let key = "\(a.hit.text)@\(Int(a.rect.minX / 20)),\(Int(a.rect.minY / 20))"
        let pinned = pinnedItem != nil, isAdded = added.contains(a.hit.text)
        let addedSig = ([a.hit.text] + a.hit.shorterTexts).map { added.contains($0) ? "1" : "0" }.joined()
        if key == shownKey && pinned == shownPinned && isAdded == shownAdded && addedSig == shownAddedSig { return }
        shownAddedSig = addedSig
        let contentChanged = key != shownKey
        shownKey = key; shownPinned = pinned; shownAdded = isAdded
        let hit = a.hit, anchor = a.rect

        // Body
        let m = NSMutableAttributedString()
        let dim = NSColor(white: 0.75, alpha: 1), faint = NSColor(white: 0.55, alpha: 1)
        func add(_ s: String, _ size: CGFloat, _ w: NSFont.Weight = .regular, _ c: NSColor = .white) {
            m.append(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: c]))
        }
        add(hit.text, 28, .medium)
        if lang == .zh, let e = hit.entries.first {
            let alt = hit.text == e.simp ? e.trad : e.simp
            if alt != hit.text { add("  \(alt)", 18, .regular, dim) }
        }
        func actionLink(_ title: String, _ action: String, _ n: Int) {
            add("   ", 12)
            m.append(NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.systemBlue,
                .link: URL(string: "hanzilens://\(action)/\(n)")!]))
        }
        func wordActions(_ w: String, _ n: Int, canAdd: Bool = true) {
            actionLink(n == 1 ? "▶ Play (S)" : "▶ Play", "play", n)
            guard canAdd else { return }
            if added.contains(w) { add("   ✓ in Anki", 12, .medium, NSColor.systemGreen) }
            else { actionLink("＋ Anki (\(n == 1 ? "a" : String(n)))", "add", n) }
        }
        wordActions(hit.text, 1, canAdd: !hit.entries.isEmpty)
        // Japanese: how an inflected word was taken apart (食べなかった → 食べる ← negative ← past)
        func noteLine(_ note: String) { if !note.isEmpty { add("\n" + note, 13, .regular, dim) } }
        func entryList(_ entries: [Entry], size: CGFloat) {
            for e in entries {
                if lang == .ja {
                    add("\n\(e.simp)", size, .medium)
                    if e.simp != e.pinyin { add("  " + (e.pitch.isEmpty ? e.pinyin : pitchReading(e.pinyin, e.pitch)), size, .semibold, NSColor.systemOrange) }
                    if !e.trad.isEmpty { add("  " + e.trad, 13, .regular, dim) }
                    for (j, d) in e.defs.enumerated() {
                        if j < e.labels.count, !e.labels[j].isEmpty { add("\n  " + e.labels[j], 11.5, .medium, faint) }
                        add("\n  \(j + 1). \(d)", 14)
                    }
                } else {
                    add("\n\(e.pinyin)", size, .semibold, NSColor.systemOrange)
                    for (j, d) in e.defs.enumerated() { add("\n  \(j + 1). \(d)", 14) }
                }
            }
        }
        noteLine(hit.note)
        add("\n", 6)
        if hit.entries.isEmpty { add("\nNo dictionary entry", 14, .regular, dim) }
        entryList(hit.entries, size: 17)
        // Lookup mode: shorter words that start at the same character (scroll down for them)
        for (n, sm) in hit.shorter.enumerated() {
            let w = String(hit.text.prefix(sm.len))
            add("\n", 6)
            add("\n\(w)", 22, .medium)
            if lang == .zh, let e = sm.entries.first {
                let alt = w == e.simp ? e.trad : e.simp
                if alt != w { add("  \(alt)", 15, .regular, dim) }
            }
            wordActions(w, n + 2)
            noteLine(sm.note)
            entryList(sm.entries, size: 15)
        }
        // The sentence this word was seen in (what goes on the Anki card's "Seen in")
        let seen = hit.sentence.replacingOccurrences(of: "<b>", with: "").replacingOccurrences(of: "</b>", with: "")
        if seen.count > hit.text.count {
            add("\n", 6)
            add("\nSeen in", 12, .semibold, faint)
            let line = NSMutableAttributedString(string: "\n" + seen, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.white])
            if let open = hit.sentence.range(of: "<b>") {
                let start = hit.sentence.distance(from: hit.sentence.startIndex, to: open.lowerBound)
                let prefix = String(seen.prefix(start))
                line.addAttribute(.foregroundColor, value: NSColor.systemOrange,
                                  range: NSRange(location: 1 + (prefix as NSString).length, length: (hit.text as NSString).length))
            }
            m.append(line)
        }
        if seen.count <= hit.text.count, !hit.entries.isEmpty, let dict = (NSApp.delegate as? AppDelegate)?.dict, let ex = dict.example(for: hit.headword) {
            add("\n", 6)
            add("\nExample", 12, .semibold, faint)
            let zh = NSMutableAttributedString(string: "\n" + ex.zh, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.white])
            let mark = lang == .ja && hit.headword.count > 1 && hit.headword.last.map(isKana) == true && !zh.string.contains(hit.headword)
                ? String(hit.headword.dropLast()) : hit.headword
            var r = (zh.string as NSString).range(of: mark)
            while r.location != NSNotFound {
                zh.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: r)
                let next = r.location + r.length
                r = (zh.string as NSString).range(of: mark, range: NSRange(location: next, length: (zh.string as NSString).length - next))
            }
            m.append(zh)
            add("\n" + ex.en, 14)
        }
        // Character breakdown (Chinese: each character of a multi-character word; Japanese: each kanji)
        let chars = lang == .ja ? Array(hit.headword).filter(isCJK) : (hit.text.count > 1 ? Array(hit.text) : [])
        if !chars.isEmpty, let dict = (NSApp.delegate as? AppDelegate)?.dict {
            add("\n", 6)
            for c in chars {
                guard let info = dict.charInfo(c) else { continue }
                add("\n\(c) ", 15, .medium)
                add("\(info.reading)  ", 13, .semibold, NSColor.systemOrange)
                add(info.meaning, 13, .regular, dim)
            }
        }

        // Footer: links + key hints
        let linkFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        footerLinks = Self.links(for: hit.headword, lang).map { (NSAttributedString(string: "\($0.0) ↗", attributes: [
            .font: linkFont, .foregroundColor: NSColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue]), $0.1) }
        let anki = isAdded ? "✓ in Anki" : "a: Anki"
        let hintText: String
        if isLookup {
            let more = hit.shorter.isEmpty ? "" : hit.shorter.count == 1 ? "  2: add shorter" : "  2–\(hit.shorter.count + 1): add shorter"
            hintText = anki + more + "  c: copy  q/w: open  j/k: scroll  Esc: close"
        } else if isLive && !pinned {
            hintText = "Shift/click: pin, then use keys (s a c q/w j/k)"
        } else {
            hintText = anki + "  c: copy  q/w: open  j/k: scroll  " + (pinned ? "Esc/Shift: unpin" : "click/Shift: pin")
        }
        footerHints = NSAttributedString(string: hintText, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: faint])

        // Size + placement
        let maxW: CGFloat = 420
        let bodySize = m.boundingRect(with: CGSize(width: maxW, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let linkH = footerLinks.map { $0.0.size().height }.max() ?? 0
        let footerH = linkH + 4 + footerHints.size().height
        let contentW = min(max(ceil(bodySize.width) + 6, footerHints.size().width, footerLinks.reduce(0) { $0 + $1.0.size().width + 16 }), maxW)
        let w = contentW + pad * 2
        let h = min(ceil(bodySize.height) + 4 + gap + footerH + pad * 2, bounds.height - 16)
        var x = min(max(anchor.minX, 8), bounds.maxX - w - 8)
        var y: CGFloat
        if anchor.minY - 8 - h >= 8 {
            y = anchor.minY - 8 - h
        } else if anchor.maxY + 22 + h <= bounds.maxY - 8 {
            y = anchor.maxY + 22
        } else {
            x = bounds.maxX - anchor.maxX - 12 >= w + 8 ? anchor.maxX + 12 : max(8, anchor.minX - w - 12)
            y = min(max(anchor.midY - h / 2, 8), bounds.maxY - h - 8)
        }
        popupRect = CGRect(x: x, y: y, width: w, height: h)
        bodyRect = CGRect(x: x + pad, y: y + pad + footerH + gap, width: contentW, height: h - pad * 2 - footerH - gap)

        linkRects = []
        var lx = x + pad
        let ly = y + pad + footerHints.size().height + 4
        for (s, url) in footerLinks {
            let sz = s.size()
            linkRects.append((CGRect(x: lx - 2, y: ly - 2, width: sz.width + 4, height: sz.height + 4), url))
            lx += sz.width + 16
        }

        scroll.frame = bodyRect
        scroll.isHidden = false
        if contentChanged {
            text.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: bodyRect.height)
            text.textStorage?.setAttributedString(m)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            if let lm = text.layoutManager, let tc = text.textContainer {
                lm.ensureLayout(for: tc)
                text.setFrameSize(CGSize(width: scroll.contentSize.width, height: max(ceil(lm.usedRect(for: tc).height) + 4, bodyRect.height)))
            }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    override func draw(_ dirty: NSRect) {
        if isLookup {
        } else if isLive {
            let border = NSBezierPath(roundedRect: region.insetBy(dx: -4, dy: -4), xRadius: 6, yRadius: 6)
            border.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemOrange.withAlphaComponent(0.35).setStroke()
            border.stroke()
        } else {
            NSColor.black.withAlphaComponent(0.08).setFill()
            bounds.fill()
        }
        let accent = NSColor.systemOrange
        for (i, (hit, r)) in hits.enumerated() {
            let pinned = isPinned(i), lit = pinned || i == hovered
            let path = NSBezierPath(roundedRect: r.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3)
            if lit { accent.withAlphaComponent(pinned ? 0.45 : 0.30).setFill(); path.fill() }
            (added.contains(hit.text) ? NSColor.systemGreen : hit.entries.isEmpty ? NSColor.systemGray : accent).withAlphaComponent(0.85).setStroke()
            path.lineWidth = lit ? 2 : 1
            path.stroke()
            if showPinyin, !isLookup, !hit.reading.isEmpty {
                let py = hit.reading
                let fs = max(9, min(16, r.height * 0.42))
                let s = NSAttributedString(string: py, attributes: [
                    .font: NSFont.systemFont(ofSize: fs, weight: .medium), .foregroundColor: NSColor.white])
                let sz = s.size()
                let bg = CGRect(x: r.midX - sz.width / 2 - 2, y: r.maxY + 1, width: sz.width + 4, height: sz.height)
                NSColor.black.withAlphaComponent(0.72).setFill()
                NSBezierPath(roundedRect: bg, xRadius: 3, yRadius: 3).fill()
                s.draw(at: CGPoint(x: bg.minX + 2, y: bg.minY))
            }
        }
        if activeItem != nil && popupRect != .zero {
            NSColor(white: 0.1, alpha: 0.95).setFill()
            let p = NSBezierPath(roundedRect: popupRect, xRadius: 10, yRadius: 10)
            p.fill()
            NSColor(white: 1, alpha: 0.15).setStroke(); p.stroke()
            NSColor(white: 1, alpha: 0.12).setFill()
            CGRect(x: popupRect.minX + pad, y: bodyRect.minY - gap / 2, width: popupRect.width - pad * 2, height: 1).fill()
            for ((s, _), (r, _)) in zip(footerLinks, linkRects) { s.draw(at: CGPoint(x: r.minX + 2, y: r.minY + 2)) }
            footerHints.draw(at: CGPoint(x: popupRect.minX + pad, y: popupRect.minY + pad))
        }
        if let s = status { drawBanner(s) }
    }

    func drawBanner(_ s: String) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                          .foregroundColor: NSColor.white])
        let sz = a.size()
        let w = sz.width + 28, h = sz.height + 14
        var y = bounds.maxY - 90, midX = bounds.midX
        if isLookup && popupRect != .zero {  // right under the popup (above it if there's no room)
            y = popupRect.minY - h - 8 >= 8 ? popupRect.minY - h - 8 : popupRect.maxY + 8
            midX = popupRect.midX
        } else if isLive && region != .zero {  // near the subtitle area rather than the top of the screen
            y = region.maxY + 34 + h < bounds.maxY ? region.maxY + 34 : region.minY - h - 12
            midX = region.midX
        }
        // Never off screen.
        let x = min(max(midX - w / 2, 8), bounds.maxX - w - 8)
        y = min(max(y, 8), bounds.maxY - h - 8)
        let r = CGRect(x: x, y: y, width: w, height: h)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        a.draw(at: CGPoint(x: r.minX + 14, y: r.minY + 7))
    }
}

// ===== Region picker (drag a box over the subtitles) =====
final class RegionPickerView: NSView {
    var start: CGPoint?, current: CGPoint?
    var onDone: ((CGRect?) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    var rect: CGRect? {
        guard let a = start, let b = current else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil); current = start; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) { current = convert(e.locationInWindow, from: nil); needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        current = convert(e.locationInWindow, from: nil)
        if let r = rect, r.width > 40, r.height > 16 { onDone?(r) } else { start = nil; current = nil; needsDisplay = true }
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == UInt16(kVK_Escape) { onDone?(nil) } }
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if let r = rect {
            NSColor.clear.setFill()
            r.fill(using: .copy)
            NSColor.systemOrange.setStroke()
            let p = NSBezierPath(rect: r); p.lineWidth = 2; p.stroke()
        }
        let msg = NSAttributedString(string: "Drag a box over the subtitle area  ·  Esc to cancel", attributes: [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white])
        let sz = msg.size()
        let bg = CGRect(x: bounds.midX - sz.width / 2 - 16, y: bounds.midY - sz.height / 2 - 10, width: sz.width + 32, height: sz.height + 20)
        if rect == nil {
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: bg, xRadius: 10, yRadius: 10).fill()
            msg.draw(at: CGPoint(x: bg.minX + 16, y: bg.minY + 10))
        }
    }
}

func makeOverlayWindow(_ screen: NSScreen) -> OverlayWindow {
    let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.setFrame(screen.frame, display: false)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.level = .screenSaver
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    w.acceptsMouseMovedEvents = true
    w.isReleasedWhenClosed = false
    return w
}

func displayID(_ s: NSScreen) -> CGDirectDisplayID? {
    s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
}

// ===== Live mode: stream the subtitle area and OCR it continuously =====
final class LiveSession: NSObject, SCStreamOutput, SCStreamDelegate {
    let dict: CEDict
    let onHits: ([WordHit]) -> Void
    let onStop: (Error?) -> Void
    var stream: SCStream?
    let frameQueue = DispatchQueue(label: "hanzilens.live.frames")
    let ocrQueue = DispatchQueue(label: "hanzilens.live.ocr", qos: .userInitiated)
    var busy = false            // touched only on frameQueue
    var lastSignature = ""      // touched only on ocrQueue

    init(dict: CEDict, onHits: @escaping ([WordHit]) -> Void, onStop: @escaping (Error?) -> Void) {
        self.dict = dict; self.onHits = onHits; self.onStop = onStop
    }

    /// `region` is in the screen's local Cocoa coordinates (points, bottom-left origin).
    func start(screen: NSScreen, region: CGRect) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID(screen) }) else {
            throw NSError(domain: "HanziLens", code: 2, userInfo: [NSLocalizedDescriptionKey: "display not found"])
        }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x: region.minX, y: screen.frame.height - region.maxY, width: region.width, height: region.height)
        cfg.width = Int(region.width * screen.backingScaleFactor)
        cfg.height = Int(region.height * screen.backingScaleFactor)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: liveFPS)
        cfg.queueDepth = 3
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: frameQueue)
        try await s.startCapture()
        stream = s
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        // SCStream only sends .complete frames when the screen content changed, so a static picture costs nothing.
        guard type == .screen, !busy,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer else { return }
        busy = true  // drop frames while OCR is running so we always process the freshest one
        ocrQueue.async { [weak self] in
            guard let self else { return }
            let aspect = CGFloat(CVPixelBufferGetWidth(pb)) / CGFloat(max(CVPixelBufferGetHeight(pb), 1))
            let hits = (try? recognize(handler: VNImageRequestHandler(cvPixelBuffer: pb), dict: self.dict, aspect: aspect)) ?? []
            let sig = hits.map { $0.text }.joined(separator: "|")
            if sig != self.lastSignature {  // same text as last frame: keep the old boxes (avoids jitter)
                self.lastSignature = sig
                DispatchQueue.main.async { self.onHits(hits) }
            }
            self.frameQueue.async { self.busy = false }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.onStop(error) }
    }
}

// ===== App =====
final class AppDelegate: NSObject, NSApplicationDelegate {
    // Language: Chinese (CC-CEDICT) or Japanese (JMdict); same shortcuts, separate Anki decks.
    let zhDict = CEDict()
    let jaDict = JMDict()
    var loading: Set<Lang> = []
    var lang: Lang = Lang(rawValue: UserDefaults.standard.string(forKey: "lang") ?? "") ?? .zh
    var dict: CEDict { lang == .ja ? jaDict : zhDict }
    var dictReady: Bool { dict.loaded }
    var zhItem: NSMenuItem!, jaItem: NSMenuItem!
    var glyph: String { lang == .ja ? "あ" : "汉" }
    var statusItem: NSStatusItem!
    var window: OverlayWindow?
    var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    var scanID = 0
    var ankiModelChecked = false
    var jaModelChecked = false

    // live mode state
    var liveWindow: OverlayWindow?
    var liveView: OverlayView?
    var liveScreen: NSScreen?
    var liveSession: LiveSession?
    var liveTimer: Timer?
    var pickerWindow: OverlayWindow?
    var liveItem: NSMenuItem!
    var liveReturnApp: NSRunningApplication?
    // Shift lookup mode
    var lookupItem: NSMenuItem!
    var lookupTimer: Timer?
    var lookupWindow: OverlayWindow?
    var lookupView: OverlayView?
    var lookupScreen: NSScreen?
    var lookupLastShift = false
    var lookupLastPoint = CGPoint(x: -1e6, y: -1e6)
    var lookupScanning = false
    var lookupReturnApp: NSRunningApplication?
    var lookupFilters: [CGDirectDisplayID: SCContentFilter] = [:]

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = glyph
        let menu = NSMenu()
        func item(_ title: String, _ sel: Selector) -> NSMenuItem {
            let i = menu.addItem(withTitle: title, action: sel, keyEquivalent: ""); i.target = self; return i
        }
        _ = item("Scan screen (\(hotKeyLabel))", #selector(toggle))
        liveItem = item("Live subtitles (\(liveKeyLabel))", #selector(toggleLive))
        lookupItem = item("Shift lookup (\(lookupKeyLabel))", #selector(toggleLookup))
        _ = item("Choose subtitle area… (⌥⇧S)", #selector(repickLive))
        _ = item("Fill in missing examples and pinyin in Anki (Chinese deck)", #selector(backfillFromMenu))
        menu.addItem(.separator())
        zhItem = item("Chinese (中文)  ·  \(langKeyLabel) switches", #selector(useChinese))
        jaItem = item("Japanese (日本語)", #selector(useJapanese))
        zhItem.state = lang == .zh ? .on : .off
        jaItem.state = lang == .ja ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        ensureLoaded(lang)
        installHotKeyHandler()
        registerHotKey(id: 1, hotKeyCode, hotKeyMods)
        registerHotKey(id: 2, liveKeyCode, liveKeyMods)
        registerHotKey(id: 3, liveKeyCode, liveKeyMods | UInt32(shiftKey))
        registerHotKey(id: 5, lookupKeyCode, lookupKeyMods)
        registerHotKey(id: 7, langKeyCode, langKeyMods)
        if UserDefaults.standard.bool(forKey: "lookupMode") { startLookup() }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    // ----- language -----
    func ensureLoaded(_ l: Lang) {
        guard !loading.contains(l) else { return }
        loading.insert(l)
        let d = l == .ja ? jaDict : zhDict
        let path = l == .ja ? (Bundle.main.resourcePath ?? ".")
                            : (Bundle.main.path(forResource: "cedict", ofType: "txt") ?? "cedict.txt")
        DispatchQueue.global(qos: .userInitiated).async { d.load(path: path) }
    }

    @objc func useChinese() { setLang(.zh) }
    @objc func useJapanese() { setLang(.ja) }

    func setLang(_ l: Lang) {
        guard l != lang else { return }
        lang = l
        UserDefaults.standard.set(l.rawValue, forKey: "lang")
        zhItem.state = l == .zh ? .on : .off
        jaItem.state = l == .ja ? .on : .off
        ensureLoaded(l)
        // Rebuild anything showing the old language.
        if window != nil { close() }
        hideLookup()
        lookupWindow?.orderOut(nil); lookupWindow = nil; lookupView = nil; lookupScreen = nil
        if liveSession != nil, let screen = liveScreen, let region = liveView?.region {
            stopLive(); startLive(screen: screen, region: region)
        }
        refreshTitle()
        menuBarFlash(l == .ja ? "日本語" : "中文")
    }

    // ----- hotkeys -----
    func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.hotKey(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func registerHotKey(id: UInt32, _ code: UInt32, _ mods: UInt32) {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(code, mods, EventHotKeyID(signature: OSType(0x485A4C4E), id: id), GetApplicationEventTarget(), 0, &ref)
        if let ref { hotKeyRefs[id] = ref }
    }

    func unregisterHotKey(id: UInt32) {
        if let ref = hotKeyRefs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    func hotKey(_ id: UInt32) {
        switch id {
        case 1: toggle()
        case 2: toggleLive()
        case 3: repickLive()
        case 5: toggleLookup()
        case 6: hideLookup()
        case 7: setLang(lang == .zh ? .ja : .zh)
        default: break
        }
    }

    // ----- Anki -----
    func ankiHandler(for v: OverlayView, refocus: Bool) -> (WordHit) -> Void {
        { [weak self, weak v] hit in
            guard let self, let v else { return }
            Task { @MainActor in
                self.pendingAdds += 1
                defer { self.pendingAdds -= 1; self.finishTerminationIfIdle() }
                v.flash("Adding \(hit.headword) to Anki…")
                // The overlay may be closed before the add finishes; then report in the menu bar instead.
                func report(_ msg: String, _ seconds: Double, menuBar: String) {
                    if v.window?.isVisible == true { v.flash(msg, seconds: seconds) } else { self.menuBarFlash(menuBar) }
                }
                do {
                    try await self.addToAnki(hit, progress: { msg in DispatchQueue.main.async { if v.window?.isVisible == true { v.flash(msg) } } })
                    v.added.insert(hit.text)
                    report("✓ Added \(hit.headword) to \(self.deck)", 3, menuBar: "✓ \(hit.headword)")
                } catch AnkiError.duplicate {
                    v.added.insert(hit.text)
                    report("\(hit.headword) is already in \(self.deck), not added again", 4, menuBar: "\(hit.headword) already in deck")
                } catch AnkiError.exists(let msg) {
                    v.added.insert(hit.text)
                    report(msg, 7, menuBar: "\(hit.text) already in Anki")
                } catch {
                    report("Anki: \(error.localizedDescription)", 5, menuBar: "✗ \(hit.text) not added")
                }
                // Re-focus only the overlay this add came from, if it's still open.
                if refocus, let w = self.window, w === v.window {
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }

    // ----- Shift lookup mode -----
    func refreshTitle() {
        statusItem.button?.title = glyph + (liveSession != nil ? "●" : "") + (lookupTimer != nil ? "⇧" : "")
    }

    @objc func toggleLookup() {
        if lookupTimer != nil { stopLookup() } else { startLookup() }
    }

    func startLookup() {
        UserDefaults.standard.set(true, forKey: "lookupMode")
        lookupItem.state = .on
        lookupLastShift = NSEvent.modifierFlags.contains(.shift)
        lookupTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.lookupTick() }
        refreshTitle()
    }

    func stopLookup() {
        UserDefaults.standard.set(false, forKey: "lookupMode")
        lookupItem.state = .off
        lookupTimer?.invalidate(); lookupTimer = nil
        hideLookup()
        lookupWindow?.orderOut(nil); lookupWindow = nil; lookupView = nil; lookupScreen = nil
        refreshTitle()
    }

    func hideLookup() {
        guard let v = lookupView else { return }
        unregisterHotKey(id: 6)
        if v.pinnedItem != nil { v.pinnedItem = nil }  // hands focus back via onPinChange
        v.hits = []; v.hovered = nil
        v.needsDisplay = true
        lookupWindow?.ignoresMouseEvents = true
    }

    func lookupTick() {
        let m = NSEvent.mouseLocation
        let shift = NSEvent.modifierFlags.contains(.shift)
        defer { lookupLastShift = shift }
        // Shift press: look up, unless another mode is using Shift right now.
        if shift && !lookupLastShift && window == nil && liveView?.activeItem == nil { lookupScan(at: m) }

        // The popup stays until Esc, a click outside it, or the next lookup; the window takes clicks only inside it.
        guard let v = lookupView, let w = lookupWindow, let scr = lookupScreen, v.activeItem != nil else { return }
        let p = CGPoint(x: m.x - scr.frame.minX, y: m.y - scr.frame.minY)
        let inPopup = v.popupRect.contains(p)
        if w.ignoresMouseEvents == inPopup { w.ignoresMouseEvents = !inPopup }
        if NSEvent.pressedMouseButtons != 0 && !inPopup { hideLookup() }  // click outside closes it
    }

    func lookupScan(at m: CGPoint) {
        // Typing guard: a capital letter typed with the mouse resting still doesn't trigger another lookup.
        guard !lookupScanning, dictReady, hypot(m.x - lookupLastPoint.x, m.y - lookupLastPoint.y) >= 4 else { return }
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) else { return }
        lookupLastPoint = m
        lookupScanning = true
        let local = CGPoint(x: m.x - screen.frame.minX, y: m.y - screen.frame.minY)
        // A full-width strip around the cursor: enough lines for sentence context, small enough to OCR in ~0.1 s.
        let h: CGFloat = min(240, screen.frame.height)
        let region = CGRect(x: 0, y: min(max(local.y - h / 2, 0), screen.frame.height - h), width: screen.frame.width, height: h)
        let anchor = CGPoint(x: (local.x - region.minX) / region.width, y: (local.y - region.minY) / region.height)
        let dict = self.dict
        Task { @MainActor in
            defer { self.lookupScanning = false }
            do {
                let img = try await self.captureRegion(screen: screen, region: region)
                let aspect = region.width / region.height
                let hits = try await Task.detached(priority: .userInitiated) {
                    try recognize(handler: VNImageRequestHandler(cgImage: img), dict: dict, aspect: aspect, anchor: anchor)
                }.value
                self.saveLookupDebug(img, anchor: anchor, result: hits.first.map { "\($0.text)  [\($0.sentence)]" } ?? "NOTHING")
                guard let hit = hits.first else { self.menuBarFlash("no word under cursor"); return }  // leave any open popup alone
                self.showLookup(hit, region: region, screen: screen)
            } catch {
                NSLog("HanziLens lookup failed: \(error)")
                self.lookupFilters = [:]
            }
        }
    }

    /// Keeps the last lookup's capture so misreads can be diagnosed: ~/Library/Caches/HanziLens/last-lookup.{png,txt}
    func saveLookupDebug(_ img: CGImage, anchor: CGPoint, result: String) {
        DispatchQueue.global(qos: .utility).async {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("HanziLens")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let px = CGPoint(x: anchor.x * CGFloat(img.width), y: (1 - anchor.y) * CGFloat(img.height))
            try? "cursor px (top-left origin): \(Int(px.x)) \(Int(px.y))\nresult: \(result)\n"
                .write(to: dir.appendingPathComponent("last-lookup.txt"), atomically: true, encoding: .utf8)
            if let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                try? data.write(to: dir.appendingPathComponent("last-lookup.png"))
            }
        }
    }

    func captureRegion(screen: NSScreen, region: CGRect) async throws -> CGImage {
        guard let did = displayID(screen) else { throw NSError(domain: "HanziLens", code: 3) }
        let filter: SCContentFilter
        if let f = lookupFilters[did] { filter = f } else {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == did }) else { throw NSError(domain: "HanziLens", code: 2) }
            filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == getpid() },
                                     exceptingWindows: [])
            lookupFilters[did] = filter
        }
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x: region.minX, y: screen.frame.height - region.maxY, width: region.width, height: region.height)
        cfg.width = Int(region.width * screen.backingScaleFactor)
        cfg.height = Int(region.height * screen.backingScaleFactor)
        cfg.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    func showLookup(_ hit: WordHit, region: CGRect, screen: NSScreen) {
        if lookupScreen != screen || lookupWindow == nil {
            hideLookup()
            lookupWindow?.orderOut(nil)
            let w = makeOverlayWindow(screen)
            w.ignoresMouseEvents = true
            let v = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
            v.isLive = true; v.isLookup = true; v.status = nil; v.lang = lang
            v.onAnki = ankiHandler(for: v, refocus: false)
            v.onPinChange = { [weak self, weak w, weak v] pinned in
                guard let self, let w, let v else { return }
                if pinned {  // popup shown: borrow the keyboard so s/a/c/q/w/j/k/Esc work straight away
                    let front = NSWorkspace.shared.frontmostApplication
                    if front?.processIdentifier != getpid() { self.lookupReturnApp = front }
                    NSApp.activate(ignoringOtherApps: true)
                    w.makeKeyAndOrderFront(nil)
                    w.makeFirstResponder(v)
                } else {
                    self.lookupReturnApp?.activate()
                    self.lookupReturnApp = nil
                }
            }
            w.contentView = v
            w.orderFrontRegardless()
            lookupWindow = w; lookupView = v; lookupScreen = screen
        }
        guard let v = lookupView else { return }
        v.hits = v.layout([hit], in: region)
        v.hovered = 0
        v.pinnedItem = v.hits.first  // pinned from the start: keys work without clicking, and it stays put
        v.needsDisplay = true
        // Esc closes it from anywhere, even if you've clicked into another app since.
        if hotKeyRefs[6] == nil { registerHotKey(id: 6, UInt32(kVK_Escape), 0) }
    }

    // ----- results after the overlay closed, and quitting mid-add -----
    var pendingAdds = 0
    var terminationPending = false

    func menuBarFlash(_ text: String) {
        statusItem.button?.title = glyph + " " + text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            self.refreshTitle()
        }
    }

    /// Quitting while a card is being added: wait (up to 30 s) so the card isn't lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard pendingAdds > 0 else { return .terminateNow }
        terminationPending = true
        statusItem.button?.title = glyph + " finishing Anki card…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.terminationPending == true { self?.terminationPending = false; NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func finishTerminationIfIdle() {
        if terminationPending && pendingAdds == 0 {
            terminationPending = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    // ----- one-shot scan -----
    @objc func toggle() {
        if window != nil { close() } else { open() }
    }

    func close() {
        scanID += 1
        window?.orderOut(nil)
        window = nil
    }

    func open() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        scanID += 1
        let myScan = scanID

        let w = makeOverlayWindow(screen)
        let v = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
        v.lang = lang
        v.onClose = { [weak self] in self?.close() }
        v.onAnki = ankiHandler(for: v, refocus: true)
        w.contentView = v
        window = w

        Task { @MainActor in
            do {
                let img = try await self.capture(screen: screen)
                guard myScan == self.scanID else { return }
                w.makeKeyAndOrderFront(nil)
                w.makeFirstResponder(v)
                NSApp.activate(ignoringOtherApps: true)
                while !self.dictReady { try await Task.sleep(nanoseconds: 50_000_000) }
                let dict = self.dict
                let hits = try await Task.detached(priority: .userInitiated) { try recognize(img, dict: dict) }.value
                guard myScan == self.scanID else { return }
                v.set(hits)
            } catch {
                guard myScan == self.scanID else { return }
                w.makeKeyAndOrderFront(nil)
                w.makeFirstResponder(v)
                NSApp.activate(ignoringOtherApps: true)
                v.status = "Capture failed: \(error.localizedDescription) — grant Screen Recording in System Settings"
                v.needsDisplay = true
            }
        }
    }

    func capture(screen: NSScreen) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID(screen) }) ?? content.displays.first else {
            throw NSError(domain: "HanziLens", code: 1, userInfo: [NSLocalizedDescriptionKey: "no display"])
        }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = Int(screen.frame.width * screen.backingScaleFactor)
        cfg.height = Int(screen.frame.height * screen.backingScaleFactor)
        cfg.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    // ----- live mode -----
    var savedRegion: (screen: NSScreen, rect: CGRect)? {
        let d = UserDefaults.standard
        guard let r = d.array(forKey: "liveRegion") as? [Double], r.count == 4,
              let screen = NSScreen.screens.first(where: { displayID($0) == UInt32(d.integer(forKey: "liveDisplay")) })
        else { return nil }
        let f = screen.frame.size
        return (screen, CGRect(x: r[0] * f.width, y: r[1] * f.height, width: r[2] * f.width, height: r[3] * f.height))
    }

    func saveRegion(_ rect: CGRect, on screen: NSScreen) {
        let f = screen.frame.size
        UserDefaults.standard.set([rect.minX / f.width, rect.minY / f.height, rect.width / f.width, rect.height / f.height], forKey: "liveRegion")
        UserDefaults.standard.set(Int(displayID(screen) ?? 0), forKey: "liveDisplay")
    }

    @objc func toggleLive() {
        if liveSession != nil || pickerWindow != nil { stopLive(); return }
        if let saved = savedRegion { startLive(screen: saved.screen, region: saved.rect) } else { pickRegion() }
    }

    @objc func repickLive() {
        stopLive()
        pickRegion()
    }

    func pickRegion() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let w = makeOverlayWindow(screen)
        w.level = .screenSaver + 1
        let v = RegionPickerView(frame: CGRect(origin: .zero, size: screen.frame.size))
        v.onDone = { [weak self] rect in
            guard let self else { return }
            self.pickerWindow?.orderOut(nil)
            self.pickerWindow = nil
            guard let rect else { return }
            self.saveRegion(rect, on: screen)
            self.startLive(screen: screen, region: rect)
        }
        w.contentView = v
        pickerWindow = w
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
        NSApp.activate(ignoringOtherApps: true)
    }

    func startLive(screen: NSScreen, region: CGRect) {
        let w = makeOverlayWindow(screen)
        w.ignoresMouseEvents = true  // click-through; toggled on only while the mouse is inside a popup
        let v = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
        v.isLive = true
        v.lang = lang
        v.region = region
        v.status = nil
        v.onAnki = ankiHandler(for: v, refocus: false)
        v.onPinChange = { [weak self, weak w, weak v] pinned in
            guard let self, let w, let v else { return }
            if pinned {  // borrow keyboard focus so s/a/c/q/w/j/k/Esc work
                let front = NSWorkspace.shared.frontmostApplication
                if front?.processIdentifier != getpid() { self.liveReturnApp = front }
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil)
                w.makeFirstResponder(v)
            } else {     // hand focus back to the video player
                self.liveReturnApp?.activate()
                self.liveReturnApp = nil
            }
        }
        w.contentView = v
        w.orderFrontRegardless()
        liveWindow = w; liveView = v; liveScreen = screen
        refreshTitle()
        liveItem.state = .on

        // Poll mouse + Shift (works without Accessibility permission; the overlay never takes focus from the video).
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let v = self.liveView, let w = self.liveWindow, let scr = self.liveScreen else { return }
            let m = NSEvent.mouseLocation
            let p = CGPoint(x: m.x - scr.frame.minX, y: m.y - scr.frame.minY)
            v.updateHover(p)
            v.shiftChanged(NSEvent.modifierFlags.contains(.shift))
            let interactive = v.activeItem != nil && v.popupRect.contains(p)
            if w.ignoresMouseEvents == interactive { w.ignoresMouseEvents = !interactive }
        }

        let session = LiveSession(dict: dict, onHits: { [weak self] hits in
            guard let self, let v = self.liveView, let scr = self.liveScreen else { return }
            let m = NSEvent.mouseLocation
            v.liveUpdate(hits, mouse: CGPoint(x: m.x - scr.frame.minX, y: m.y - scr.frame.minY))
        }, onStop: { [weak self] err in
            self?.stopLive()
            if let err { NSLog("live stream stopped: \(err)") }
        })
        liveSession = session
        Task { @MainActor in
            do {
                while !self.dictReady { try await Task.sleep(nanoseconds: 50_000_000) }
                try await session.start(screen: screen, region: region)
                v.flash("Live: hover subtitles · Shift pins (then s/a/c/q/w/j/k) · ⌥S stops")
            } catch {
                v.status = "Live capture failed: \(error.localizedDescription)"
                v.needsDisplay = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    if self?.liveSession === session { self?.stopLive() }
                }
            }
        }
    }

    func stopLive() {
        pickerWindow?.orderOut(nil); pickerWindow = nil
        liveSession?.stop(); liveSession = nil
        liveTimer?.invalidate(); liveTimer = nil
        liveWindow?.orderOut(nil); liveWindow = nil
        liveView = nil; liveScreen = nil
        liveReturnApp?.activate(); liveReturnApp = nil
        liveItem.state = .off
        refreshTitle()
    }
}

func testDict() -> CEDict {
    if ProcessInfo.processInfo.environment["HL_LANG"] == "ja" { let d = JMDict(); d.load(path: Bundle.main.resourcePath ?? "dict"); return d }
    let d = CEDict(); d.load(path: Bundle.main.path(forResource: "cedict", ofType: "txt") ?? "dict/cedict.txt"); return d
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--test" {
    let d = testDict()
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, nil)!
    for h in try! recognize(CGImageSourceCreateImageAtIndex(src, 0, nil)!, dict: d) {
        print(h.sentence, h.text, "→", h.headword, h.reading, h.note, "|", h.entries.first?.pinyin ?? "?", h.entries.first?.defs.prefix(2).joined(separator: "; ") ?? "", String(format: "x=%.3f w=%.3f", h.rect.minX, h.rect.width))
    }
    exit(0)
}
// --lookup-test <png> <x> <y>: Shift-lookup at a point (pixels, top-left origin), like the app does.
// HanziLens --clause <text> <word>: the "Seen in" clause for the first occurrence of word.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--clause" {
    let t = Array(CommandLine.arguments[2]), w = Array(CommandLine.arguments[3])
    if let ws = (0...(t.count - w.count)).first(where: { Array(t[$0..<$0 + w.count]) == w }) {
        let (a, b) = clauseAround(t, ws, ws + w.count, ja: ProcessInfo.processInfo.environment["HL_LANG"] == "ja")
        print(String(t[a..<ws]) + "[" + String(w) + "]" + String(t[(ws + w.count)..<b]))
    }
    exit(0)
}
// HL_LANG=ja HanziLens --ja-lookup <text>: dictionary lookup at the start of the text, as the popup would show it.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--ja-lookup" {
    let d = testDict(), chars = Array(CommandLine.arguments[2])
    for m in d.matches(chars, 0).prefix(3) {
        let e = m.entries.first!
        print("\(String(chars[0..<m.len])) → \(e.simp) 【\(pitchReading(e.pinyin, e.pitch))】 \(furigana(e.simp, e.pinyin))  \(m.note)  |  \(e.defs.prefix(2).joined(separator: " / "))  | label: \(d.surfaceReading(String(chars[0..<m.len]), m))")
    }
    exit(0)
}
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--lookup-test" {
    let d = testDict()
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let x = Double(CommandLine.arguments[3])!, y = Double(CommandLine.arguments[4])!
    let anchor = CGPoint(x: x / Double(img.width), y: 1 - y / Double(img.height))
    let hits = try! recognize(handler: VNImageRequestHandler(cgImage: img), dict: d,
                              aspect: CGFloat(img.width) / CGFloat(img.height), anchor: anchor)
    print(hits.first.map { "\($0.text) \($0.entries.first?.pinyin ?? "?")  [\($0.sentence)]  then: \($0.shorterTexts.joined(separator: ", "))  \($0.note)" } ?? "NOTHING")
    exit(0)
}
// ===== Anki (via AnkiConnect) =====
enum AnkiError: LocalizedError {
    case msg(String), duplicate, unreachable, exists(String)
    var errorDescription: String? {
        switch self {
        case .msg(let m): return m
        case .duplicate: return "duplicate"
        case .exists(let m): return m
        case .unreachable: return "couldn't reach AnkiConnect (is Anki installed with AnkiConnect?)"
        }
    }
}

func ankiCall(_ action: String, _ params: [String: Any] = [:]) async throws -> Any? {
    var req = URLRequest(url: URL(string: "http://127.0.0.1:8765")!)
    req.httpMethod = "POST"
    req.timeoutInterval = 5
    req.httpBody = try JSONSerialization.data(withJSONObject: ["action": action, "version": 6, "params": params])
    let (data, _) = try await URLSession.shared.data(for: req)
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    if let err = obj?["error"] as? String {
        throw err.contains("duplicate") ? AnkiError.duplicate : AnkiError.msg(err)
    }
    return obj?["result"]
}

let ankiCSS = """
.card { font-family: -apple-system, "PingFang SC", sans-serif; text-align: center; background: #fff; color: #222; }
.nightMode .card, .night_mode .card { background: #1e1e1e; color: #eee; }
.hz { font-size: 64px; margin-top: 20px; }
.ex { font-size: 22px; margin: 16px auto 4px; max-width: 600px; }
.ex b { color: #e8590c; }
.expy { font-size: 16px; color: #888; }
.exen { font-size: 16px; margin-bottom: 8px; }
.label { font-size: 12px; color: #999; text-transform: uppercase; letter-spacing: 1px; margin-top: 18px; }
.py { font-size: 28px; color: #e8590c; margin-top: 8px; }
.trad { font-size: 22px; color: #888; }
.mean { font-size: 18px; margin: 12px auto; max-width: 560px; }
.sent { font-size: 24px; margin: 16px auto; max-width: 600px; }
.sent b { color: #e8590c; }
.chars { font-size: 15px; color: #888; margin: 12px auto; max-width: 560px; }
.spoiler { filter: blur(6px); cursor: pointer; user-select: none; transition: filter .15s; }
.spoiler.shown { filter: none; user-select: auto; }
.links { font-size: 14px; margin: 18px auto 6px; }
.links a { color: #1c7ed6; text-decoration: none; margin: 0 8px; }
"""
let ankiFront = """
<div class="hz">{{Hanzi}}</div>
"""
let ankiBack = """
{{FrontSide}}<hr id=answer>
<div class="py">{{Pinyin}}</div>
{{Audio}}
{{#Traditional}}<div class="trad">{{Traditional}}</div>{{/Traditional}}
<div class="mean">{{Meaning}}</div>
{{#Sentence}}<div class="label">Seen in</div><div class="sent">{{Sentence}}</div>{{SentenceAudio}}
<div class="expy spoiler" onclick="this.classList.toggle('shown')">{{SentencePinyin}}</div>
<div class="exen spoiler" onclick="this.classList.toggle('shown')">{{SentenceMeaning}}</div>{{/Sentence}}
{{#Example}}<div class="label">Example</div><div class="ex">{{Example}}</div>{{ExampleAudio}}
<div class="expy spoiler" onclick="this.classList.toggle('shown')">{{ExamplePinyin}}</div>
<div class="exen spoiler" onclick="this.classList.toggle('shown')">{{ExampleMeaning}}</div>{{/Example}}
{{#Characters}}<div class="chars">{{Characters}}</div>{{/Characters}}
<div class="links"><a href="https://www.mdbg.net/chinese/dictionary?page=worddict&wdrst=0&wdqb={{text:Hanzi}}">MDBG ↗</a><a href="https://en.wiktionary.org/wiki/{{text:Hanzi}}#Chinese">Wiktionary ↗</a></div>
"""
let ankiFields = ["Hanzi", "Traditional", "Pinyin", "Meaning", "Sentence", "Characters", "Audio", "SentenceAudio",
                  "Example", "ExampleMeaning", "ExampleAudio", "ExamplePinyin", "SentencePinyin", "SentenceMeaning"]

// ===== Claude: example sentence when neither the screen nor Tatoeba has one =====
let claudeModel = "claude-opus-5-6"

func claudeAPIKey() -> String? {
    if let k = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !k.isEmpty { return k }
    for path in ["~/.config/hanzi-lens/api_key", "~/.config/puffer-lens/api_key"] {
        let p = NSString(string: path).expandingTildeInPath
        if let k = try? String(contentsOfFile: p, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty { return k }
    }
    return nil
}

/// One Claude request; returns the reply text, or nil (never throws) on any failure, so a missing key or a
/// network problem just means the field stays empty.
func claudeText(system: String, user: String) async -> String? {
    guard let key = claudeAPIKey() else { NSLog("HanziLens: no API key for Claude"); return nil }
    let body: [String: Any] = [
        "model": claudeModel,
        "max_tokens": 16000,
        "output_config": ["effort": "low"],
        "fallbacks": "default",   // if a safety classifier declines, the API retries on a fallback model
        "system": system,
        "messages": [["role": "user", "content": user]],
    ]
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    req.httpMethod = "POST"
    req.timeoutInterval = 60
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
    req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
    guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
    req.httpBody = data
    do {
        let (resp, r) = try await URLSession.shared.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: resp)) as? [String: Any] else {
            NSLog("HanziLens: Claude request failed: \(String(data: resp, encoding: .utf8) ?? "")"); return nil
        }
        guard (obj["stop_reason"] as? String) != "refusal" else { return nil }
        return (obj["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    } catch {
        NSLog("HanziLens: Claude request error: \(error)"); return nil
    }
}

func nonEmptyLines(_ s: String) -> [String] {
    s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// Pinyin is plausible if it has Latin letters and no Chinese characters left in it.
func looksLikePinyin(_ s: String) -> Bool { s.contains(where: { $0.isLetter && $0.isASCII }) && !s.contains(where: isCJK) }

let pinyinStyle = """
Pinyin style: tone marks (not numbers), syllables of one word written together, words separated by spaces, \
neutral tone unmarked, capitalize the first word and proper nouns, keep the sentence's punctuation as ASCII \
(for example "Jìrán tiānqíng le, wǒmen bǎ yīfu liàng le ba."). Use the reading each character has in this \
sentence (e.g. 长 in 最长 is cháng), and citation tones without tone sandhi.
"""

/// Asks Claude for one natural example sentence using `word`, with pinyin and an English translation.
func claudeExample(word: String, pinyin: String, meaning: String, traditional: Bool) async -> (zh: String, py: String, en: String)? {
    let system = """
    You write example sentences for a Mandarin learner's flashcards (upper-intermediate, around HSK 4).
    Given a word, write ONE natural sentence a native speaker would actually say in everyday life, \
    8 to 16 characters long, that uses the word exactly as written and in the given meaning. \
    Keep the other words simple. Write in \(traditional ? "traditional" : "simplified") characters.
    \(pinyinStyle)
    Output exactly three lines: the Chinese sentence, its pinyin, then its English translation. Nothing else.
    If the word is a character component or radical that can't be used on its own in a sentence, output NONE.
    """
    guard let text = await claudeText(system: system, user: "Word: \(word)\nPinyin: \(pinyin)\nMeaning: \(meaning)") else { return nil }
    let lines = nonEmptyLines(text)
    guard lines.count >= 3, lines[0] != "NONE", lines[0].contains(word) else { return nil }
    return (lines[0], looksLikePinyin(lines[1]) ? lines[1] : "", lines[2])
}

/// Pinyin (readings chosen from context, which the dictionary can't do) and an English translation.
func claudeGloss(_ sentence: String) async -> (py: String, en: String)? {
    let system = """
    You write pinyin and translations for Chinese sentences on a Mandarin learner's flashcards. The sentence \
    may come from screen text recognition, so it can be a fragment; gloss it as written.
    \(pinyinStyle)
    Output exactly two lines: the pinyin, then a natural English translation. Nothing else.
    """
    guard let text = await claudeText(system: system, user: sentence) else { return nil }
    let lines = nonEmptyLines(text)
    guard lines.count >= 2, looksLikePinyin(lines[0]) else { return nil }
    return (lines[0], lines[1])
}

// ===== TTS =====
let ttsVoice = "zh-CN-XiaoxiaoNeural", ttsVoiceJa = "ja-JP-NanamiNeural"

func runProcess(_ exe: String, _ args: [String], timeout: TimeInterval = 20) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); return false }
    return p.terminationStatus == 0
}

/// Synthesizes `text` to an audio file; returns its path. edge-tts (neural) first, macOS `say` fallback.
func synthesize(_ text: String, name: String, lang: Lang = .zh) -> String? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hanzilens", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = ["\(home)/apps/hanzi-lens/.venv/bin/edge-tts", "/opt/homebrew/bin/edge-tts", "/usr/local/bin/edge-tts"]
    if let exe = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
        let out = dir.appendingPathComponent(name + ".mp3").path
        if runProcess(exe, ["--voice", lang == .ja ? ttsVoiceJa : ttsVoice, "--text", text, "--write-media", out]),
           ((try? FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0) > 0 { return out }
    }
    let aiff = dir.appendingPathComponent(name + ".aiff").path, m4a = dir.appendingPathComponent(name + ".m4a").path
    if runProcess("/usr/bin/say", ["-v", lang == .ja ? "Kyoko" : "Tingting", "-o", aiff, text]),
       runProcess("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", aiff, m4a]) { return m4a }
    return nil
}

/// Stable short id for media filenames (FNV-1a).
func stableID(_ s: String) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return String(h, radix: 16)
}

extension AppDelegate {
    func ankiReachable() async -> Bool { (try? await ankiCall("version")) != nil }

    func ensureAnki() async throws {
        if await ankiReachable() { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.dtop")
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ichi2.anki")
                ?? URL(string: "file:///Applications/Anki.app") else { throw AnkiError.unreachable }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        for _ in 0..<40 {  // up to ~20 s for Anki to start
            try await Task.sleep(nanoseconds: 500_000_000)
            if await ankiReachable() { return }
        }
        throw AnkiError.unreachable
    }

    func ensureDeckAndModel() async throws {
        let decks = (try await ankiCall("deckNames")) as? [String] ?? []
        if !decks.contains(ankiDeck) {
            _ = try await ankiCall("createDeck", ["deck": ankiDeck])
            // Share the HSK deck's options preset (FSRS etc.) if it exists.
            if let cfg = (try? await ankiCall("getDeckConfig", ["deck": "Mandarin: Vocabulary::a. HSK"])) as? [String: Any],
               let id = cfg["id"] {
                _ = try? await ankiCall("setDeckConfigId", ["decks": [ankiDeck], "configId": id])
            }
        }
        let models = (try await ankiCall("modelNames")) as? [String] ?? []
        if !models.contains(ankiModel) {
            _ = try await ankiCall("createModel", [
                "modelName": ankiModel, "inOrderFields": ankiFields, "css": ankiCSS,
                "cardTemplates": [["Name": "Recognition", "Front": ankiFront, "Back": ankiBack]],
            ])
        } else if !ankiModelChecked {
            // Migrate older versions of the note type: add missing fields, refresh templates/CSS.
            let have = (try await ankiCall("modelFieldNames", ["modelName": ankiModel])) as? [String] ?? []
            var count = have.count
            for f in ankiFields where !have.contains(f) {
                _ = try await ankiCall("modelFieldAdd", ["modelName": ankiModel, "fieldName": f, "index": count])
                count += 1
            }
            _ = try await ankiCall("updateModelTemplates", ["model": ["name": ankiModel,
                "templates": ["Recognition": ["Front": ankiFront, "Back": ankiBack]]]])
            _ = try await ankiCall("updateModelStyling", ["model": ["name": ankiModel, "css": ankiCSS]])
        }
        ankiModelChecked = true
    }

    /// Dedup within the HanziLens deck only. The deck is independent: other decks are never searched or
    /// changed, so a word that also exists elsewhere still gets its own HanziLens card.
    func checkExisting(_ word: String) async throws {
        let q = "deck:\"\(ankiDeck)\" (\"Hanzi:\(word)\" OR \"Traditional:\(word)\")"
        let notes = (try await ankiCall("findNotes", ["query": q])) as? [Int] ?? []
        if !notes.isEmpty { throw AnkiError.duplicate }
    }

    /// Grandfather older cards: give every HanziLens note with no example an example sentence (Tatoeba, else
    /// Claude) with translation and audio, and add pinyin to any example that lacks it. Existing examples are kept.
    @discardableResult
    func backfillExamples(log: @escaping (String) -> Void = { _ in }) async throws -> Int {
        try await ensureAnki()
        try await ensureDeckAndModel()
        let ids = (try await ankiCall("findNotes", ["query": "deck:\"\(ankiDeck)\""])) as? [Int] ?? []
        let notes = (try await ankiCall("notesInfo", ["notes": ids])) as? [[String: Any]] ?? []
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func plain(_ html: String) -> String {
            html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        }
        var filled = 0
        for n in notes {
            guard let id = n["noteId"] as? Int, let fields = n["fields"] as? [String: [String: Any]],
                  let word = fields["Hanzi"]?["value"] as? String, !word.isEmpty else { continue }
            var update: [String: String] = [:]
            var seenHTML = fields["Sentence"]?["value"] as? String ?? ""
            var reclipped = false
            if let clipped = clauseSentence(seenHTML) {  // a stored "Seen in" that runs into the next sentence
                seenHTML = clipped; reclipped = true
                update["Sentence"] = clipped
                let s = plain(clipped)
                let path = await Task.detached(priority: .userInitiated) { synthesize(s, name: "s_" + stableID(s)) }.value
                if let path, let stored = (try? await ankiCall("storeMediaFile", ["filename": "hanzilens_" + (path as NSString).lastPathComponent, "path": path])) as? String {
                    try? FileManager.default.removeItem(atPath: path)
                    if let old = (fields["SentenceAudio"]?["value"] as? String)?.range(of: #"(?<=\[sound:)[^\]]+"#, options: .regularExpression) {
                        _ = try? await ankiCall("deleteMediaFile", ["filename": String((fields["SentenceAudio"]!["value"] as! String)[old])])
                    }
                    update["SentenceAudio"] = "[sound:\(stored)]"
                }
                log("\(word): trimmed Seen in to \(s)")
            }
            let seenText = plain(seenHTML)
            if !seenText.isEmpty {  // has a "Seen in" sentence: gloss it, and drop any separate example
                if reclipped || (fields["SentencePinyin"]?["value"] as? String ?? "").isEmpty, let g = await claudeGloss(seenText) {
                    update["SentencePinyin"] = esc(g.py); update["SentenceMeaning"] = esc(g.en)
                    log("\(word): \(seenText) | \(g.py)  [seen-in pinyin]")
                }
                let oldAudio = fields["ExampleAudio"]?["value"] as? String ?? ""
                if !(fields["Example"]?["value"] as? String ?? "").isEmpty {
                    for f in ["Example", "ExampleMeaning", "ExamplePinyin", "ExampleAudio"] { update[f] = "" }
                    log("\(word): removed the extra example (card has a Seen in sentence)")
                }
                guard !update.isEmpty else { continue }
                _ = try await ankiCall("updateNoteFields", ["note": ["id": id, "fields": update]])
                if let r = oldAudio.range(of: #"(?<=\[sound:)[^\]]+"#, options: .regularExpression), update["ExampleAudio"] != nil {
                    _ = try? await ankiCall("deleteMediaFile", ["filename": String(oldAudio[r])])
                }
                filled += 1
                continue
            }
            var zh = plain(fields["Example"]?["value"] as? String ?? "")
            var py = fields["ExamplePinyin"]?["value"] as? String ?? ""
            let hadPinyin = !py.isEmpty
            var note = "added pinyin"
            if zh.isEmpty {
                guard let first = dict.map[word]?.first else { log("\(word): not in dictionary, skipped"); continue }
                var en = ""
                if let t = dict.example(for: word) { zh = t.zh; en = t.en; note = "Tatoeba" }
                else if let c = await claudeExample(word: word, pinyin: first.pinyin, meaning: first.defs.prefix(3).joined(separator: "; "),
                                                    traditional: word == first.trad && first.trad != first.simp) {
                    zh = c.zh; en = c.en; py = c.py; note = "Claude"
                }
                guard !zh.isEmpty else { log("\(word): no example (e.g. a character component), skipped"); continue }
                let s = zh
                let path = await Task.detached(priority: .userInitiated) { synthesize(s, name: "e_" + stableID(s)) }.value
                if let path, let stored = (try? await ankiCall("storeMediaFile", ["filename": "hanzilens_" + (path as NSString).lastPathComponent, "path": path])) as? String {
                    try? FileManager.default.removeItem(atPath: path)
                    update["ExampleAudio"] = "[sound:\(stored)]"
                }
                update["Example"] = esc(zh).replacingOccurrences(of: esc(word), with: "<b>\(esc(word))</b>")
                update["ExampleMeaning"] = esc(en)
            }
            if py.isEmpty { py = await claudeGloss(zh)?.py ?? "" }
            if !py.isEmpty && !hadPinyin { update["ExamplePinyin"] = esc(py) }
            guard !update.isEmpty else { continue }
            _ = try await ankiCall("updateNoteFields", ["note": ["id": id, "fields": update]])
            filled += 1
            log("\(word): \(zh) | \(py)  [\(note)]")
        }
        return filled
    }

    @objc func backfillFromMenu() {
        Task { @MainActor in
            let alert = NSAlert()
            do {
                let n = try await self.backfillExamples()
                alert.messageText = n == 0 ? "Every card already has an example with pinyin." : "Updated examples on \(n) card\(n == 1 ? "" : "s")."
            } catch {
                alert.messageText = "Couldn't fill in examples: \(error.localizedDescription)"
            }
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    func addToAnki(_ hit: WordHit, progress: @escaping (String) -> Void = { _ in }) async throws {
        if lang == .ja { try await addToAnkiJa(hit, progress: progress); return }
        try await ensureAnki()
        try await ensureDeckAndModel()
        try await checkExisting(hit.text)

        let e = hit.entries
        let simp = e.first?.simp ?? hit.text, trad = e.first?.trad ?? hit.text
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let meaning = e.count <= 1
            ? esc(e.first?.defs.joined(separator: "; ") ?? "")
            : e.prefix(4).map { "<b>\($0.pinyin)</b>: " + esc($0.defs.joined(separator: "; ")) }.joined(separator: "<br>")
        let chars = hit.text.count > 1 ? Array(hit.text).compactMap { c -> String? in
            guard let ce = dict.map[String(c)]?.first else { return nil }
            return "\(c) <b>\(ce.pinyin)</b> " + esc(ce.defs.prefix(3).joined(separator: "; "))
        }.joined(separator: "<br>") : ""
        let sentence = hit.sentence.count > hit.text.count + 7 ? hit.sentence : ""
        let plainSentence = sentence.replacingOccurrences(of: "<b>", with: "").replacingOccurrences(of: "</b>", with: "")
        // One sentence per card: the one seen on screen if there is one (glossed with pinyin + translation),
        // otherwise an example (Tatoeba, else written by Claude), also with pinyin.
        var seenGloss: (py: String, en: String)? = nil
        var ex: (zh: String, py: String, en: String)? = nil
        if !sentence.isEmpty {
            progress("Adding pinyin for \(hit.text)…")
            seenGloss = await claudeGloss(plainSentence)
        } else if !hit.entries.isEmpty, let t = dict.example(for: hit.text) {
            ex = (t.zh, "", t.en)
        }
        if sentence.isEmpty && ex == nil, let first = e.first {
            progress("Writing an example sentence for \(hit.text)…")
            ex = await claudeExample(word: hit.text, pinyin: first.pinyin, meaning: first.defs.prefix(3).joined(separator: "; "),
                                     traditional: hit.text == first.trad && first.trad != first.simp)
        }
        if let cur = ex, cur.py.isEmpty, let g = await claudeGloss(cur.zh) { ex = (cur.zh, g.py, cur.en) }
        let exZh = ex?.zh ?? ""

        // Audio: synthesize off the main thread, then hand files to Anki's media folder.
        progress("Generating audio for \(hit.text)…")
        let word = hit.text
        let (wPath, sPath, ePath) = await Task.detached(priority: .userInitiated) { () -> (String?, String?, String?) in
            (synthesize(word, name: "w_" + stableID(word)),
             plainSentence.isEmpty ? nil : synthesize(plainSentence, name: "s_" + stableID(plainSentence)),
             exZh.isEmpty ? nil : synthesize(exZh, name: "e_" + stableID(exZh)))
        }.value
        func store(_ path: String?) async -> String {
            guard let path else { return "" }
            let fname = "hanzilens_" + (path as NSString).lastPathComponent
            guard let stored = (try? await ankiCall("storeMediaFile", ["filename": fname, "path": path])) as? String else { return "" }
            try? FileManager.default.removeItem(atPath: path)
            return "[sound:\(stored)]"
        }
        let audio = await store(wPath), sentenceAudio = await store(sPath), exampleAudio = await store(ePath)

        let fields: [String: String] = [
            "Hanzi": hit.text,
            "Traditional": hit.text == simp && trad != simp ? trad : (hit.text == trad && simp != trad ? simp : ""),
            "Pinyin": e.count > 1 && Set(e.map { $0.pinyin.lowercased() }).count > 1
                ? e.prefix(4).map { $0.pinyin }.joined(separator: " / ") : (e.first?.pinyin ?? ""),
            "Meaning": meaning,
            "Sentence": sentence,
            "Characters": chars,
            "Audio": audio,
            "SentenceAudio": sentenceAudio,
            "Example": esc(exZh).replacingOccurrences(of: esc(hit.text), with: "<b>\(esc(hit.text))</b>"),
            "ExampleMeaning": esc(ex?.en ?? ""),
            "ExamplePinyin": esc(ex?.py ?? ""),
            "SentencePinyin": esc(seenGloss?.py ?? ""),
            "SentenceMeaning": esc(seenGloss?.en ?? ""),
            "ExampleAudio": exampleAudio,
        ]
        _ = try await ankiCall("addNote", ["note": [
            "deckName": ankiDeck, "modelName": ankiModel, "fields": fields,
            "tags": ["mined", "hanzilens"],
            "options": ["allowDuplicate": false, "duplicateScope": "deck"],
        ]])
        if audio.isEmpty { progress("Added \(hit.text), but audio generation failed") }
    }
}

if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--backfill-examples" {
    let ad = AppDelegate()
    ad.lang = .zh
    ad.zhDict.load(path: Bundle.main.path(forResource: "cedict", ofType: "txt") ?? "dict/cedict.txt")
    let sem = DispatchSemaphore(value: 0)
    Task {
        do { let n = try await ad.backfillExamples(log: { print($0) }); print("filled \(n)") } catch { print("error:", error.localizedDescription) }
        sem.signal()
    }
    sem.wait(); exit(0)
}
// HanziLens --update-templates: push the current card templates/CSS for both note types to Anki.
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--update-templates" {
    let ad = AppDelegate()
    let sem = DispatchSemaphore(value: 0)
    Task {
        do { try await ad.ensureDeckAndModel(); try await ad.ensureJaDeckAndModel(); print("updated") } catch { print("error:", error.localizedDescription) }
        sem.signal()
    }
    sem.wait(); exit(0)
}
// HanziLens --anki-test-ja <png> <x> <y>: look up the word at a point and add it to the Japanese deck (prints the note).
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--anki-test-ja" {
    let ad = AppDelegate()
    ad.lang = .ja
    ad.jaDict.load(path: Bundle.main.resourcePath ?? "dict")
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let anchor = CGPoint(x: Double(CommandLine.arguments[3])! / Double(img.width), y: 1 - Double(CommandLine.arguments[4])! / Double(img.height))
    let hit = try! recognize(handler: VNImageRequestHandler(cgImage: img), dict: ad.jaDict, aspect: CGFloat(img.width) / CGFloat(img.height), anchor: anchor)[0]
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            try await ad.addToAnki(hit, progress: { print("…", $0) })
            let ids = (try await ankiCall("findNotes", ["query": "deck:\"\(jaDeck)\" \"Expression:\(hit.headword)\""])) as? [Int] ?? []
            let info = (try await ankiCall("notesInfo", ["notes": ids])) as? [[String: Any]] ?? []
            for n in info {
                print("note", n["noteId"] ?? "")
                for (k, v) in (n["fields"] as? [String: [String: Any]] ?? [:]).sorted(by: { ($0.value["order"] as? Int ?? 0) < ($1.value["order"] as? Int ?? 0) }) {
                    print("  \(k): \(v["value"] ?? "")")
                }
            }
        } catch { print("error:", error.localizedDescription) }
        sem.signal()
    }
    sem.wait(); exit(0)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
