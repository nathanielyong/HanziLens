# Usage: python3 -I make_examples.py cmn_sentences.tsv eng_sentences.tsv cmn-eng_links.tsv out.tsv
# Emits "中文句子<TAB>English translation" pairs from Tatoeba (CC BY 2.0 FR).
import sys
cmn_path, eng_path, links_path, out_path = sys.argv[1:5]
cmn = {}
for line in open(cmn_path, encoding="utf-8"):
    p = line.rstrip("\n").split("\t")
    if len(p) >= 3 and 4 <= len(p[2]) <= 30:
        cmn[p[0]] = p[2]
want = set()
pairs = {}
for line in open(links_path, encoding="utf-8"):
    p = line.split()
    if len(p) >= 2 and p[0] in cmn and p[0] not in pairs:
        pairs[p[0]] = p[1]
        want.add(p[1])
eng = {}
for line in open(eng_path, encoding="utf-8"):
    p = line.rstrip("\n").split("\t")
    if len(p) >= 3 and p[0] in want:
        eng[p[0]] = p[2]
seen = set()
with open(out_path, "w", encoding="utf-8") as f:
    for cid, eid in pairs.items():
        zh, en = cmn[cid].strip(), eng.get(eid, "").strip()
        if not en or zh in seen or "\t" in zh + en:
            continue
        seen.add(zh)
        f.write(f"{zh}\t{en}\n")
