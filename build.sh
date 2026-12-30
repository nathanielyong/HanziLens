#!/bin/zsh
# Builds HanziLens.app and installs it to ~/Applications.
set -e
cd "$(dirname "$0")"
[[ -f dict/cedict.txt ]] || { mkdir -p dict; curl -sL https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz | gunzip > dict/cedict.txt; }
if [[ ! -f dict/readings.txt ]]; then
  T=$(mktemp -d); curl -sL -o "$T/u.zip" https://www.unicode.org/Public/UCD/latest/ucd/Unihan.zip
  unzip -q -o "$T/u.zip" Unihan_Readings.txt -d "$T"; python3 -I tools/make_readings.py "$T/Unihan_Readings.txt" dict/readings.txt; rm -rf "$T"
fi
if [[ ! -f dict/examples.tsv ]]; then  # Tatoeba example sentences (CC BY 2.0 FR)
  T=$(mktemp -d); B=https://downloads.tatoeba.org/exports/per_language
  for f in cmn/cmn_sentences.tsv eng/eng_sentences.tsv cmn/cmn-eng_links.tsv; do curl -sL --retry 3 "$B/$f.bz2" | bunzip2 > "$T/$(basename $f)"; done
  python3 -I tools/make_examples.py "$T/cmn_sentences.tsv" "$T/eng_sentences.tsv" "$T/cmn-eng_links.tsv" dict/examples.tsv; rm -rf "$T"
fi
if [[ ! -f dict/ja_index.tsv || ! -f dict/ja_entries.tsv || ! -f dict/ja_examples.tsv ]]; then  # Japanese: JMdict + KANJIDIC2 (EDRDG, CC BY-SA), Kanjium pitch, Tatoeba
  T=$(mktemp -d); B=https://downloads.tatoeba.org/exports/per_language
  curl -sSfL --retry 3 -o "$T/JMdict_e.gz" http://ftp.edrdg.org/pub/Nihongo/JMdict_e.gz
  curl -sSfL --retry 3 -o "$T/kanjidic2.xml.gz" http://www.edrdg.org/kanjidic/kanjidic2.xml.gz
  curl -sSfL --retry 3 -o "$T/accents.txt" https://raw.githubusercontent.com/mifunetoshiro/kanjium/master/data/source_files/raw/accents.txt
  curl -sSfL --retry 3 -o "$T/jpdb.zip" https://github.com/MarvNC/jpdb-freq-list/releases/download/2022-05-09/Freq.JPDB_2022-05-10T03_27_02.930Z.zip; mkdir "$T/jpdb"; unzip -q "$T/jpdb.zip" -d "$T/jpdb"
  python3 -I tools/make_ja.py "$T/JMdict_e.gz" "$T/kanjidic2.xml.gz" "$T/accents.txt" dict "$T/jpdb"
  for f in jpn/jpn_sentences.tsv eng/eng_sentences.tsv jpn/jpn-eng_links.tsv; do curl -sL --retry 3 "$B/$f.bz2" | bunzip2 > "$T/$(basename $f)"; done
  python3 -I tools/make_examples.py "$T/jpn_sentences.tsv" "$T/eng_sentences.tsv" "$T/jpn-eng_links.tsv" dict/ja_examples.tsv; rm -rf "$T"
fi
# Neural TTS for Anki audio (falls back to macOS `say` if missing)
[[ -x .venv/bin/edge-tts ]] || { python3 -m venv .venv && .venv/bin/pip install -q edge-tts; }
APP=build/HanziLens.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/main.swift Sources/Japanese.swift -o "$APP/Contents/MacOS/HanziLens"
cp dict/cedict.txt dict/readings.txt dict/examples.tsv dict/ja_entries.tsv dict/ja_index.tsv dict/ja_kanji.tsv dict/ja_examples.tsv "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.hanzilens</string>
<key>CFBundleName</key><string>HanziLens</string>
<key>CFBundleExecutable</key><string>HanziLens</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
# Sign with a stable local identity so macOS's Screen Recording grant survives rebuilds
# (ad-hoc signatures change every build, which makes macOS re-ask for permission).
ID=$(security find-identity -p codesigning | awk '/"HanziLens Local Signing"/ {print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
mkdir -p ~/Applications
rm -rf ~/Applications/HanziLens.app && cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/HanziLens.app"
