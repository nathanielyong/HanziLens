import Foundation

// ===== Japanese: JMdict + deinflection + furigana + pitch =====

enum Lang: String { case zh, ja }

func isKana(_ c: Character) -> Bool {
    guard let v = c.unicodeScalars.first?.value else { return false }
    return (0x3041...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) || (0xFF66...0xFF9F).contains(v)
}

/// Characters that can be part of a dictionary word: hanzi/kanji, kana, and the kanji repeat mark 々.
func isWordChar(_ c: Character) -> Bool {
    if isCJK(c) || isKana(c) { return true }
    guard let v = c.unicodeScalars.first?.value else { return false }
    return v == 0x3005 || v == 0x3006   // 々 〆
}

func hiragana(_ s: String) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.map { u in
        (0x30A1...0x30F6).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u
    }))
}

/// Morae: small ゃゅょ etc. attach to the previous kana.
func morae(_ s: String) -> [String] {
    let small: Set<Character> = ["ゃ", "ゅ", "ょ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゎ", "ャ", "ュ", "ョ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ヮ"]
    var out: [String] = []
    for c in s { if small.contains(c), !out.isEmpty { out[out.count - 1].append(c) } else { out.append(String(c)) } }
    return out
}

/// Reading with a pitch mark: downstep "ꜜ" after mora n (たべꜜる), "￣" for flat (heiban, 0).
func pitchReading(_ reading: String, _ pitch: String) -> String {
    guard let n = pitch.split(separator: ",").first.flatMap({ Int($0) }) else { return reading }
    let m = morae(reading)
    if n == 0 { return reading + "￣" }
    guard n <= m.count else { return reading }
    return m[..<n].joined() + "ꜜ" + m[n...].joined()
}

/// Anki furigana for a word: 食べる + たべる → "食[た]べる". Kana runs in the word anchor the split.
func furigana(_ word: String, _ reading: String) -> String {
    guard word.contains(where: { !isKana($0) }) else { return word }
    var runs: [(String, Bool)] = []   // (text, isKanaRun)
    for c in word {
        let k = isKana(c)
        if let last = runs.last, last.1 == k { runs[runs.count - 1].0.append(c) } else { runs.append((String(c), k)) }
    }
    let pattern = "^" + runs.map { $0.1 ? NSRegularExpression.escapedPattern(for: hiragana($0.0)) : "(.+?)" }.joined() + "$"
    let r = hiragana(reading)
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: r, range: NSRange(r.startIndex..., in: r)) else { return "\(word)[\(reading)]" }
    var out = "", g = 1
    for (i, run) in runs.enumerated() {
        if run.1 { out += run.0; continue }
        let rd = (r as NSString).substring(with: m.range(at: g)); g += 1
        out += (i > 0 ? " " : "") + "\(run.0)[\(rd)]"
    }
    return out
}

// ----- Deinflection (Yomitan-style rules) -----
// A rule turns a form ending in `from` into one ending in `to`. `req` is the class the current form must have
// (nil = only the text as seen on screen); `out` is the class of the result (v1 v5 vs vk adj te).
struct DeRule { let from: String; let to: String; let req: String?; let out: String; let reason: String }

let jaRules: [Character: [DeRule]] = {
    var rules: [DeRule] = []
    func add(_ from: String, _ to: String, _ req: String?, _ out: String, _ reason: String) {
        rules.append(DeRule(from: from, to: to, req: req, out: out, reason: reason))
    }
    let polite: [(String, String)] = [("ます", "polite"), ("ません", "polite negative"), ("ました", "polite past"),
                                      ("ませんでした", "polite past negative"), ("ましょう", "polite volitional"), ("まして", "polite te-form"),
                                      ("ませんか", "polite invitation")]
    // Godan rows: dictionary ending, a/i/e/o stems, te, ta
    let rows: [(String, String, String, String, String, String, String)] = [
        ("う", "わ", "い", "え", "お", "って", "った"), ("く", "か", "き", "け", "こ", "いて", "いた"),
        ("ぐ", "が", "ぎ", "げ", "ご", "いで", "いだ"), ("す", "さ", "し", "せ", "そ", "して", "した"),
        ("つ", "た", "ち", "て", "と", "って", "った"), ("ぬ", "な", "に", "ね", "の", "んで", "んだ"),
        ("ぶ", "ば", "び", "べ", "ぼ", "んで", "んだ"), ("む", "ま", "み", "め", "も", "んで", "んだ"),
        ("る", "ら", "り", "れ", "ろ", "って", "った")]
    for (u, a, i, e, o, te, ta) in rows {
        for (p, why) in polite { add(i + p, u, nil, "v5", why) }
        add(ta, u, nil, "v5", "past"); add(ta + "ら", u, nil, "v5", "conditional"); add(ta + "り", u, nil, "v5", "-tari")
        add(te, u, "te", "v5", "te-form")
        add(a + "ない", u, "adj", "v5", "negative"); add(a + "ず", u, nil, "v5", "negative (-zu)"); add(a + "ずに", u, nil, "v5", "without doing")
        add(a + "ぬ", u, nil, "v5", "negative (archaic)")
        add(a + "れる", u, "v1", "v5", "passive"); add(a + "せる", u, "v1", "v5", "causative"); add(a + "す", u, "v5", "v5", "causative")
        add(a + "される", u, "v1", "v5", "causative passive"); add(a + "せられる", u, "v1", "v5", "causative passive")
        add(e + "る", u, "v1", "v5", "potential"); add(e + "ば", u, nil, "v5", "conditional"); add(e, u, nil, "v5", "imperative")
        add(o + "う", u, nil, "v5", "volitional")
        add(i + "たい", u, "adj", "v5", "want to"); add(i + "なさい", u, nil, "v5", "polite command"); add(i + "ながら", u, nil, "v5", "while")
        add(i + "そう", u, nil, "v5", "looks like"); add(i + "すぎる", u, "v1", "v5", "too much"); add(i + "やすい", u, "adj", "v5", "easy to")
        add(i + "にくい", u, "adj", "v5", "hard to"); add(i, u, nil, "v5", "masu stem")
    }
    for (pre, base) in [("行", "行く"), ("い", "いく")] {   // 行く: 行って / 行った
        add(pre + "って", base, "te", "v5", "te-form"); add(pre + "った", base, nil, "v5", "past")
        add(pre + "ったら", base, nil, "v5", "conditional"); add(pre + "ったり", base, nil, "v5", "-tari")
    }
    // Ichidan (食べる): stem + ending
    for (p, why) in polite { add(p, "る", nil, "v1", why) }
    for (f, req, why) in [("た", nil, "past"), ("たら", nil, "conditional"), ("たり", nil, "-tari"), ("て", "te", "te-form"),
                          ("ない", "adj", "negative"), ("ず", nil, "negative (-zu)"), ("ずに", nil, "without doing"),
                          ("られる", "v1", "passive / potential"), ("れる", "v1", "potential (colloquial)"),
                          ("させる", "v1", "causative"), ("させられる", "v1", "causative passive"), ("さす", "v5", "causative"),
                          ("よう", nil, "volitional"), ("ろ", nil, "imperative"), ("よ", nil, "imperative"),
                          ("れば", nil, "conditional"), ("たい", "adj", "want to"), ("なさい", nil, "polite command"),
                          ("ながら", nil, "while"), ("そう", nil, "looks like"), ("すぎる", "v1", "too much"),
                          ("やすい", "adj", "easy to"), ("にくい", "adj", "hard to")] as [(String, String?, String)] {
        add(f, "る", req, "v1", why)
    }
    // する
    for (p, why) in polite { add("し" + p, "する", nil, "vs", why) }
    for (f, req, why) in [("した", nil, "past"), ("したら", nil, "conditional"), ("したり", nil, "-tari"), ("して", "te", "te-form"),
                          ("しない", "adj", "negative"), ("せず", nil, "negative (-zu)"), ("せずに", nil, "without doing"),
                          ("される", "v1", "passive"), ("させる", "v1", "causative"), ("させられる", "v1", "causative passive"),
                          ("すれば", nil, "conditional"), ("しよう", nil, "volitional"), ("しろ", nil, "imperative"), ("せよ", nil, "imperative"),
                          ("したい", "adj", "want to"), ("しなさい", nil, "polite command"), ("しながら", nil, "while"),
                          ("しそう", nil, "looks like"), ("しすぎる", "v1", "too much"), ("し", nil, "masu stem")] as [(String, String?, String)] {
        add(f, "する", req, "vs", why)
    }
    // 来る / くる
    for (k, base) in [("来", "来る"), ("", "くる")] {
        let ki = k.isEmpty ? "き" : k, ko = k.isEmpty ? "こ" : k, ku = k.isEmpty ? "く" : k
        for (p, why) in polite { add(ki + p, base, nil, "vk", why) }
        for (f, req, why) in [(ki + "た", nil, "past"), (ki + "たら", nil, "conditional"), (ki + "て", "te", "te-form"),
                              (ko + "ない", "adj", "negative"), (ko + "ず", nil, "negative (-zu)"), (ku + "れば", nil, "conditional"),
                              (ko + "よう", nil, "volitional"), (ko + "い", nil, "imperative"), (ko + "られる", "v1", "passive / potential"),
                              (ko + "れる", "v1", "potential (colloquial)"), (ko + "させる", "v1", "causative"),
                              (ki + "たい", "adj", "want to"), (ki + "なさい", nil, "polite command"), (ki + "ながら", nil, "while"),
                              (ki + "そう", nil, "looks like")] as [(String, String?, String)] {
            add(f, base, req, "vk", why)
        }
    }
    // い-adjectives (also ない / たい forms, which inflect the same way)
    for (f, to, req, why) in [("かった", "い", nil, "past"), ("くない", "い", "adj", "negative"), ("くて", "い", nil, "te-form"),
                              ("ければ", "い", nil, "conditional"), ("かったら", "い", nil, "conditional"), ("く", "い", nil, "adverb"),
                              ("さ", "い", nil, "noun (-sa)"), ("そう", "い", nil, "looks like"), ("すぎる", "い", "v1", "too much"),
                              ("くなる", "い", "v5", "become"), ("かろう", "い", nil, "presumptive"), ("くありません", "い", nil, "polite negative"),
                              ("くありませんでした", "い", nil, "polite past negative"), ("よかった", "よい", nil, "past"),
                              ("よくない", "よい", "adj", "negative"), ("よくて", "よい", nil, "te-form"), ("よければ", "よい", nil, "conditional")]
            as [(String, String, String?, String)] {
        add(f, to, req, "adj", why)
    }
    // te-form auxiliaries: ている, ておく, てしまう, ちゃう…
    for (f, to, req, why) in [("ている", "て", "v1", "-te iru"), ("でいる", "で", "v1", "-te iru"), ("てる", "て", "v1", "-te iru"),
                              ("でる", "で", "v1", "-te iru"), ("ておく", "て", "v5", "-te oku"), ("でおく", "で", "v5", "-te oku"),
                              ("とく", "て", "v5", "-te oku"), ("どく", "で", "v5", "-te oku"), ("てしまう", "て", "v5", "-te shimau"),
                              ("でしまう", "で", "v5", "-te shimau"), ("ちゃう", "て", "v5", "-te shimau"), ("じゃう", "で", "v5", "-te shimau"),
                              ("てある", "て", "v5", "-te aru"), ("である", "で", "v5", "-te aru"), ("てください", "て", nil, "please"),
                              ("でください", "で", nil, "please"), ("てくる", "て", "vk", "-te kuru"), ("ていく", "て", "v5", "-te iku")]
            as [(String, String, String?, String)] {
        add(f, to, req, "te", why)
    }
    var byLast: [Character: [DeRule]] = [:]
    for r in rules { if let l = r.from.last { byLast[l, default: []].append(r) } }
    return byLast
}()

struct Deinflected { let term: String; let kind: String?; let reasons: [String] }

/// Every dictionary-form candidate for `s` (including `s` itself).
func deinflect(_ s: String) -> [Deinflected] {
    var out = [Deinflected(term: s, kind: nil, reasons: [])]
    var seen: Set<String> = ["\(s)|"]
    var i = 0
    while i < out.count && out.count < 200 {
        let cur = out[i]; i += 1
        guard cur.reasons.count < 6, let last = cur.term.last else { continue }
        for r in jaRules[last] ?? [] where cur.term.hasSuffix(r.from) {
            if let req = r.req { if let k = cur.kind, k != req { continue } } else if cur.kind != nil { continue }
            let t = String(cur.term.dropLast(r.from.count)) + r.to
            guard t.count >= 1, t != r.to || r.to.count > 1 else { continue }   // keep する/くる/いく, drop bare endings like る
            let key = "\(t)|\(r.out)"
            if seen.insert(key).inserted { out.append(Deinflected(term: t, kind: r.out, reasons: cur.reasons + [r.reason])) }
        }
    }
    return out
}

// ----- JMdict-backed dictionary with the same interface as CEDict -----
final class JMDict: CEDict {
    override var lang: Lang { .ja }
    var kanji: [Character: (on: String, kun: String, meaning: String)] = [:]
    var surfaceMax = 16
    // Lazy index (built by tools/make_ja.py): key → line numbers in ja_entries.tsv; entries parsed on first use.
    private var entryData = Data(), entryStarts: [Int32] = []
    private var keys: [String: [Int32]] = [:]
    private var cache: [Int32: Entry] = [:]
    private let lock = NSLock()
    private var exampleIndexReady = false

    override func load(path dir: String) {
        func file(_ n: String) -> String { (dir as NSString).appendingPathComponent(n) }
        // Entries: remember where each line starts.
        if let d = FileManager.default.contents(atPath: file("ja_entries.tsv")) {
            var starts: [Int32] = [0]
            starts.reserveCapacity(320_000)
            d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                for (i, c) in b.enumerated() where c == 0x0A { starts.append(Int32(i + 1)) }
            }
            entryData = d; entryStarts = starts
        }
        // Index: key <TAB> ids
        if let d = FileManager.default.contents(atPath: file("ja_index.tsv")) {
            var k: [String: [Int32]] = [:]
            k.reserveCapacity(450_000)
            d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                let p = b.bindMemory(to: UInt8.self)
                var i = 0
                let n = p.count
                while i < n {
                    var tab = i
                    while tab < n && p[tab] != 0x09 && p[tab] != 0x0A { tab += 1 }
                    guard tab < n, p[tab] == 0x09 else { i = tab + 1; continue }
                    let key = String(decoding: UnsafeBufferPointer(rebasing: p[i..<tab]), as: UTF8.self)
                    var ids: [Int32] = [], v: Int32 = 0, j = tab + 1
                    while j < n && p[j] != 0x0A {
                        if p[j] == 0x2C { ids.append(v); v = 0 } else { v = v * 10 + Int32(p[j] - 0x30) }
                        j += 1
                    }
                    ids.append(v)
                    k[key] = ids
                    i = j + 1
                }
            }
            keys = k
        }
        maxLen = 16
        if let t = try? String(contentsOfFile: file("ja_kanji.tsv"), encoding: .utf8) {
            var k: [Character: (on: String, kun: String, meaning: String)] = [:]
            t.enumerateLines { l, _ in
                let p = l.split(separator: "\t", omittingEmptySubsequences: false)
                if p.count == 4, let c = p[0].first { k[c] = (String(p[1]), String(p[2]), String(p[3])) }
            }
            kanji = k
        }
        if let et = try? String(contentsOfFile: file("ja_examples.tsv"), encoding: .utf8) {
            var ex: [(zh: String, en: String)] = []
            ex.reserveCapacity(230_000)
            et.enumerateLines { line, _ in
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2 { ex.append((String(parts[0]), String(parts[1]))) }
            }
            examples = ex
        }
        loaded = true
        // The example index isn't needed for lookups: build it afterwards.
        DispatchQueue.global(qos: .utility).async {
            var index: [Character: [Int32]] = [:]
            for (i, e) in self.examples.enumerated() { for c in Set(e.zh) where isCJK(c) { index[c, default: []].append(Int32(i)) } }
            self.lock.lock(); self.exampleIndex = index; self.exampleIndexReady = true; self.lock.unlock()
        }
    }

    private func entry(_ id: Int32) -> Entry? {
        if let e = cache[id] { return e }
        let i = Int(id)
        guard i + 1 < entryStarts.count else { return nil }
        let line = String(decoding: entryData[Int(entryStarts[i])..<Int(entryStarts[i + 1]) - 1], as: UTF8.self)
        let p = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard p.count == 7 else { return nil }
        var defs: [String] = [], labels: [String] = []
        for s in p[6].split(separator: "\u{1f}") {
            let lg = s.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard lg.count == 2 else { continue }
            labels.append(String(lg[0])); defs.append(String(lg[1]))
        }
        var e = Entry(trad: String(p[2]), simp: String(p[0]), pinyin: String(p[1]), defs: defs)
        e.labels = labels; e.kinds = Set(p[3].split(separator: ",").map(String.init)); e.pitch = String(p[4]); e.rank = Int(p[5]) ?? Int.max
        cache[id] = e
        return e
    }

    /// Entries for a dictionary form, most common first.
    func lookup(_ term: String) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return (keys[term] ?? []).compactMap(entry)
    }

    /// Longest-first matches at `i`, each surface length once; inflected forms map to their dictionary form.
    override func matches(_ chars: [Character], _ i: Int) -> [Match] {
        var out: [Match] = []
        guard i < chars.count, isWordChar(chars[i]) else { return out }
        var end = i
        while end < chars.count && end - i < surfaceMax && isWordChar(chars[end]) { end += 1 }
        for L in stride(from: end - i, through: 1, by: -1) {
            let surface = String(chars[i..<i + L])
            var found: [(e: Entry, d: Deinflected)] = [], seen = Set<String>()
            for d in deinflect(surface) where d.kind != "te" {   // te-forms are steps on the way, not dictionary forms
                var es = lookup(d.term).filter { e in d.kind.map { e.kinds.contains($0) } ?? true }
                if es.isEmpty, d.kind == "vs", d.term.hasSuffix("する"), d.term.count > 2 {   // 勉強した → 勉強 (suru noun)
                    es = lookup(String(d.term.dropLast(2))).filter { $0.kinds.contains("vsn") }
                }
                for e in es where seen.insert(e.simp + "|" + e.pinyin).inserted { found.append((e, d)) }
            }
            guard !found.isEmpty else { continue }
            // Most common first (行った: 行く before 行う; いた: いる before 板), each inflection step counting against
            // a reading (かける: 掛ける before 書く + potential).
            func score(_ x: (e: Entry, d: Deinflected)) -> Double { Double(x.e.rank) * (1 + 0.5 * Double(x.d.reasons.count)) }
            let order = found.enumerated().sorted { (score($0.element), $0.offset) < (score($1.element), $1.offset) }.map { $0.element }
            let top = order[0]
            let note = top.d.reasons.isEmpty ? "" : "\(top.e.simp) ← " + top.d.reasons.reversed().joined(separator: " ← ")
            out.append(Match(len: L, entries: order.prefix(8).map { $0.e }, base: top.d.term, note: note))
        }
        return out
    }

    override func charInfo(_ c: Character) -> (reading: String, meaning: String)? {
        guard let k = kanji[c] else { return nil }
        return ([k.on, k.kun].filter { !$0.isEmpty }.joined(separator: " / "), k.meaning.split(separator: ";").prefix(4).joined(separator: ";"))
    }

    /// Reading of the text as it appears on screen (inflected), for the labels above words.
    override func surfaceReading(_ surface: String, _ m: Match) -> String {
        guard surface.contains(where: { !isKana($0) }), let e = m.entries.first else { return "" }
        let b = Array(m.base), s = Array(surface)
        var k = 0
        while k < b.count && k < s.count && b[k] == s[k] { k += 1 }
        let tailB = hiragana(String(b[k...])), tailS = hiragana(String(s[k...]))
        let r = hiragana(e.pinyin)
        if m.base == "来る", let i = s.firstIndex(of: "来") {   // irregular: 来る くる, 来ない こない, 来ます きます
            let next = i + 1 < s.count ? s[i + 1] : "る"
            let k = "るれ".contains(next) ? "く" : "なよらさいず".contains(next) ? "こ" : "き"
            return hiragana(String(s[..<i])) + k + hiragana(String(s[(i + 1)...]))
        }
        if m.base.hasSuffix("する") && !e.simp.hasSuffix("する") {   // suru noun: 勉強した → べんきょうした
            return r + hiragana(String(s.dropFirst(e.simp.count)))
        }
        guard r.hasSuffix(tailB) else { return r }
        return String(r.dropLast(tailB.count)) + tailS
    }

    override func isTraditional(_ s: String) -> Bool { false }

    /// Example: a natural-length sentence containing the word; verbs/adjectives match on their stem.
    override func example(for word: String) -> (zh: String, en: String)? {
        guard let e = lookup(word).first else { return nil }
        let inflects = !e.kinds.isDisjoint(with: ["v1", "v5", "vs", "vk", "adj"])
        let key = inflects && word.count > 1 && word.last.map(isKana) == true ? String(word.dropLast()) : word
        guard key.contains(where: isCJK) || key.count >= 2 else { return nil }
        lock.lock(); let ready = exampleIndexReady; lock.unlock()
        let pool = ready ? key.compactMap { exampleIndex[$0] }.min { $0.count < $1.count } : nil
        let cands = (pool ?? Array(0..<Int32(min(examples.count, 50_000)))).lazy.map { self.examples[Int($0)] }.filter { $0.zh.contains(key) }
        return cands.prefix(400).min { abs($0.zh.count - 16) < abs($1.zh.count - 16) }
    }
}

// ===== Japanese Anki deck =====
let jaDeck = "Japanese: Mined"
let jaModel = "HanziLens Japanese"
let jaFields = ["Expression", "Reading", "Furigana", "Pitch", "Meaning", "Sentence", "SentenceFurigana", "SentenceMeaning",
                "Kanji", "Audio", "SentenceAudio", "Example", "ExampleFurigana", "ExampleMeaning", "ExampleAudio"]
let jaCSS = ankiCSS.replacingOccurrences(of: "\"PingFang SC\"", with: "\"Hiragino Sans\", \"Hiragino Kaku Gothic ProN\"") + """

.furi { font-size: 30px; margin-top: 8px; }
.furi rt { font-size: 13px; color: #e8590c; }
.pitch { font-size: 18px; color: #888; }
.sent ruby rt, .ex ruby rt { font-size: 11px; color: #888; }
"""
let jaFront = """
<div class="hz">{{Expression}}</div>
"""
let jaBack = """
{{FrontSide}}<hr id=answer>
<div class="furi">{{furigana:Furigana}}</div>
{{#Pitch}}<div class="pitch">{{Pitch}}</div>{{/Pitch}}
{{Audio}}
<div class="mean">{{Meaning}}</div>
{{#Sentence}}<div class="label">Seen in</div><div class="sent">{{Sentence}}</div>{{SentenceAudio}}
<div class="sent spoiler" onclick="this.classList.toggle('shown')">{{furigana:SentenceFurigana}}</div>
<div class="exen spoiler" onclick="this.classList.toggle('shown')">{{SentenceMeaning}}</div>{{/Sentence}}
{{#Example}}<div class="label">Example</div><div class="ex">{{Example}}</div>{{ExampleAudio}}
<div class="ex spoiler" onclick="this.classList.toggle('shown')">{{furigana:ExampleFurigana}}</div>
<div class="exen spoiler" onclick="this.classList.toggle('shown')">{{ExampleMeaning}}</div>{{/Example}}
{{#Kanji}}<div class="chars">{{Kanji}}</div>{{/Kanji}}
<div class="links"><a href="https://jisho.org/search/{{text:Expression}}">Jisho ↗</a>\
<a href="https://en.wiktionary.org/wiki/{{text:Expression}}#Japanese">Wiktionary ↗</a></div>
"""

let furiganaStyle = """
Furigana format (Anki): write the sentence exactly as given, and after every word that contains kanji put its \
reading in hiragana in square brackets, with a space before that word unless it starts the sentence; kana stay \
as they are. Example: 今日[きょう]は 天気[てんき]がいいので、 散歩[さんぽ]に 行[い]きました。 \
Use the reading the word has in this sentence.
"""

/// Furigana (readings chosen from context) and an English translation for a Japanese sentence.
func claudeGlossJa(_ sentence: String) async -> (furi: String, en: String)? {
    let system = """
    You add readings and translations to Japanese sentences on a learner's flashcards. The sentence may come \
    from screen text recognition, so it can be a fragment; gloss it as written.
    \(furiganaStyle)
    Output exactly two lines: the sentence in that furigana format, then a natural English translation. Nothing else.
    """
    guard let text = await claudeText(system: system, user: sentence) else { return nil }
    let lines = nonEmptyLines(text)
    guard lines.count >= 2 else { return nil }
    let furi = lines[0]
    // Sanity check: stripping the readings must give back the sentence.
    let stripped = furi.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression).replacingOccurrences(of: " ", with: "")
    guard stripped == sentence.replacingOccurrences(of: " ", with: "") || !sentence.contains(where: isCJK) else {
        return (furi.contains("[") ? furi : "", lines[1])
    }
    return (furi, lines[1])
}

/// One natural example sentence using `word` (any conjugation), with furigana and English.
func claudeExampleJa(word: String, reading: String, meaning: String) async -> (jp: String, furi: String, en: String)? {
    let system = """
    You write example sentences for a Japanese learner's flashcards (intermediate, around JLPT N3).
    Given a word, write ONE natural sentence a native speaker would actually say in everyday life, 10 to 25 \
    characters long, that uses the word in the given meaning (conjugate it if natural). Keep the other words simple.
    \(furiganaStyle)
    Output exactly three lines: the Japanese sentence, the same sentence in that furigana format, then its English \
    translation. Nothing else.
    """
    guard let text = await claudeText(system: system, user: "Word: \(word)\nReading: \(reading)\nMeaning: \(meaning)") else { return nil }
    let lines = nonEmptyLines(text)
    let stem = word.count > 1 && word.last.map(isKana) == true ? String(word.dropLast()) : word
    guard lines.count >= 3, lines[0] != "NONE", lines[0].contains(stem) else { return nil }
    return (lines[0], lines[1], lines[2])
}

extension AppDelegate {
    var deck: String { lang == .ja ? jaDeck : ankiDeck }

    func ensureJaDeckAndModel() async throws {
        let decks = (try await ankiCall("deckNames")) as? [String] ?? []
        if !decks.contains(jaDeck) {
            _ = try await ankiCall("createDeck", ["deck": jaDeck])
            // Same options preset as the Chinese mining deck.
            if let cfg = (try? await ankiCall("getDeckConfig", ["deck": ankiDeck])) as? [String: Any], let id = cfg["id"] {
                _ = try? await ankiCall("setDeckConfigId", ["decks": [jaDeck], "configId": id])
            }
        }
        let models = (try await ankiCall("modelNames")) as? [String] ?? []
        if !models.contains(jaModel) {
            _ = try await ankiCall("createModel", [
                "modelName": jaModel, "inOrderFields": jaFields, "css": jaCSS,
                "cardTemplates": [["Name": "Recognition", "Front": jaFront, "Back": jaBack]],
            ])
        } else if !jaModelChecked {
            let have = (try await ankiCall("modelFieldNames", ["modelName": jaModel])) as? [String] ?? []
            var count = have.count
            for f in jaFields where !have.contains(f) {
                _ = try await ankiCall("modelFieldAdd", ["modelName": jaModel, "fieldName": f, "index": count]); count += 1
            }
            _ = try await ankiCall("updateModelTemplates", ["model": ["name": jaModel,
                "templates": ["Recognition": ["Front": jaFront, "Back": jaBack]]]])
            _ = try await ankiCall("updateModelStyling", ["model": ["name": jaModel, "css": jaCSS]])
        }
        jaModelChecked = true
    }

    func addToAnkiJa(_ hit: WordHit, progress: @escaping (String) -> Void) async throws {
        try await ensureAnki()
        try await ensureJaDeckAndModel()
        let word = hit.headword
        let q = "deck:\"\(jaDeck)\" \"Expression:\(word)\""
        if !(((try await ankiCall("findNotes", ["query": q])) as? [Int] ?? []).isEmpty) { throw AnkiError.duplicate }

        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let e = hit.entries.filter { $0.simp == word }.isEmpty ? hit.entries : hit.entries.filter { $0.simp == word }
        let first = e.first
        let reading = first?.pinyin ?? ""
        func senses(_ x: Entry) -> String {
            x.defs.prefix(5).enumerated().map { "\($0.offset + 1). " + esc($0.element) }.joined(separator: "<br>")
        }
        let meaning = e.count <= 1 ? (first.map(senses) ?? "")
            : e.prefix(3).map { "<b>\($0.pinyin)</b><br>" + senses($0) }.joined(separator: "<br>")
        let readings = Array(NSOrderedSet(array: e.prefix(3).map { $0.pinyin })) as? [String] ?? [reading]
        let kanjiInfo = word.filter(isCJK).compactMap { c -> String? in
            guard let k = jaDict.charInfo(c) else { return nil }
            return "\(c) <b>\(esc(k.reading))</b> " + esc(k.meaning)
        }.joined(separator: "<br>")

        let sentence = hit.sentence.count > hit.text.count + 7 ? hit.sentence : ""
        let plainSentence = sentence.replacingOccurrences(of: "<b>", with: "").replacingOccurrences(of: "</b>", with: "")
        var seen: (furi: String, en: String)? = nil
        var ex: (jp: String, furi: String, en: String)? = nil
        if !sentence.isEmpty {
            progress("Adding readings for \(word)…")
            seen = await claudeGlossJa(plainSentence)
        } else if let t = jaDict.example(for: word) {
            ex = (t.zh, "", t.en)
        }
        if sentence.isEmpty && ex == nil, let f = first {
            progress("Writing an example sentence for \(word)…")
            ex = await claudeExampleJa(word: word, reading: f.pinyin, meaning: f.defs.prefix(3).joined(separator: "; "))
        }
        if let cur = ex, cur.furi.isEmpty, let g = await claudeGlossJa(cur.jp) { ex = (cur.jp, g.furi, cur.en) }
        let exJp = ex?.jp ?? ""

        progress("Generating audio for \(word)…")
        let (wPath, sPath, ePath) = await Task.detached(priority: .userInitiated) { () -> (String?, String?, String?) in
            (synthesize(word, name: "jw_" + stableID(word), lang: .ja),
             plainSentence.isEmpty ? nil : synthesize(plainSentence, name: "js_" + stableID(plainSentence), lang: .ja),
             exJp.isEmpty ? nil : synthesize(exJp, name: "je_" + stableID(exJp), lang: .ja))
        }.value
        func store(_ path: String?) async -> String {
            guard let path else { return "" }
            let fname = "hanzilens_" + (path as NSString).lastPathComponent
            guard let stored = (try? await ankiCall("storeMediaFile", ["filename": fname, "path": path])) as? String else { return "" }
            try? FileManager.default.removeItem(atPath: path)
            return "[sound:\(stored)]"
        }
        let audio = await store(wPath), sentenceAudio = await store(sPath), exampleAudio = await store(ePath)
        // Bold the word in the example (verbs/adjectives may be conjugated: bold the stem).
        let stem = word.count > 1 && word.last.map(isKana) == true && !exJp.contains(word) ? String(word.dropLast()) : word
        let fields: [String: String] = [
            "Expression": word,
            "Reading": readings.joined(separator: " / "),
            "Furigana": furigana(word, reading),
            "Pitch": first.map { $0.pitch.isEmpty ? "" : pitchReading($0.pinyin, $0.pitch) + "  [\($0.pitch)]" } ?? "",
            "Meaning": meaning,
            "Sentence": sentence,
            "SentenceFurigana": esc(seen?.furi ?? ""),
            "SentenceMeaning": esc(seen?.en ?? ""),
            "Kanji": kanjiInfo,
            "Audio": audio,
            "SentenceAudio": sentenceAudio,
            "Example": esc(exJp).replacingOccurrences(of: esc(stem), with: "<b>\(esc(stem))</b>"),
            "ExampleFurigana": esc(ex?.furi ?? ""),
            "ExampleMeaning": esc(ex?.en ?? ""),
            "ExampleAudio": exampleAudio,
        ]
        _ = try await ankiCall("addNote", ["note": [
            "deckName": jaDeck, "modelName": jaModel, "fields": fields,
            "tags": ["mined", "hanzilens", "japanese"],
            "options": ["allowDuplicate": false, "duplicateScope": "deck"],
        ]])
        if audio.isEmpty { progress("Added \(word), but audio generation failed") }
    }
}
