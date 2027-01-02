# HanziLens

Look up Chinese and Japanese words anywhere on your Mac, including in images and video subtitles. HanziLens runs in the menu bar and uses on-device text recognition to show readings and English definitions. You can also turn a word and its surrounding sentence into an Anki card.

## Screenshots

| Chinese screen scan | Japanese live subtitles |
| --- | --- |
| ![Pinyin above each word with the definition of 公园 (park) pinned below the sentence](docs/screenshots/chinese-scan.png) | ![A pinned lookup for 図書館 (library) showing the reading and pitch accent above a sample subtitle](docs/screenshots/japanese-subtitles.png) |
| Press **⌥D** to see pinyin, then pin a word to read it in context. | Press **⌥S** to follow subtitles, then **Shift** to keep a definition open. |

## Build and install

You'll need an Apple silicon Mac running macOS 14 or later, Xcode Command Line Tools (for Git and Swift), Python 3, and an internet connection for the first build.

```sh
mkdir -p ~/apps
git clone https://github.com/nathanielyong/HanziLens.git ~/apps/hanzi-lens
cd ~/apps/hanzi-lens
./build.sh
open ~/Applications/HanziLens.app
```

The script downloads dictionary data, builds local indexes, sets up speech synthesis, and installs the app in `~/Applications`. Running it again replaces the installed copy. The clone path above lets the app find the speech tool in the project's virtual environment.

On first launch, grant HanziLens **Screen Recording** access in **System Settings → Privacy & Security**. Quit and reopen the app if macOS prompts you to do so.

## Try your first lookup

1. Open a page with Chinese or Japanese text. Choose the matching language from the HanziLens menu.
2. Press **⌥D** (Option-D) to scan the screen. Hover over a word to see its reading and definition.
3. Click the word or press **Shift** to pin the definition. Click **▶ Play (S)** or press **S** to hear the word. Press **C** to copy the word, readings, and definitions.
4. Press **Esc** to unpin, then **Esc** again to close the scan.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌥A | Switch between Chinese and Japanese |
| ⌥D | Toggle the full-screen scan |
| ⌥X | Toggle Shift lookup. Point at a word and press Shift to look it up |
| ⌥S | Start or stop live subtitle recognition |
| ⌥⇧S | Choose a new subtitle area |

For video, select the subtitle area with **⌥⇧S**. Hover over a word and press **Shift** to keep its definition open as the subtitles change.

| With a word selected | Action |
| --- | --- |
| S | Play or replay the selected word in Mandarin or Japanese |
| A | Add the word to Anki |
| 1–9 | Add the corresponding numbered match from the popup |
| C | Copy the dictionary entry |
| Q | Open MDBG for Chinese or Jisho for Japanese |
| W | Open Wiktionary |
| J / K | Scroll the definition down / up |
| R or P | Toggle readings in the scan overlay |

## Optional Anki integration

Install [Anki](https://apps.ankiweb.net/) and the [AnkiConnect add-on](https://ankiweb.net/shared/info/2055492159). Restart Anki and leave it running while adding cards. HanziLens connects to `127.0.0.1:8765` and creates the decks `Mandarin: HanziLens` and `Japanese: Mined` as needed.

Cards can include the sentence you saw, an example sentence, readings, definitions, and audio. The menu command **Fill in missing examples and pinyin in Anki** updates existing notes in the Chinese deck.

## Privacy and network use

Screen recognition and dictionary lookups run locally. After installation, you can look up words offline without an API key.

- **Popup pronunciation** — Play uses the local macOS speech voice for Mandarin or Japanese. In Shift lookup, each shorter match has its own Play button.
- **Anki audio** — When making cards, HanziLens tries `edge-tts`, which sends the text to an online speech service. It falls back to the macOS `say` command.
- **Claude** — If an Anthropic API key is available, card creation and backfilling can send words, definitions, or sentences from the screen or Anki to Anthropic for readings, translations, and examples. API charges may apply. HanziLens checks `ANTHROPIC_API_KEY`, then `~/.config/hanzi-lens/api_key`, then `~/.config/puffer-lens/api_key`.
- **External dictionaries** — Q and W open the selected word in your browser.

## Language data

[build.sh](build.sh) downloads CC-CEDICT and Unihan for Chinese, JMdict, KANJIDIC2, Kanjium pitch accents, and JPDB frequency data for Japanese, and Tatoeba example sentences for both languages. The [Python tools](tools/) prepare the local data files. Generated dictionaries and the compiled app are excluded from Git.
