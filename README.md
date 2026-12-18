# COMICS STUDIO

AI-powered comic & manga localisation for Android: import English pages, detect the
speech balloons, translate the dialogue into natural Arabic, remove the original
lettering, typeset the Arabic text and export the finished chapter.

Package: `com.comics.studio` • Flutter (Dart) • Android 7.0+ (API 24+)

---

## 📲 Install on your phone (no developer tools needed)

1. On your Android phone open:
   **https://github.com/mostafa02235-sys/Comics-/releases/latest/download/COMICS-STUDIO.apk**
2. When the download finishes, tap **COMICS-STUDIO.apk**.
3. If Android asks, allow **Install unknown apps** for your browser or Files app, then go back.
4. Tap **Install** → **Open**.

Every push to `main` builds a new APK automatically (GitHub Actions) and publishes it as
the latest GitHub Release, so the link above always gives the newest version. The APK is
also attached to each workflow run as the artifact **COMICS-STUDIO-apk**.

---

## ✨ Features

| Area | What it does |
| --- | --- |
| **Import** | Single or multiple PNG / JPG / JPEG / WEBP pages, ZIP / CBZ archives, PDF comics (rendered at 200 dpi). Files are copied bit-for-bit, so the original resolution is preserved. Pages are sorted naturally (`page2` before `page10`), can be reordered by dragging, deleted or replaced. |
| **Library** | Projects → chapters → pages, stored locally. Create / rename / delete projects and chapters, see per-project and per-chapter progress, continue unfinished work. Every edit is auto-saved (atomic writes + backup file). |
| **Text detection** | Google ML Kit on-device OCR (Latin) finds the English text. Very tall pages (webtoons) are OCR'd in overlapping tiles. Lines are grouped into blocks; a flood-fill finds the balloon around each block (light or dark balloons) and classifies it as **speech balloon**, **caption box**, **sound effect** or **other text** — not every text is assumed to be a balloon. Reading order is computed (comics left→right or manga right→left) and can be changed. |
| **Manual correction** | Draw new text areas, move / resize them with handles, change their type, re-run OCR on an area, toggle translate/clean per area, delete areas. |
| **Translation** | Pluggable providers: **on-device ML Kit** (free, offline after a one-time ~30 MB model download) or any **OpenAI-compatible AI model** (Google Gemini, OpenAI, OpenRouter, Groq, Ollama / LM Studio…). The AI prompt asks for natural dialogue that keeps personality, emotion and jokes, avoids stiff Arabic, follows the glossary and returns **alternative translations**. Dialect / style options: simple modern Arabic, Egyptian, Levantine, Gulf, formal. Arabic punctuation and digits options. |
| **Glossary & memory** | Character names and terms are kept consistent (sent to the AI, or protected with placeholders for the offline engine). Approved translations are stored in a translation memory and reused automatically for recurring lines. |
| **Image cleaning** | Removes the original lettering per area: estimates the balloon colour, builds a contrast mask of the letters, drops long thin components (balloon borders / panel lines), dilates the mask and fills it with the balloon colour or, on textured/gradient backgrounds, with diffusion inpainting. Manual brushes: **Heal** (inpaint), **Paint** (colour + eyedropper) and **Restore** (bring back original pixels). Every result is a new version file — **the original image is never modified**. |
| **Arabic lettering** | Text is shaped by Flutter's text engine (HarfBuzz): correct letter joining, RTL, Arabic punctuation. Auto-fit (binary search on font size so no word is broken), manual size, line spacing, right/centre/left/justify alignment, bold, italic (real italic for Amiri, synthetic oblique otherwise), text colour, outline colour & width. 9 bundled Arabic fonts (Tajawal, Cairo, Almarai, Changa, Lalezar, Marhey, Lemonada, Harmattan, Amiri — all SIL OFL). |
| **Editor** | Pinch-zoom / pan, 5 modes (Detect · Translate · Clean · Letter · Compare), select, move & resize text, undo / redo for every action, hold-to-see-original, before/after split slider, page-to-page navigation. |
| **Batch** | Runs Detect → Translate → Clean → Insert Arabic for a whole chapter with progress, **pause / resume / stop**, per-page error reporting (a failing page does not stop the chapter), and an option to only fill in missing steps so manual edits are kept. |
| **Export** | PNG (lossless), JPG (quality 50–100), one PDF, or a ZIP of numbered pages. Full original resolution or 75 % / 50 %. Page order preserved. Saved through Android's "Save as" dialog. Rendering uses exactly the same lettering code as the editor; large pages are composited in tiles to stay within GPU/memory limits. |
| **AI translation (v2)** | Context-aware pipeline for the AI translator: **(1)** scene analysis — who speaks to whom, tone, intention, what happened on previous pages; **(2)** translation with the project memory (character names/personalities, terms, story so far, previous dialogue and the Arabic chosen for it) and balloon-size hints; **(3)** self-review — a second pass checks every line for accuracy, naturalness, tone, clarity, gender agreement and fit, fixes it and gives it a 0–10 score with notes. Styles: **Natural**, **Casual** (Levantine / Egyptian / Gulf) or **Standard** Arabic. |
| **Project memory** | Every project keeps `memory.json` next to its pages: characters (English → Arabic name, personality, relationships), terms, a rolling story summary and every translated line. The AI fills it automatically; entries you edit are locked. Approved lines are reused across the whole project. |
| **REMOVE TEXT** | One tap in the editor's Clean tab: detects the English text if needed, removes it (all areas or only the selected one), rebuilds the background, re-checks every cleaned area against the original and removes leftovers. Balloon borders and artwork reaching into the text box are kept (glyph-size and shape analysis). Undo, "restore area" and "original" are always available. |
| **AI Comic Cleanup** | Finds text remnants, stray marks inside balloons, damaged balloon borders, blotchy reconstruction and artwork changed by editing, and repairs them. **Auto** repairs everything and shows a report; **Review** shows each problem with before/after crops so every repair can be approved or rejected. |
| **AI Inspect / Auto Fix / Quality Check** | Full-page report of problems found / fixed / needing attention: missing or untranslated text, pre-shaped Arabic that breaks letter joining, Latin punctuation, weak translations, overflowing / off-centre / too-small / overlapping lettering, text outside its balloon, inconsistent fonts, plus all cleaning checks. Fixes can be applied with one tap and are re-checked. |
| **Interface** | AMOLED black with animated aurora glow, liquid-glass panels, gradient actions, a categorised editor dock (Detect · Translate · Clean · Letter · AI Tools · Export), Arabic & English UI with full RTL. |

### Works offline vs. needs internet

* **Offline:** import, library, OCR, balloon detection, cleaning, lettering, editing, export,
  and on-device translation *after* its model was downloaded once.
* **Needs internet:** the AI translator, and the first download of the offline translation model.

---

## 🤖 AI architecture

```
lib/
  ai/
    llm_client.dart     OpenAI-compatible + Anthropic clients (retries, timeouts, errors)
    project_memory.dart per-project characters, terms, story and line memory
    translation_qa.dart offline quality rules, Arabic normalisation, balloon capacity
  engine/
    inspector.dart     remnant / stray-mark / damage / unevenness detection + repairs
    raster.dart        RGBA buffer, decode/encode, compositing (runs in isolates)
    detector.dart      line grouping, balloon flood-fill, classification, reading order
    cleaner.dart       text mask, flat fill, diffusion inpainting, brushes
    lettering.dart     Arabic shaping/fitting/painting shared by editor and export
  services/
    ocr_service.dart          OcrEngine interface + ML Kit implementation (tiling)
    translation_service.dart  TranslationProvider interface, ML Kit provider, AI provider
                              (analysis → translation → review), glossary, global memory
    page_doctor.dart          AI Inspect / Cleanup / Auto Fix: issues, repairs, re-check
    page_processor.dart       analyze / translate / clean / letter for one page
    batch_controller.dart     chapter pipeline with pause/resume and per-page errors
    export_service.dart       PNG / JPG / PDF / ZIP rendering
    import_service.dart       images / ZIP / CBZ / PDF import
    project_store.dart        local JSON persistence
    settings.dart             preferences + API key in secure storage
  ui/                         screens, editor, theme
```

To add a provider, implement `TranslationProvider` (or `OcrEngine`) and return it from
`buildProvider()`. Heavy image work runs in background isolates.

### Configuring the AI translator (optional)

In the app: **Settings → Translation engine → AI translator (online)**, pick a provider,
paste your API key and tap **Test**.

* **Anthropic Claude**: key from https://console.anthropic.com — preset uses the native Messages API.
* **Google Gemini** (has a free tier): create a key at https://aistudio.google.com/apikey —
  base URL `https://generativelanguage.googleapis.com/v1beta/openai`, model `gemini-2.5-flash`.
* **OpenAI**, **OpenRouter**, **Groq**: use the key from their dashboards.
* **Ollama / LM Studio** on your own computer: base URL like `http://192.168.1.10:11434/v1`, no key needed.

API keys are **never** part of the source code or the APK. A key you type in is stored
encrypted on the phone with Android Keystore (`flutter_secure_storage`) and only sent to the
provider you selected.

---

## 🔐 Signing

The workflow signs the APK with a release key when these repository secrets exist
(**Settings → Secrets and variables → Actions**):

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | `base64 -w0 release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | keystore password |
| `ANDROID_KEY_ALIAS` | key alias |
| `ANDROID_KEY_PASSWORD` | key password (can equal the keystore password) |

Create a keystore once with:

```bash
keytool -genkeypair -v -keystore release.jks -alias comics -keyalg RSA -keysize 4096 -validity 10000
```

Keystores and passwords are git-ignored and must never be committed. Without the secrets the
APK is still built and installable, but signed with a temporary debug key; in that case
installing a newer build may require uninstalling the previous one first.

---

## 🛠 Building locally (developers only)

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

For local release signing create `android/key.properties` (git-ignored):

```
storeFile=/absolute/path/release.jks
storePassword=...
keyAlias=comics
keyPassword=...
```

## Known limitations

* OCR uses ML Kit's Latin model: very stylised or distorted lettering and some sound effects may
  be missed — add those areas manually with **Add area** (OCR then runs on just that area).
* Automatic cleaning is excellent on plain balloons; on detailed artwork behind the text, use the
  **Heal** / **Restore** brushes to touch up.
* Batch processing runs while the app is open in the foreground.

Fonts are licensed under the SIL Open Font License (`assets/fonts/OFL.txt`).

## Image restoration (v4)

Removed text is rebuilt per connected part of the lettering, chosen from its surroundings:

| Surroundings | Method |
|---|---|
| Flat colour (white or coloured balloons) | exact balloon colour |
| Smooth gradient (sky, lighting) | least-squares colour gradient |
| Drawing / screentone / scenery | exemplar-based inpainting (Criminisi-style): real patches of the surrounding artwork are copied in, strongest edges first, so outlines and textures continue |

Text detection uses a multi-colour background model (main colours of the surroundings + the ink colour), so screentones and patterns are not mistaken for text; large solid artwork reaching into a text box is protected.

Every rebuilt part is checked for **colour shift, blur (lost texture) and broken outlines**; a failing part is rebuilt again with a larger context and the better result is kept. Parts that still fail are reported ("areas to check").

**Optional online restoration — Stability AI "Erase"** (Settings → Image restoration → "+ AI service"): needs internet and an API key from https://platform.stability.ai (paid credits; key stored in Android secure storage, never in the APK). Only small crops around the areas that failed the on-device check are sent — never the whole page — and only the repaired pixels are blended back.

**Non-destructive layers** (editor → Layers): original image (never modified), cleaned/restored versions (slide through the history), and the transparent Arabic text layer (no background, editable separately).

**AI vision** (Settings → "Let the AI see the page"): with a vision-capable model (Gemini, GPT-4o, Claude…) a reduced copy of the page is sent with the text, so the translator sees speakers, expressions and the scene, and text that is part of the drawing (signs, logos) is left untranslated.

**Learning from corrections**: when you edit an AI translation, the change is stored in the project memory and shown to the AI as an example of your preferences on later pages (prompt context — the model itself is not retrained). Translation styles can be saved and re-applied in Settings.


## v5 — Text removal rebuilt (per balloon)

* **Balloon interior detection** (`lib/engine/bubble_fill.dart`): floods the light interior from the text and stops at the outline, so it follows the real shape (oval, round, rectangular, irregular, thought clouds, tails, joined balloons). Letters are the holes inside the interior that lie within the text box; drawings inside a balloon are kept. An open outline (the flood escapes) makes the balloon *unreliable*.
* **Methods per region** (`lib/engine/smart_clean.dart`): **Smart auto** (clean even balloon → fill with its own colour; otherwise AI restore), **AI restore** (rebuild only the masked letters), **White fill** (`#FFFFFF` inside the interior only — outline, shape and tail untouched), **Keep original**.
* **Verification after every region**: leftover lettering, failed restoration quality checks (blur / colour / broken outline), large erases over artwork, wrong flat fill on shaded balloons. Results under 60% confidence are **never applied**: the region goes back to the original and is marked amber (compare the options) or red (select the balloon).
* **Non-destructive**: every region is cleaned from the original pixels; each version keeps a text-mask layer (`*_mask.png`); undo / redo, versions slider, restore original, before/after previews per balloon.
* Editor: tap a box in the Clean tab → method chips, *Compare options* (original / AI restore / white fill side by side), *Select balloon* (tap inside it). Box colours: green cleaned, amber choose, red select balloon, grey kept.


## v6 — Text removal engine rebuilt (investigation, fixes, measurements)

### What was actually wrong (traced from the REMOVE TEXT button)

`REMOVE TEXT` → `EditorController.removeText` → `PageProcessor.autoClean / cleanRegions` → `runAutoClean` (isolate) → per region `cleanRegion` / `restoreMasked`, followed by automatic "stray mark" repairs; the batch pipeline and AI Cleanup additionally ran `reclean` / `flatten` repairs. OCR: Google ML Kit on-device (line boxes only were used). Images are never resized for cleaning, versions are lossless PNG and keep the original size; coordinates are original-image pixels everywhere — except for one case below.

Root causes found (several, not one):

1. **Mask = "everything that differs from the colours around the text box".** Inside the OCR box that includes character line art, eyes, mouths, windows… — all of it was erased and rebuilt. *Characters lost parts.*
2. **The box was the union of all line boxes** (+ padding): next to short lines it covered plain artwork.
3. **Letters touching the box edge were dropped as "borders"**, big letters as "artwork blobs" → *text remained* (sound effects: 0 % removed).
4. **Lettering colours that also exist in the art** (white letters over white dots) were never masked → half-removed letters.
5. **Restoration copied patches from the remaining letters** (sources were only "not in the hole") and **blurred every rebuilt pixel** afterwards → *garbage letters, blur, artificial look*.
6. **Automatic repairs after cleaning**: "stray marks" filled small drawings in the balloon's bounding box with balloon colour → *white areas where they should not be*; `reclean` re-erased regions the v5 engine had deliberately left untouched.
7. **The v5 white-fill flood** treated any closed light area (a white shirt, the sky between lines) as a balloon interior.
8. **Rotated phone photos (EXIF orientation)**: OCR and the screen applied the rotation, the pixel engine did not → boxes in the wrong place.
9. **Verification used the same flawed model as the mask**, so it accepted the damage (v5: 62 % removed, 4 430 damaged pixels, "accepted").

### The new pipeline (per region, `lib/engine/text_mask.dart`, `smart_clean.dart`)

1. OCR now keeps **every letter's box** (ML Kit symbols on Android; word boxes otherwise).
2. Balloon boundaries: coarse detection + a full-resolution check (`refineBalloons`) that also finds coloured and shaded balloons (gradient-following flood, closed outline required, must enclose the text).
3. Classification: white / coloured / shaded balloon, text over artwork, sound effect.
4. **Precise lettering mask**: only pixels inside letter boxes whose colour is a *lettering colour* (much more frequent inside the letter boxes than around them, compared over similar colours) plus their anti-aliased blends and halo, limited to the balloon interior when there is one (outlines and tails can't be touched).
5. Method: flat balloon → the exact balloon colour on the lettering pixels; shaded balloon → seamless smooth rebuild; over artwork → harmonic fill where the letters border one calm colour, otherwise PatchMatch-style patch copying that never uses any lettering area as a source (no blur pass).
6. **Verification** of every region: pixels changed outside the mask (must be 0), lettering left, unnatural colours, visible patch edges, blur relative to what the hole borders on.
7. Result: **accepted** (≥ 85 %), **waiting for approval** (60–85 %, amber, Approve / Reject), or **rejected** — the original pixels are kept and other methods are offered. Rebuilt artwork (copied patches, AI models) is never accepted automatically.

Modes per region: **Safe cleaning** (default), **AI restoration**, **White bubble fill** (`#FFFFFF` inside the detected interior only), **Keep original**. Manual tools: polygon selection (remove text inside / rebuild / fill white / restore original), eraser, restore brush, paint and white brush, tap-to-select balloon, undo / redo, versions, before/after slider with zoom, text-mask layer. The original file is never modified.

### Real inpainting model (optional)

*AI restoration* uses a dedicated inpainting model when one is set up in Settings → Image restoration:

* **IOPaint** (free, open source, runs on your computer): `pip install iopaint`, `iopaint start --model=lama --host=0.0.0.0 --port=8080` (or `--model=manga` for manga pages), then enter `http://<computer-ip>:8080`. API: `POST /api/v1/inpaint` with base64 image + mask.
* **Stability AI Erase** (paid, API key stored in the Android keystore via flutter_secure_storage — never in the APK or the repository).

Only a crop around each region (with ~50–130 px context) and its precise mask are sent; the result is pasted on the lettering pixels only and goes through the same verification (failing results are dropped).

### Measured (test/removal_benchmark_test.dart, 9 realistic pages with ground truth — `tool/make_fixtures.py`)

| engine | lettering gone | matches clean art | art preserved | damaged artwork px | mask precision | time (9 pages) |
|---|---|---|---|---|---|---|
| v4 (before) | 79.0 % | 74.2 % | 99.7 % | **4 379** | 83.3 % | 0.8 s |
| v6 (now) | 89.4 % | 86.3 % | **100.0 %** | **95** | **99.8 %** | 1.0 s |

* Balloons (white, coloured, shaded, small, large, connected, close, cloud, jagged): 100 % removed, 0 damaged pixels, all accepted automatically.
* Text over artwork: no more destroyed faces or garbage blocks. Calm areas are rebuilt almost perfectly (e.g. 48 dB on skin); rebuilt artwork waits for approval; a rebuild that would be visibly wrong (a big caption across a face's mouth and jaw) is rejected and the original kept — use AI restoration (IOPaint) or the polygon tool there.
* Every automatically accepted region scores > 30 dB against the clean artwork (checked by the test).
* The CI fails if the engine damages > 0.1 % of the artwork, if balloon text is left, if a poor result is auto-accepted, or if v6 is not at least 10× less damaging than v4. The report and result images are attached to every CI run.

## v7 — Arabic text fitting, shorter versions, White Cover layer

### Text fitting (`lib/engine/lettering.dart`)
* **Real balloon shape**: after detection (and on AUTO FIT for older projects) the balloon interior is measured at full resolution (`measureShape`, 32 row spans). Each line gets exactly the width the balloon has at its height, with a margin to the outline and extra room for Arabic marks above / below the line (madda, hamza, dots). Oval, cloud, jagged and coloured balloons all use their own shape.
* Order of decisions: natural lines → line breaks → line spacing → gradually smaller size (never below a readable minimum based on the original lettering) → re-layout → verification of every shaped line width.
* **No awkward breaks**: lines never end on a particle (و، في، من، على، لا، أن، يا …) while a natural arrangement exists; a single lonely last word is avoided; lines are balanced.
* Arabic is rendered right-to-left with full shaping (Flutter text engine, bundled Arabic fonts); the text layer is transparent (no box, no background).
* Tests render the lettering with the real fonts and check **every ink pixel lies inside the measured balloon interior** for short, medium and long Arabic in small, large, connected, cloud and jagged balloons.

### Shorter translations
The AI editor returns up to two shorter versions per line with an honest `keeps_meaning` flag (and what is lost otherwise). A version is chosen automatically only if it keeps the meaning **and** fits; all versions stay available — **Versions** shows each one with its length, whether it fits and the editor's note, and you pick.

### Text tools
Select text, edit translation, **A− / A+**, **AUTO FIT** (re-measures the balloon, gives the text the whole balloon, re-fits), lines closer / apart, font, alignment, drag the text and resize its box with the handles, versions.

### White Cover (separate, non-destructive layer)
* Tools: **brush** (adjustable size), **eraser** (removes parts of covers), **rectangle**, **ellipse**, **freehand selection**, **polygon** — shapes can be moved and their corners / points adjusted before **APPLY WHITE COVER**.
* **Select**: tap a cover to move it, resize it with its corners, change its opacity or delete it; *Remove all covers* brings the page back.
* Covers are stored as vector data in the project (`page.covers`), drawn between the page image and the Arabic text, and rendered into exports by `applyCovers` (anti-aliased; same result as the editor, tested). The page image and the original are never modified; undo / redo covers every change.
* General: undo, redo, **Preview** (finished page without boxes and handles), **Save** (⋮ menu).

## Windows desktop (v8.0.0)

COMICS STUDIO also runs as a native Windows 10/11 app. It is built from the **same Flutter code** as the Android app (Flutter's Windows target), so the two versions share every screen, the removal/restoration engine, the Arabic lettering, the covers, the projects and the export. Android is unchanged.

**Download:** in the latest GitHub Release, `COMICS-STUDIO-Setup.exe` (installer) or `COMICS-STUDIO-Windows-Portable.zip` (no installation). Always-latest link: `https://github.com/mostafa02235-sys/Comics-/releases/latest/download/COMICS-STUDIO-Setup.exe`. Every CI run also uploads the `COMICS-STUDIO-Windows` artifact.

**What differs on Windows (Android-only APIs replaced):**

- Text recognition uses the OCR built into Windows (`Windows.Media.Ocr`, called from `windows/runner/ocr_channel.cpp`) in place of Google ML Kit. It needs the English OCR language. The installer adds it (the "English text recognition" task), or go to Settings → Time & Language → Language → English → Optional features.
- Translation uses the AI translator. Choose an online service (Claude, Gemini, OpenAI…) with your own key, or **Ollama on this PC** (`http://localhost:11434/v1`, for example `ollama pull qwen2.5:7b`) to translate offline. ML Kit's on-device translator exists only on Android. Keys are stored only in the app's settings on your PC and are never put in the build.
- Files are opened and saved with the standard Windows file dialogs. Projects live in your Documents folder.
- Desktop layout: the editor tools sit in a side column on wide windows. Forms are width-limited. The window has a minimum size.

**Keyboard shortcuts (editor):**

- Ctrl+Z: undo. Ctrl+Y or Ctrl+Shift+Z: redo.
- Ctrl+S: save. Ctrl+P: preview.
- Delete: delete the selected cover or region. Esc: cancel or deselect.
- Ctrl+Enter: apply the cover.
- PageUp/PageDown: previous/next page.
- Alt+1…8: switch tools.

**Installer:** Inno Setup (`windows/installer/comics_studio.iss`). It creates the Desktop and Start Menu shortcuts, sets the app icon and includes an uninstaller (Settings → Apps). The Visual C++ runtime is bundled. CI checks a silent install, the shortcuts, a launch and an uninstall on every build.

**Limitations:** the installer is not code-signed, so SmartScreen may show "Windows protected your PC" → More info → Run anyway. Windows OCR returns word boxes rather than letter boxes, so masks start from words and the engine refines them from the lettering colour. Drag-and-drop import is not supported yet; use the Import button.
