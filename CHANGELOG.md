# Changelog

All notable changes to Verso. Up to version 4 the app was called LernAssist.

## 5.1.2

Verso decides how hard your Mac works, starts simpler if you like, and the settings fit on twelve pages.

### Added

- **Performance & Energy**: *Automatic*, *Save energy*, *Balanced* or *Maximum* for reading aloud, transcription, reranker and background model. Verso detects your Mac, steps down on battery, in Low Power Mode or when it gets hot, and can limit the GPU power of oMLX on the same Mac.
- **Simplified interface**: just chat and screenshot, with every tool. Chats are saved or temporary; a temporary one disappears when you close the window, unless you keep it. Topics and cards are untouched and return when you switch back.
- **Background model on your Mac**: four small models write titles, assign topics and collect glossaries, so your main model stays free.
- **Three more rerankers**: two run on the Neural Engine, one compares all passages in a single pass.
- Models show their speed, memory and whether they use the Neural Engine at a glance.
- **Voice menu while reading aloud**: listen to every voice before you choose it. Reading pauses for the sample and continues from the same sentence with the new voice.

### Changed

- **Settings on 12 instead of 15 pages**: servers, answer mode and helper models are together, as are tools and MCP. Rarely needed options are folded away, the search still finds everything. *Run setup again* moved to *Advanced & Data*.
- **Reading aloud is faster**: several sentences are generated at once, further ahead, and joined without clicks.
- Long recordings are transcribed at the pace of the chosen energy mode.
- Settings pages, server profiles and dialogs stay readable in narrow windows and with large text; menus, buttons and fields look the same everywhere.
- Numbers, percentages and decimals follow the app language.
- Verso no longer looks for speech models of other apps. Models it already uses stay.

### Fixed

- Verso no longer quits when a menu, such as the one behind the paperclip, stays open for more than a few seconds.
- A right-click on the menu bar icon reliably opens the menu, and the overview appears in its final size.
- Supertonic no longer downloads a second model file with the first sentence.
- Discarding a dictation frees the memory of the speech recognizer.
- Verso no longer switches to a macOS voice because the first sentence takes longer while a model is being set up.
- A new voice also applies to answers that were already read aloud. Before, they kept playing with the old one.
- All voice samples now introduce your study assistant, in the language of the voice.
- A second click on the menu bar icon closes the overview instead of opening it again.
- VoiceOver reads the name of each option in a selection bar.

## 5.1.1

Web research finds better sources, and Verso leaves more decisions to your server.

### Added

- **Rerankers on your Mac**: six small models check which passages really fit your question. Download, switch and delete them in *Settings → Models → Model & AI → Helper models*. The recommended one needs 164 MB and about a tenth of a second per search. A reranker on a server works too, not only with oMLX.
- **A server for each job**: background tasks and reranking use the main model's server by default, or any other server you have set up. If the background server doesn't answer, the main model takes over.
- **Server defaults only**: a switch per server that sends no model values of Verso's own.
- **Custom request fields** per model, for servers and models with parameters Verso doesn't know.

### Changed

- **New preselection for web research**: Verso searches in the language of your question and in English, so PubMed, arXiv and other databases now find something. Page titles count, ads and shop pages are dropped, and long pages no longer crowd out others.
- Searches that are too long for a source are repeated with fewer words.
- Nothing set means nothing sent: temperature, thinking and the other model settings now apply to every request, including background tasks. New oMLX profiles start with the server's defaults.
- If a server rejects a parameter, Verso asks once more without the optional ones and tells you.
- Thinking for *Explain text* can be changed. It stays off by default, so the explanation appears right away.

### Fixed

- A reranker that isn't available is now shown in the search step. Before, Verso silently sorted by keywords.
- The temperature slider no longer shows a value when none is set.
- *All voices* in the read-aloud settings opens without a pause.
- A chat no longer looks empty after a message with tens of thousands of words.
- The buttons below an answer move to a second line in narrow windows instead of being squeezed.

## 5.1.0

Verso can now sit on top of any document.

### Added

- **Overlay** (`⌃⇧O`): a frame fits itself around the window in front of you, with a small window for listening and asking next to it. *Reach through* leaves scrolling and clicking to the document. *Mark* freezes the view, so you can select text and draw.
- Verso reads aloud what is inside the frame, highlights the sentence and picks up new text as you scroll. If you like, it scrolls for you.
- Ask by typing or speaking. The answer comes as text, or spoken with subtitles. Afterwards Verso continues reading where you left off.
- **One chat per document**: questions from the overlay go to a normal chat that belongs to the file or web address, with topics, cards and tools as usual.
- **Services in other apps**: select text, right-click, *Read Aloud with Verso* or *Ask Verso*.
- **Review due cards** right in the menu bar overview.

### Changed

- **Permissions in one place**: *Settings → Advanced → Permissions* shows the live state of screen recording, accessibility, microphone and notifications.
- *Research* holds everything that goes online, *Tools & Python* everything that runs on your Mac.
- Follow-up questions see the latest chart as an image, also in guided mode.
- Programs that a model only writes into its answer are run, and the model answers with the real result.
- Guided mode writes new text files directly and repairs scripts that produce no output.

### Fixed

- *Explain selection* reads the selection directly and restores the clipboard completely.
- The text size setting applies to answers too.
- Formulas in interactive pages are typeset, and taller pages show completely.
- Switching from a long to a short chat no longer shows an empty chat until you scroll.
- One failed sentence no longer ends reading aloud. Reading pauses when the Mac sleeps or locks.
- Headers and buttons wrap in narrow windows instead of breaking words.

## 5.0.0

A new name, a new structure around topics, and a model that works with files on its own.

### New name

- LernAssist is now **Verso**. On the first launch your data is copied from `~/Library/Application Support/LernAssist/` to `~/Library/Application Support/Verso/`, together with your settings and Keychain entries. The old folder stays untouched.
- New app icon: a turned-over glass card in front of a paper card.

### Topics and learning

- **Topics** on two levels instead of subject badges. New chats are assigned automatically. Each topic has a page with subtopics, cards, weak spots, study plan, mock exam and glossary, and can be archived together with its cards.
- **Learning area** with today's cards, a card browser, the mistake log and statistics. Cards belong to topics, with daily limits, cloze cards and mixed review.
- **Study plans** from your chats, documents and cards, with an optional pre-test and reminders.
- **Mock exams** with a timer and grading, **Explain it back** with feedback, and a **glossary** that fills itself.
- **Anki export** as `.apkg` with images and occlusions, or as text.

### Working with models

- **Answer modes**: *Agentic* (default), *Guided* for small models and *Text only*, in general and per model. *Check model* suggests one.
- **A workspace per chat**: the model writes, edits, reads and runs files, and sees its own charts if it supports images. Files survive between questions and restarts.
- Charts and interactive pages appear inside the answer, where the model refers to them.
- The model can ask back with a card. *Answer now* stops tool work, *Continue* completes cut-off answers.
- Attachments and downloads are checked by content: file type, macros, active PDF content and hidden instructions.
- **MCP servers** over stdio and HTTP, with secrets in the Keychain.
- Models answer in the language of your question.
- Web pages are read the way Safari shows them, including pages that load their text later. Stack Overflow is read through its official API. If the search engines behind SearXNG do not respond, Verso says so.

### Speech, on your Mac

- **Read aloud** in German, English, Italian, Spanish and French with sentence and word highlighting. A gallery lets you try the voices of Phonon, Supertonic, Pocket TTS, Kokoro and macOS.
- **Transcription** with Parakeet, Nemotron or Apple's recognizer: dictate into the input field, or attach an audio or video file.

### Input and window

- Photos and scans from your iPhone or iPad, and text recognition for scanned pages and for models without image input.
- **Overview in the menu bar** and a mini window with the full chat. An action bar for selected text.
- Settings, archive and trash open in the main window. A nine-step setup, searchable settings, text size for the whole app, and shortcuts you can change or turn off.

### Changed

- All secrets live in one Keychain entry that is read once per launch.
- Python scripts can no longer read or write shared folders such as `/tmp`.
- Error messages appear only in the language of the app.
- Writing an answer needs far less processing power: finished paragraphs are no longer rebuilt.

### Fixed

- Chemical equations keep their charges (`NAD+`, `Ca2+`). Wide tables and formulas fit narrow windows.
- Models on oMLX are recognised as able to see images.
- Interactive pages without their own colours are readable in dark mode.
- Python files are no longer deleted before every run.
- PDF export wraps wide tables and long code lines instead of cutting them off.

## 4.0.0

### Added

- **Flow design**: accent colors, glass strength, color field and subtle motion; floating glass cards for the sidebar and settings; smoothly resizable sidebar that snaps back from the window edge.
- **Bilingual UI**: English by default and German as a second language, switchable live under **Settings → Appearance**.
- **Interactive outputs**: HTML artifacts run with locally bundled libraries (Chart.js, D3, Three.js, Leaflet, Cytoscape, ECharts, Plotly, Rough.js, Tone.js, P5.js, WaveSurfer.js), collapse cleanly, open in full screen, in a detached window (double-click, proportional zoom) or in the browser. Script errors appear as non-blocking warnings on the tool step.
- **Python figures in the `[B#]` image system**: plots generated in `coding_sandbox` receive collision-free `[B#]` indices (alongside web figures), are stored in the app's image store and can be placed inline by the model right next to the relevant paragraph. Figures saved to `/tmp/` or left open without `plt.show()` / `plt.savefig()` are captured automatically while keeping the prompt prefix cache intact.
- **Automatic output repair**: Mermaid diagrams, Markdown tables, LaTeX math (including double superscripts like `\Delta G^\circ'`, `\ce{...}` chemistry macros, unescaped `%` in math mode and bare display equations), tool arguments and common Python syntax mistakes are repaired before rendering.
- **One-click "Repair" actions**: diagrams that still fail to parse are fixed by the model for display only (leaving chat history and KV cache untouched); failed HTML or Python steps can send their error trace back to the model with one click.
- **Per-model settings** (new **Models** tab): thinking on/off, reasoning effort, thinking budget, preserve thinking, temperature, `top_p`, `top_k`, `min_p`, presence and repetition penalties, max tokens, context window, streaming on/off, vision on/off (with automatic screenshot description fallback for text-only models) and custom `chat_template_kwargs`. Stored per model with precedence Model > Profile > Server. Built-in presets for Sage-A1.5 (including verification mode), Qwen 3.8 and Qwen 3.5/3.6.
- **Refined didactic study modes**: all seven learning modes (*Detailed*, *Compact*, *Exam*, *Beginner*, *Tutor*, *Examples* and *Custom*) share a unified formatting and explanation baseline.
- **Connection watcher**: checks the active endpoint, fallback endpoint and search server while idle. Unreachable services appear as a dismissible banner in chat (with a direct link to the matching settings tab) and as a macOS notification in the background.
- **SearXNG server catalog**: configure multiple local or remote SearXNG instances with per-server authentication (Bearer token, Basic auth or custom header stored in the macOS Keychain).
- **Search across all settings**: jumps straight to the matching tab, expands collapsed sections and highlights the row.
- **PubMed and Brave Search**: PubMed (NCBI E-Utilities, enabled by default, no API key required) and Brave Search as an optional fallback source alongside Exa.
- **Storage overview** under **Settings → Advanced**: live folder sizes, Reveal in Finder and one-click cleanup for Python workspace files.
- **Quality of life**: regenerate last answer, copy button on code blocks, scroll-to-bottom pill, in-chat search (`⌘F`), discreet auto-hiding scrollbars and text size controls in the View menu.

### Changed

- **Faster, more resilient web research** (typically 8–13 s instead of 30–40 s): per-source time budget (30 s default), automatic cooldown on rate limits or consecutive failures, early completion once enough hits arrive (3 s grace period for slow sources) and per-phase timing breakdowns in the tool step.
- **Lower streaming CPU usage**: streamed tool-call deltas are buffered at 5 Hz, running tool steps stay collapsed and long chats render lazily with cached message heights (reducing CPU load during tool streaming from ~100 % to 12–20 %).
- Thinking mode, thinking budget and preserve-thinking settings moved from endpoint profiles to the per-model **Models** tab (existing values are migrated automatically; `/think` now updates the active model).

## 3.0.0

### Added

- **FSRS-5 spaced repetition**: upgraded the flashcard scheduler from SM-2 to FSRS-5 (Free Spaced Repetition Scheduler) with configurable target retention (80 %–97 %, default 90 %) and automatic migration of existing cards.
- **Flashcards & review panel**: dedicated header panel with tabs for *Due Reviews* (keyboard navigation with Space and `1`–`4`), *All Cards* and the *Mistake Log*.
- **One-click card extraction ("Save as card")**: distills any assistant answer or completed quiz card into 1–3 study flashcards with immediate undo.
- **Mistake log & targeted error training**: missed quiz questions and forgotten flashcards are recorded automatically in `mistakes.json`; one click starts a tailored practice session focused on open knowledge gaps.
- **Slash commands**:
  - `/quiz [count] [topic]`: interactive multiple-choice and free-text quiz cards with final score summary.
  - `/case [topic]` (`/fall`): interactive step-by-step case studies adapted to the chat's subject (systems design and debugging for computer science, multi-part derivations for mathematics and physics, clinical cases for life sciences).
  - `/summary [topic]`: structured study sheet with key takeaways, glossary table, Mermaid diagram and review questions.
- **A4 PDF & Markdown export**: export any answer or study sheet as a formatted A4 PDF (including rendered KaTeX formulas and Mermaid diagrams) or Markdown file.
- **Automatic chat titles & subject tags**: the model assigns a concise title and subject badge after the first turn and refines both after the third question; chats can be filtered by subject in the sidebar.
- **Setup Assistant**: 5-step onboarding wizard for local or two-Mac (Tailscale/LAN) setups, endpoint diagnostics, web search configuration and macOS permission checks.
- **Settings info mode**: toggleable `(i)` explanations for every setting row, plus dynamic light/dark Mermaid re-theming without reloading the chat view.

### Changed

- Responsive two-line chat header with compact telemetry pill on narrower windows, hover-only answer action bar with floating tooltip bubbles, and full Swift 6 strict concurrency compliance.

## 2.0.0

### Added

- **Flow UI foundation (DS 2.0)**: borderless surface hierarchy, custom vector brand icon (`LernAssistBrandIcon`) across sidebar, header and welcome screen.
- **Live streaming telemetry & sparkline**: separate prefill (TTFT, prompt tokens/s) and decode (tokens/s) metrics with a 5 Hz live sparkline in the header and a detailed history popover with quick model/server switching.
- **Local Python coding sandbox**: isolated Python execution via `uv` (`numpy`, `matplotlib`, `scipy`, `sympy`, `pandas`) with inline plot rendering in chat.
- **Local web research**: privacy-respecting search via SearXNG, Wikipedia, arXiv and Stack Exchange with full-page extraction and local oMLX reranking.
- **Collapsible work steps**: reasoning tokens (`<think>`) and tool calls are grouped into a clean collapsible progress block during streaming.
- **Archive & trash browser**: dedicated window for searching, previewing and restoring archived or deleted chat sessions.

## 1.0.0

First standalone release of LernAssist: interactive screen-region capture via global hotkey (`⌃⇧L`), streaming chat against OpenAI-compatible servers (oMLX, LM Studio, Ollama), Markdown + KaTeX + highlight.js rendering, didactic study modes, multiple-choice quizzes, SM-2 flashcards, menu bar quick access and local JSON persistence in `~/Library/Application Support/Lernassist/`.
