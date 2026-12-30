# Usage: python3 -I make_ja.py JMdict_e.gz kanjidic2.xml.gz accents.txt outdir
# Builds HanziLens's Japanese data:
#   ja_dict.tsv    one JMdict entry per line (EDRDG, CC BY-SA 4.0):
#                  forms <TAB> kana <TAB> priority <TAB> kinds <TAB> senses
#                  forms = "kanji=reading;..." (each written form with its usual reading), kana = "reading;..."
#                  kinds = deinflection classes (v1 v5 vs vk adj vsn), senses joined by \x1f, each "label|glosses"
#   ja_kanji.tsv   KANJIDIC2: kanji <TAB> on <TAB> kun <TAB> meanings
#   ja_pitch.tsv   Kanjium pitch accents: word <TAB> reading <TAB> downstep numbers
import gzip, re, sys, os
import xml.etree.ElementTree as ET

jm_path, kd_path, acc_path, out = sys.argv[1:5]

POS = {
    "n": "noun", "n-adv": "adverbial noun", "n-t": "temporal noun", "n-pref": "noun prefix", "n-suf": "noun suffix",
    "n-pr": "proper noun", "pn": "pronoun", "adv": "adverb", "adv-to": "adverb (to)", "adj-i": "i-adjective",
    "adj-ix": "i-adjective (yoi/ii)", "adj-na": "na-adjective", "adj-no": "no-adjective", "adj-pn": "pre-noun adjectival",
    "adj-t": "taru-adjective", "adj-f": "pre-noun", "adj-shiku": "shiku adjective (archaic)", "adj-ku": "ku adjective (archaic)",
    "adj-nari": "nari adjective (archaic)", "aux": "auxiliary", "aux-v": "auxiliary verb", "aux-adj": "auxiliary adjective",
    "conj": "conjunction", "cop": "copula", "ctr": "counter", "exp": "expression", "int": "interjection",
    "num": "numeric", "pref": "prefix", "suf": "suffix", "prt": "particle", "unc": "unclassified",
    "v1": "ichidan verb", "v1-s": "ichidan verb (kureru)", "vs": "suru verb", "vs-i": "suru verb", "vs-s": "suru verb",
    "vs-c": "su verb", "vk": "kuru verb", "vz": "zuru verb", "vi": "intransitive", "vt": "transitive",
    "vn": "nu verb (archaic)", "vr": "ru verb (archaic)", "v5r-i": "godan verb (irregular)", "v5k-s": "godan verb (iku/yuku)",
    "v5aru": "godan verb (-aru)", "v5u-s": "godan verb (special)",
}
MISC = {"uk": "usually kana", "yoji": "four-character idiom", "id": "idiom", "proverb": "proverb", "col": "colloquial",
        "sl": "slang", "hon": "honorific", "hum": "humble", "pol": "polite", "arch": "archaic", "obs": "obsolete",
        "vulg": "vulgar", "derog": "derogatory", "joc": "jocular", "fam": "familiar", "male": "male speech",
        "fem": "female speech", "on-mim": "onomatopoeia", "abbr": "abbreviation", "rare": "rare", "dated": "dated",
        "poet": "poetic", "form": "formal", "net-sl": "internet slang", "sens": "sensitive", "chn": "children's language",
        "yoji-": "four-character idiom", "quote": "quotation", "four-char-idiom": "four-character idiom"}

def kind(p):
    if p in ("v1", "v1-s"): return "v1"
    if p.startswith("v5"): return "v5"
    if p in ("vs-i", "vs-s"): return "vs"
    if p == "vs": return "vsn"          # noun that takes suru (勉強 → 勉強する)
    if p == "vk": return "vk"
    if p in ("adj-i", "adj-ix"): return "adj"
    return None

def pos_label(p):
    if p in POS: return POS[p]
    if p.startswith("v5"): return "godan verb"
    if p.startswith("v2") or p.startswith("v4"): return "verb (archaic)"
    return p

def prio(tags):
    s = 0
    for t in tags:
        if t in ("news1", "ichi1", "spec1", "gai1"): s = max(s, 100)
        elif t in ("news2", "ichi2", "spec2", "gai2"): s = max(s, 60)
        elif t.startswith("nf"):
            try: s = max(s, 100 - int(t[2:]))
            except ValueError: pass
    return s

# JMdict marks POS/misc with DTD entities (&v1;). Keep the short codes instead of the expanded text.
raw = gzip.open(jm_path, "rt", encoding="utf-8").read()
raw = re.sub(r"<!DOCTYPE.*?\]>", "", raw, flags=re.S)
raw = re.sub(r"&([\w-]+);", lambda m: m.group(0) if m.group(1) in ("amp", "lt", "gt", "quot", "apos") else m.group(1), raw)
root = ET.fromstring(raw)
del raw

def clean(s): return s.replace("\t", " ").replace("\n", " ").replace("\x1f", " ").replace("|", "/").strip()

n = 0
with open(os.path.join(out, "ja_dict.tsv"), "w", encoding="utf-8") as f:
    for e in root.iter("entry"):
        kebs, kp = [], []
        for k in e.findall("k_ele"):
            inf = [x.text for x in k.findall("ke_inf")]
            if any(i in ("sK", "oK", "iK", "io") for i in inf): continue   # search-only / irregular spellings
            kebs.append(k.findtext("keb")); kp += [x.text for x in k.findall("ke_pri")]
        rebs, restr, rp = [], {}, []
        for r in e.findall("r_ele"):
            inf = [x.text for x in r.findall("re_inf")]
            if any(i in ("sk", "ok") for i in inf): continue
            if r.find("re_nokanji") is not None: restr[r.findtext("reb")] = set()
            else:
                rs = [x.text for x in r.findall("re_restr")]
                if rs: restr[r.findtext("reb")] = set(rs)
            rebs.append(r.findtext("reb")); rp += [x.text for x in r.findall("re_pri")]
        if not rebs: continue
        forms = []
        for k in kebs:
            rd = next((r for r in rebs if r not in restr or k in restr[r]), rebs[0])
            forms.append(f"{clean(k)}={clean(rd)}")
        kinds, senses, last_pos, prev_label, uk = set(), [], [], None, False
        for s in e.findall("sense"):
            pos = [p.text for p in s.findall("pos")] or last_pos
            last_pos = pos
            misc = [m.text for m in s.findall("misc")]
            if "uk" in misc and not senses: uk = True
            for p in pos:
                k = kind(p)
                if k: kinds.add(k)
            glosses = [clean(g.text) for g in s.findall("gloss") if g.text]
            if not glosses: continue
            labels = [pos_label(p) for p in pos] + [MISC[m] for m in misc if m in MISC]
            label = ", ".join(dict.fromkeys(labels))
            senses.append(("" if label == prev_label else label) + "|" + "; ".join(glosses))
            prev_label = label
        if not senses: continue
        f.write("\t".join([";".join(forms), ";".join(clean(r) for r in rebs), str(prio(kp + rp) + (5 if uk else 0)),
                           ",".join(sorted(kinds)) + ("" if not uk else ",uk"), "\x1f".join(senses)]) + "\n")
        n += 1
print("ja_dict.tsv:", n, "entries")

kd = ET.parse(gzip.open(kd_path)).getroot()
m = 0
with open(os.path.join(out, "ja_kanji.tsv"), "w", encoding="utf-8") as f:
    for c in kd.iter("character"):
        lit = c.findtext("literal")
        rm = c.find("reading_meaning")
        if rm is None: continue
        on = [r.text for r in rm.iter("reading") if r.get("r_type") == "ja_on"]
        kun = [r.text for r in rm.iter("reading") if r.get("r_type") == "ja_kun"]
        means = [x.text for x in rm.iter("meaning") if x.get("m_lang") is None]
        if not means: continue
        f.write(f"{lit}\t{'、'.join(on)}\t{'、'.join(kun)}\t{'; '.join(means)}\n")
        m += 1
print("ja_kanji.tsv:", m, "kanji")

k = 0
with open(acc_path, encoding="utf-8") as src, open(os.path.join(out, "ja_pitch.tsv"), "w", encoding="utf-8") as f:
    for line in src:
        p = line.rstrip("\n").split("\t")
        if len(p) >= 3 and re.fullmatch(r"[\d,]+", p[2]):
            f.write(f"{p[0]}\t{p[1]}\t{p[2]}\n"); k += 1
print("ja_pitch.tsv:", k, "words")

# Optional 5th arg: JPDB frequency list (Yomitan term_meta_bank_*.json, from anime/novels/VNs).
# ja_freq.tsv: term <TAB> reading <TAB> rank as written <TAB> rank when written in kana (lower = more common)
if len(sys.argv) > 5:
    import json, glob
    best = {}
    for fn in glob.glob(os.path.join(sys.argv[5], "term_meta_bank_*.json")):
        for t, kind, d in json.load(open(fn, encoding="utf-8")):
            if kind != "freq": continue
            if "reading" in d: fr, rd = d["frequency"], d["reading"]
            else: fr, rd = d, t          # kana-only words (particles etc.) are listed without a reading
            if not isinstance(fr, dict) or "value" not in fr: continue
            kana = "㋕" in str(fr.get("displayValue", ""))
            key = (t, rd); cur = best.get(key, [None, None])
            i = 1 if kana else 0
            if cur[i] is None or fr["value"] < cur[i]: cur[i] = fr["value"]
            best[key] = cur
    with open(os.path.join(out, "ja_freq.tsv"), "w", encoding="utf-8") as f:
        for (t, r), (a, b) in best.items():
            f.write(f"{t}\t{r}\t{a or ''}\t{b or ''}\n")
    print("ja_freq.tsv:", len(best), "words")

# ----- Ready-to-load index for the app (so it doesn't rank 400k keys at startup) -----
# ja_entries.tsv: one line per (entry, headword, reading) as shown for some lookup key:
#   head <TAB> reading <TAB> other spellings <TAB> kinds <TAB> pitch <TAB> rank <TAB> senses
# ja_index.tsv:   key <TAB> comma-separated line numbers into ja_entries.tsv, most common first
pitch = {}
for line in open(os.path.join(out, "ja_pitch.tsv"), encoding="utf-8"):
    w, r, p = line.rstrip("\n").split("\t")
    pitch.setdefault((w, r), p)
freq = {}
fp = os.path.join(out, "ja_freq.tsv")
if os.path.exists(fp):
    for line in open(fp, encoding="utf-8"):
        t, r, a, b = line.rstrip("\n").split("\t")
        freq[(t, r)] = (int(a) if a else None, int(b) if b else None)

variants, vid, index = [], {}, {}
order = 0
for line in open(os.path.join(out, "ja_dict.tsv"), encoding="utf-8"):
    f0, f1, f2, f3, f4 = line.rstrip("\n").split("\t")
    forms = [tuple(x.split("=", 1)) for x in f0.split(";") if "=" in x]
    kana = [x for x in f1.split(";") if x]
    prio = int(f2)
    tags = set(x for x in f3.split(",") if x)
    uk = "uk" in tags
    kinds = ",".join(sorted(tags))
    def fallback(bonus): return 5_000_000 - (prio + bonus) * 10_000
    def variant(head, reading, rank):
        others = "、".join([k for k, _ in forms if k != head][:3])
        sp = [head, reading] + [k for k, r in forms if r == reading]
        p = next((pitch[(s, reading)] for s in sp if (s, reading) in pitch), "")
        key = (head, reading, f4)
        if key not in vid:
            vid[key] = len(variants)
            variants.append("\t".join([head, reading, others, kinds, p, str(rank), f4]))
        return vid[key]
    for k, r in forms:
        rank = (freq.get((k, r)) or (None, None))[0] or fallback(20)
        index.setdefault(k, []).append((rank, order, variant(k, r, rank)))
    for r in kana:
        head = r if (uk or not forms) else next((k for k, rr in forms if rr == r), forms[0][0])
        spell = [r] if not forms else list(set([k for k, rr in forms if rr == r] + ([head] if head != r else [])))
        ranks = [x for s in spell for x in (freq.get((s, r)) or (None, None)) if x]
        rank = min(ranks) if ranks else fallback(15 if (uk or not forms) else -30)
        index.setdefault(r, []).append((rank, order, variant(head, r, rank)))
    order += 1
with open(os.path.join(out, "ja_entries.tsv"), "w", encoding="utf-8") as f:
    f.write("\n".join(variants) + "\n")
with open(os.path.join(out, "ja_index.tsv"), "w", encoding="utf-8") as f:
    for k, v in index.items():
        seen, ids = set(), []
        for _, _, i in sorted(v):
            if i not in seen: seen.add(i); ids.append(str(i))
        f.write(f"{k}\t{','.join(ids)}\n")
print("ja_entries.tsv:", len(variants), "ja_index.tsv:", len(index))
