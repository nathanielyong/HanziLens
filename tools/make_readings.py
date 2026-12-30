# Usage: python3 -I make_readings.py Unihan_Readings.txt out.txt
# Emits "字<TAB>reading:count reading:count ..." ranked by real-world frequency
# (kHanyuPinlu counts; falls back to kMandarin order with synthetic counts).
import sys
pinlu, mand = {}, {}
for line in open(sys.argv[1], encoding="utf-8"):
    if line.startswith("#") or not line.strip():
        continue
    cp, field, val = line.rstrip("\n").split("\t")
    ch = chr(int(cp[2:], 16))
    if field == "kHanyuPinlu":
        pinlu[ch] = [(r.split("(")[0], int(r.split("(")[1].rstrip(")"))) for r in val.split()]
    elif field == "kMandarin":
        mand[ch] = [(r, 10 - i) for i, r in enumerate(val.split())]
with open(sys.argv[2], "w", encoding="utf-8") as f:
    for ch in sorted(set(pinlu) | set(mand)):
        rs = pinlu.get(ch) or mand[ch]
        f.write(ch + "\t" + " ".join(f"{r}:{n}" for r, n in rs) + "\n")
