<p align="center">
  <img src=".github/assets/icon.png" width="128" height="128" alt="Verso icon">
</p>

<h1 align="center">Verso</h1>

<p align="center">
  <strong>Your local AI study partner for macOS.</strong><br>
  <sub>formerly LernAssist</sub>
</p>

<p align="center">
  <a href="https://github.com/pyMoLt/Verso/releases/latest"><img src="https://img.shields.io/github/v/release/pyMoLt/Verso?label=download&color=6c5ce7" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-555" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-only-555" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6-f05138" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-555" alt="MIT license"></a>
</p>

<p align="center">
  <img src=".github/assets/overview.webp" width="860" alt="A chat in Verso with an interactive chart of a damped oscillation">
</p>

You are stuck on a slide, a formula or a diagram. Press `⌃⇧L`, drag a box around it and ask. Verso explains it, draws the chart, quizzes you on it and turns what you missed into flashcards that come back at the right time.

It talks to a language model **you** run: on your own Mac or on another machine in your network. Reading aloud and transcription happen on your Mac as well. There is no account, no subscription and no telemetry.

> **You know this app as LernAssist?** Verso is the same project under a new name. On the first launch it copies your chats, cards and settings. Your old data folder stays where it is.

## What it does

### Ask about anything on your screen

Take a screenshot, drop in a PDF, a Word file or a spreadsheet, or scan a page with your iPhone. Verso answers in the language of your question and at the level you choose: *Beginner*, *Detailed*, *Exam*, *Compact*, *Visual*, or with questions of its own in *Socratic* and *Tutor*.

If a picture helps, the model writes the code for it, runs it in a sandbox on your Mac and puts the chart or an interactive page right into the answer. You can ask it to change the chart, analyse a CSV file or write you a PDF.

<p align="center">
  <img src=".github/assets/chart.webp" width="420" alt="A chart of enzyme kinetics with a short explanation">
  <img src=".github/assets/quiz.webp" width="420" alt="Interactive quiz cards in the chat">
</p>

### Read along in any document

*New in 5.1.* Press `⌃⇧O` and a frame settles around the PDF, web page or slide in front of you. Verso reads it aloud, highlights the sentence and follows as you scroll. You keep scrolling and clicking in the document as usual.

Something unclear? Ask by typing or speaking, then let it carry on reading. Switch to *Mark* to select text or circle a figure. Every document keeps its own chat.

<p align="center">
  <img src=".github/assets/overlay.webp" width="860" alt="The overlay on top of a textbook page, with a question about a highlighted sentence">
</p>

### Keep what you learn

Chats sort themselves into **topics**. Each topic has a page with its cards, weak spots, study plan, glossary and mock exam.

- **Flashcards** from any answer with one click, scheduled with FSRS-5, including cloze and image cards. Export to Anki whenever you like.
- **Quizzes** in the chat. Wrong answers go to a mistake log you can practise from.
- **Study plans** up to your exam date, built from your chats and documents.
- **Mock exams** with a timer, grading and feedback.
- **Explain it back**: you explain a term in your own words, Verso tells you what is missing.

<p align="center">
  <img src=".github/assets/topic.webp" width="420" alt="Topic page with study plan, cards, weak spots and mock exam">
  <img src=".github/assets/review.webp" width="420" alt="Reviewing a flashcard">
</p>

### Listen and dictate

Read aloud works in German, English, Italian, Spanish and French, with the current sentence and word highlighted. Try the voices in the gallery and download the ones you like. Dictate your questions, or drop in a lecture recording and get a transcript with key points.

<p align="center">
  <img src=".github/assets/voices.webp" width="420" alt="Voice gallery in the settings">
  <img src=".github/assets/light.webp" width="420" alt="Topic page in light mode">
</p>

### Look things up

If you allow it, the model searches Wikipedia, PubMed, arXiv, Stack Exchange and your own SearXNG server, reads the pages and cites its sources. Each source can be turned off.

### Works with small models too

Large models work on their own: they plan, write files, run code and check the result. That is the **agentic** mode. For models of about 4 to 9 billion parameters there is a **guided** mode, in which Verso takes over the steps and asks the model for one thing at a time. **Text only** keeps it to plain explanations. You choose the mode in general and per model.

<details>
<summary><strong>More details</strong></summary>

<br>

- **Commands**: `/quiz`, `/case`, `/summary`, `/plan`, `/chart`, `/search`, `/verify` and more. Type `/` to see them all.
- **Menu bar**: an overview with your recent chats and due cards, and a mini window with the full chat.
- **Files per chat**: whatever the model creates stays with the chat and can be opened, saved, or turned into cards or a study plan.
- **Simplified interface**: just chat and screenshot, with every tool. Chats are saved or temporary.
- **Performance and energy**: decide how hard reading aloud, transcription and the other helper models work. Verso steps down on battery or when your Mac gets hot.
- **MCP servers** over stdio or HTTP connect your own tools.
- **Per-model settings**: thinking, sampling, context size, image input and template options, with presets for common model families.
- **Automatic repair** of broken formulas, diagrams, tables and tool calls, which helps with smaller models.
- **Speed display** with prompt processing, tokens per second and context use.
- **English and German** interface, light and dark, with adjustable colours, glass and text size.

</details>

## What you need

- A Mac with Apple Silicon and macOS 26 or newer.
- A model server. Verso works with:

| Server | Good to know |
|---|---|
| [**oMLX**](https://github.com/jundot/omlx) *(recommended)* | Fast on Apple Silicon, supports images, thinking budgets and reranking |
| **LM Studio** | Easy to set up, Verso can load and unload models |
| **Ollama** | Uses its native interface |
| **Any OpenAI-compatible server** | For example `llama.cpp`, `mlx-lm` or vLLM |

A model with image input helps with screenshots. Without one, Verso recognizes the text in the picture on your Mac and sends that.

## Install

1. Download the DMG or ZIP from [Releases](https://github.com/pyMoLt/Verso/releases/latest) and move **Verso** to your Applications folder.
2. The app is signed locally and not notarized by Apple, so macOS blocks the first launch. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run this in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Verso.app
   ```
3. The setup assistant connects your model server and shows which permissions are useful. You can skip every step and come back later.

## Privacy

| What | Where it goes |
|---|---|
| Chats, topics, cards, screenshots, settings | `~/Library/Application Support/Verso/` on your Mac |
| Passwords and API keys | The macOS Keychain |
| Your questions and attachments | Only to the model server you set up |
| Web research | Only to the sources you have turned on |
| Voice and speech models | Downloaded from Hugging Face when you choose them, then used offline |
| Microphone | Only while you dictate. The audio is turned into text on your Mac and not stored |
| Python code from the model | Runs in a sandbox without access to your personal files |

## Build from source

You need Xcode 26 or newer.

```bash
# Run the unit tests
xcodebuild test -project Verso.xcodeproj -scheme Verso \
  -only-testing:VersoTests \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" CODE_SIGN_STYLE=Manual

# Build the release ZIP and DMG, or install the app on this Mac
scripts/build-dist.sh --release
scripts/build-dist.sh --install
```

| Folder | Contents |
|---|---|
| `Verso/` | The app |
| `VersoTests/`, `VersoUITests/` | Tests |
| `Helpers/` | Prebuilt converter for Phonon voices |
| `tools/` | Generators for translations and the settings search |
| `design/`, `scripts/` | App icon and packaging |

## Versions

| Version | Highlights |
|---|---|
| **5.1** | Overlay on top of any document: read along, mark, ask by text or voice. Services in other apps |
| **5.0** | New name, topics, learning area, study plans, mock exams, files and tools per chat, guided mode for small models, reading aloud and transcription, MCP servers |
| **4.0** | New design, English and German, settings per model, interactive simulations, automatic repair |
| **3.0** | FSRS-5 flashcards, mistake log, slash commands, PDF export |
| **2.0** | Python sandbox, web research, live speed display, archive |
| **1.0** | Screenshots, streaming chat, formulas and diagrams |

Every version has its own branch. The [changelog](CHANGELOG.md) has the details.

## Credits and license

Verso is released under the [MIT License](LICENSE).

Speech on the Mac uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) and [xn-ptts](https://github.com/gradium-ai/xn-ptts) (MIT or Apache-2.0). Rerankers and background models run on [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) or Core ML, with tokenizers from [swift-transformers](https://github.com/huggingface/swift-transformers) (Apache-2.0). They are downloaded under their own licenses, shown on each model. Voice and speech models are downloaded separately under their own licenses: Supertonic 3 (OpenRAIL-M), Phonon 31m and Kokoro (Apache-2.0), Pocket TTS and Parakeet v3 (CC-BY-4.0), Phonon 40m (private use, see its terms on Hugging Face).

Formulas, diagrams and charts are drawn with [markdown-it](https://github.com/markdown-it/markdown-it), [KaTeX](https://katex.org), [Mermaid](https://mermaid.js.org), [highlight.js](https://highlightjs.org), [Chart.js](https://www.chartjs.org), [D3.js](https://d3js.org), [Three.js](https://threejs.org), [Plotly](https://plotly.com/javascript/), [ECharts](https://echarts.apache.org), [Cytoscape.js](https://js.cytoscape.org) and [Leaflet](https://leafletjs.com), all bundled so they work offline.
