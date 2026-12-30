# Phase 4 — Evaluationen (reine Recherche, kein Code)

Stand: 2026-12-30. Dieses Dokument enthält zwei voneinander unabhängige
Evaluationen für Phase 4. Es wurde **nichts gebaut und nichts am Code
geändert**; die Befunde beruhen auf dem aktuellen Repo-Stand (nur gelesen)
und den unten verlinkten externen Quellen. Aussagen, die nicht verifiziert
werden konnten, sind ausdrücklich als **ungeprüft** markiert. Keine
Rechtsberatung.

Ausgangslage im Repo (verifiziert durch Lesen):

- Tagebuch-Suche: `DiaryService` (`app/lib/core/services/diary_service.dart`)
  nutzt `liveflow-ngram-v1` — deterministische gehashte Zeichen-N-Gramme
  (n = 1..3, SHA-256), **128 Dimensionen**, byte-kompatibel zum Python-Kern,
  gespeichert pro Zeile in `diary_embeddings` inkl. Spalte `model_name`;
  `vectorSearch` nimmt `dim` und `modelName` bereits als Parameter.
  Es ist ein lexikalisches Hash-Verfahren, **kein** semantisches Modell:
  Paraphrasen ohne gemeinsame Zeichenfolgen werden nicht als ähnlich erkannt.
- Reader: `ReaderService.bookFormats = ['txt', 'epub', 'md']`
  (`app/lib/core/services/reader_service.dart`); `BookImport`
  (`app/lib/core/services/book_import.dart`) importiert TXT/MD/EPUB echt.
  PDF wurde in Change-Set 7 (2026-12-29) bewusst ausgeschlossen, siehe
  `docs/licenses_and_sources.md`: kein sauberer freier Offline-Weg in reinem
  Dart; einziger damaliger Kandidat `syncfusion_flutter_pdf` (kommerziell,
  Community License = Betreiber-/Inhaber-Entscheidung, noch nicht gefallen).
- ONNX Runtime ist in der App vorhanden, aber nur als Teil des Piper-Moduls
  (Details in E1).
- OCR: Eine Suche nach `ocr`/`tesseract` im gesamten Repo (Dart, Kotlin,
  C++, Markdown, YAML, Gradle) liefert **keine Treffer** — es gibt in
  LiveFlow **keine** OCR-Komponente. (UmzugTresor ist ein anderes Projekt
  und zählt hier nicht.)

---

## E1 — Optionales lokales Embedding-Pack für semantische Tagebuch-Suche

### Kandidaten

| Modell | Lizenz (exakt) | Parameter | Dimension | Max. Tokens | Sprachen | ONNX FP32 | ONNX INT8 (dynamisch) | Tokenizer |
|---|---|---|---|---|---|---|---|---|
| `intfloat/multilingual-e5-small` | **MIT** | ~118 Mio. (117,65 Mio.) | 384 | 512 | 100 (XLM-R-Basis); Modellkarte warnt vor schwächerer Leistung bei Low-Resource-Sprachen | 470.268.510 Byte (`onnx/model.onnx`, im Original-Repo) | ~112,8–118,3 MB (u. a. `model_qint8_avx512_vnni.onnx` im Original-Repo; dynamische INT8-Exporte Dritter ~113 MB) | SentencePiece-Unigram (XLM-RoBERTa), Vokabular ~250.002, `tokenizer.json` 17.082.730 Byte; Präfixe `query: ` / `passage: ` sind Pflicht |
| `sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2` | **Apache-2.0** | 117.654.272 | 384 | **128** (laut Modellkarte/Open-Weights-Angabe; deutlich kürzer als e5) | 50+ | 470 MB (`model.onnx`, ONNX-Spiegel) | 118 MB (`model_quantized.onnx`, Xenova-Spiegel) + `tokenizer.json` 17,1 MB | Ebenfalls XLM-RoBERTa-SentencePiece (Vokabular 250.037) |
| `BAAI/bge-small-en-v1.5` | **MIT** | ~33,4 Mio. | 384 | 512 | **Nur Englisch** | 133,1 MB (`onnx/model.onnx` im Original-Repo) | Eigener INT8-Export des Original-Repos: **ungeprüft**; quantisierte Dritt-Exporte existieren (z. B. Xenova q4) | BERT-WordPiece, Vokabular 30.522, `vocab.txt`/`tokenizer.json` ~0,7 MB — der mit Abstand einfachste Tokenizer |
| `BAAI/bge-m3` (mehrsprachige bge-Alternative) | **MIT** | ~567–568 Mio. | 1024 | 8192 | 100+ | 2,27 GB (Gewichte; `onnx/model.onnx_data` ebenfalls ~2,3 GB) | ~570 MB (dynamisch quantisierte ONNX-Exporte Dritter, z. B. Xenova `model_quantized.onnx` 570 MB) | SentencePiece-Unigram (XLM-RoBERTa-large), Vokabular 250.002 |

Quellen E1:

- e5-small, MIT, 384-dim, 512 Tokens, 100 Sprachen, Präfix-Pflicht:
  Modellkarte `intfloat/multilingual-e5-small`
  (https://huggingface.co/intfloat/multilingual-e5-small); FP32-ONNX-Größe
  470.268.510 Byte und `tokenizer.json` 17.082.730 Byte als unveränderte
  Kopien des Original-Repos dokumentiert in
  https://huggingface.co/editrig/context-search; FP32 448,58 MB / INT8
  112,8 MB laut https://huggingface.co/Teradata/multilingual-e5-small.
- MiniLM-L12-v2, Apache-2.0, 117.654.272 Parameter, 384-dim, 50+ Sprachen:
  https://huggingface.co/sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2
  (Lizenz-Tag `apache-2.0`); FP32 470 MB / INT8 118 MB / Tokenizer 17 MB
  laut Dateilisten der ONNX-Spiegel, z. B.
  https://huggingface.co/onnx-models/paraphrase-multilingual-MiniLM-L12-v2-onnx/tree/main
  und https://huggingface.co/Xenova/paraphrase-multilingual-MiniLM-L12-v2
  (über die Sekundärzusammenstellung
  https://ai.hjlabs.in/models/xenova/paraphrase-multilingual-minilm-l12-v2).
  Die 128-Token-Grenze ist der Modellkarte/Open-Weights-Seite entnommen
  (https://theopenweights.com/news/paraphrase-multilingual-MiniLM-L12-v2-a6o7);
  ob sie für lange Tagebucheinträge per Chunking umgangen werden muss,
  ist damit faktisch entschieden: ja.
- bge-small-en-v1.5, MIT, Englisch-only, 384-dim, 512 Tokens, WordPiece
  30.522: Modellkarte `BAAI/bge-small-en-v1.5`
  (https://huggingface.co/BAAI/bge-small-en-v1.5); FP32-ONNX 133,1 MB laut
  Dateiangabe des Original-Repos, wiedergegeben in
  https://huggingface.co/sidekickd/bge-small-en-v1.5-onnx.
- bge-m3, MIT, 1024-dim, 8192 Tokens, 100+ Sprachen:
  https://huggingface.co/BAAI/bge-m3; FP32-Gewichte 2,27 GB und
  INT8-ONNX ~570 MB laut
  https://huggingface.co/Pawanpec/bge-m3-onnx-int8-all bzw.
  https://ai.hjlabs.in/models/xenova/bge-m3 (Xenova-Spiegel).
- Lizenz-Methodik: Die Lizenzangaben oben stammen aus den Lizenz-Tags und
  Modellkarten der Original-Repos, jeweils durch mindestens eine
  unabhängige Zweitquelle bestätigt. Der **Volltext der jeweiligen
  LICENSE-Datei im Original-Repo wurde in dieser Evaluation nicht
  zeilenweise geöffnet** — vor einem Bau ist die LICENSE-Datei des
  gepinnten Revisionsstands noch einmal direkt zu lesen (gleicher
  Standard wie in `docs/licenses_and_sources.md`).

### Befund

1. **Lizenzlage ist bei allen vier Kandidaten sauber.** MIT (e5-small,
   bge-small-en, bge-m3) bzw. Apache-2.0 (MiniLM-L12-v2) erlauben
   Weiterverbreitung als herunterladbares Pack; es gibt keinen
   Lizenz-Blocker wie bei Syncfusion (E2/CS7) und keinen
   Betreiber-Entscheidungsbedarf. Lizenztext + Attribution müssen dem Pack
   beigelegt werden.
2. **bge-small-en-v1.5 fällt trotz bester Größe raus.** 33 Mio. Parameter
   und 133 MB FP32 sind attraktiv, aber das Modell ist Englisch-only.
   Tagebuch-Texte in LiveFlow sind mehrsprachig (40 UI-Sprachen); ein
   Englisch-Modell würde für den Kern-Anwendungsfall (u. a. Arabisch,
   Deutsch) keine semantische Suche liefern. Kein ehrlicher Kandidat.
3. **bge-m3 fällt trotz bester Sprach-/Kontextwerte raus.** 2,27 GB FP32
   bzw. ~570 MB INT8, 1024 Dimensionen und ein XLM-R-large-Encoder sind
   für ein *optionales Tagebuch-Pack* auf Telefonen unverhältnismäßig
   (Download, RAM, Latenz — konkrete Geräte-Latenz **ungeprüft**, aber
   die Gewichtsgröße allein disqualifiziert es als „small"-Pack).
4. **Übrig bleiben e5-small und MiniLM-L12-v2 — fast baugleich.**
   Beide ~118 Mio. Parameter, 384 Dimensionen, FP32-ONNX ~470 MB,
   INT8 ~113–118 MB, plus ~17 MB Tokenizer-Daten. Unterschiede:
   - e5-small: 512 statt 128 Tokens Kontext (Tagebucheinträge bis
     `maxContentChars = 20000` Zeichen müssen in beiden Fällen gechunkt
     werden, bei MiniLM deutlich feiner), 100 statt 50+ Sprachen,
     dafür Präfix-Disziplin (`query: `/`passage: `) nötig.
   - MiniLM-L12-v2: Apache-2.0 statt MIT (für dieses Projekt gleichwertig),
     kein Präfix nötig, dafür nur 128 Tokens pro Chunk.
   Für mehrsprachige Tagebücher ist **e5-small der stärkere Kandidat**
   (Sprachabdeckung + Kontext); MiniLM ist die gleich große Alternative,
   falls e5 in einem späteren Qualitätstest auf eigenen Beispieldaten
   schlechter abschneidet (so ein Test wurde hier **nicht** durchgeführt —
   Qualitätsvergleich auf Tagebuch-ähnlichen ar/de/en-Texten ist
   **ungeprüft**).
5. **Offizielle ONNX-Exporte existieren.** Das Original-Repo von e5-small
   enthält einen `onnx/`-Ordner inkl. quantisierter Varianten und
   `tokenizer.json`/`sentencepiece.bpe.model`; für MiniLM-L12-v2 liegt der
   ONNX-Export im Original-Repo bzw. in etablierten Spiegeln (Xenova).
   Es muss also kein Modell selbst konvertiert werden; zu pinnen sind
   Revision + SHA-256 der konkreten Dateien (Vorgehen wie bei den
   bestehenden Packs).
6. **Das eigentliche Problem ist der Tokenizer, nicht das Modell.**
   Beide verbliebenen Kandidaten nutzen SentencePiece-Unigram über ein
   ~250k-Vokabular mit Normalisierung (precompiled charsmap). In reinem
   Dart existiert dafür in diesem Repo **nichts** (kein Tokenizer-Code
   vorhanden; die einzige Tokenizer-Erwähnung ist eine Heuristik im
   Chat-Kontext). Ehrliche Einschätzung der Optionen:
   - **Tokenizer nativ in C++ neben die ONNX-Session legen**
     (SentencePiece-Bibliothek): funktioniert, ist aber eine weitere
     native Abhängigkeit mit eigener Lizenz-/Build-Prüfung
     (SentencePiece-Lizenz hier **ungeprüft**) und vergrößert das
     native Modul.
   - **Tokenizer in Dart nachbauen** (Unigram-Viterbi über
     `tokenizer.json`, inkl. Normalisierung): machbar — das Format ist
     dokumentiert und die Daten liegen als JSON vor —, aber der
     fehleranfälligste Teil des ganzen Pakets. Byte-exakte Parität zum
     Referenz-Tokenizer muss per Testkorpus (mehrsprachig, inkl.
     Arabisch und diakritischer/Sonderzeichen-Fälle) bewiesen werden;
     ein still falsch tokenisierendes Modell liefert still schlechte
     Vektoren, ohne Fehlermeldung. Aufwand: größter Einzelposten, nicht
     „nebenbei".
   - WordPiece (bge-small) wäre in Dart trivial — hilft aber nicht, weil
     das Modell Englisch-only ist (Punkt 2).
7. **ONNX-Laufzeit: Bibliothek vorhanden, allgemeine Brücke nicht.**
   Verifiziert im Repo:
   - `libonnxruntime.so` (ONNX Runtime **1.22.0**, offizielles Maven-AAR,
     MIT — bereits in `docs/licenses_and_sources.md` verifiziert) wird
     über `app/android/native_piper` in die APK gepackt
     (`jniLibs.srcDirs("../third_party/onnxruntime-android/jni")`).
     Die native Bibliothek muss also **nicht** neu beschafft werden.
   - Aber: Die ONNX-Session liegt **innerhalb** von libpiper
     (`piper_synthesizer`); die eigene C-Schnittstelle
     `app/android/native_piper/src/main/cpp/lf_piper.h` exponiert
     ausschließlich `lf_piper_load/synthesize/unload` für Piper-Stimmen.
     Es gibt **keine** allgemeine „ONNX-Session laden, Tensor rein,
     Tensor raus"-Brücke — weder in C++ noch in `NativeAi.kt`
     (dort nur LLM/Whisper/Piper-Fassaden) noch auf der Dart-Seite
     (Piper läuft über einen zweckgebundenen MethodChannel
     `com.fouaadai.liveflow/tts_audio`).
   - Folge: Für Embeddings ist ein **neues natives Modul** nach dem
     bestehenden Muster (`:native_embed`, CMake importiert dieselbe
     gepinnte `libonnxruntime.so`) plus neuer MethodChannel plus
     Dart-Service zu bauen. Das ist begrenzte, bekannte Arbeit — aber
     eben Neubau, keine Wiederverwendung einer fertigen Brücke.
8. **Integration in die bestehende Suche ist vorbereitet, aber nicht
   kostenlos.** `diary_embeddings` speichert bereits `model_name` pro
   Vektor, und `vectorSearch` parametrisiert Dimension und Modellname —
   ein zweites Modell (384-dim) kann also neben `liveflow-ngram-v1`
   (128-dim) koexistieren, ohne das Bestandsschema zu brechen. Nötig
   wären trotzdem: Backfill/Re-Embedding aller Einträge nach
   Pack-Download, Chunking langer Einträge (512-Token-Grenze), ehrliche
   UI-Kennzeichnung (semantische Suche nur mit Pack aktiv; ohne Pack
   bleibt der heutige Stand), und der N-Gramm-Pfad muss als Fallback
   erhalten bleiben (er ist zugleich der Python-kompatible Bestand).

### Urteil E1: **Bauen — aber später** (nicht in dieser Phase)

Lizenz, Modellgröße (INT8 ~113–118 MB + ~17 MB Tokenizer) und
ONNX-Verfügbarkeit sind für `intfloat/multilingual-e5-small` sauber
geklärt, und die Laufzeit-Bibliothek ist schon im Build. Was das Paket
von „baubar in dieser Phase" trennt, sind die zwei größten und
fehleranfälligsten Teile als Neubau — native generische ONNX-Brücke und
vor allem ein paritätsgeprüfter SentencePiece-Tokenizer — plus ein
fehlender Qualitätsnachweis auf eigenen Tagebuch-Daten. Das ist ein
eigenes, zusammenhängendes Change-Set, kein Phase-4-Mitläufer.

### Bauplan-Skizze E1 (für „später")

1. **Modellentscheid festnageln:** e5-small, gepinnte Revision,
   INT8-ONNX (`onnx/model_qint8_*.onnx` bzw. verifizierter dynamischer
   INT8-Export) + `tokenizer.json`; SHA-256 in der Pack-Manifest-Struktur
   hinterlegen; LICENSE (MIT) direkt aus der gepinnten Revision lesen
   und ins Pack übernehmen. Pack-Größe gesamt grob **~135 MB**
   (Modell ~118 MB + Tokenizer ~17 MB).
2. **Qualitäts-Gate vor Code:** Offline-Testskript (Python, außerhalb der
   App) mit ~30–50 handgeschriebenen Tagebuch-ähnlichen
   Query/Eintrag-Paaren in ar/de/en (+ Dialekt-/Arabizi-Fälle):
   Findet e5 die Paraphrase, die das N-Gramm-Verfahren verfehlt?
   Erst bei klarem Gewinn weiterbauen.
3. **Natives Modul `:native_embed`** nach dem Muster von
   `:native_piper`: CMake importiert die bereits gepinnte
   `libonnxruntime.so` 1.22.0; kleine C-API
   (`lf_embed_load/run/unload`) mit Ort::Session, Mean-Pooling über die
   Attention-Mask und L2-Normalisierung nativ oder in Dart (eines von
   beiden, getestet); JNI-Fassade in `NativeAi.kt`-Stil erweitern.
4. **Tokenizer:** SentencePiece-Unigram in Dart gegen `tokenizer.json`,
   inkl. `query: `/`passage: `-Präfixen; Paritäts-Testkorpus gegen den
   Referenz-Tokenizer (HF `tokenizers`) mit festen Soll-Token-IDs für
   einen mehrsprachigen Satzsatz — kein Merge ohne bestandenen
   Paritätstest.
5. **Dart-Anbindung:** neuer MethodChannel + `EmbeddingService`
   (Pack-Erkennung über das bestehende Pack-System, Lade-/Fehlerzustände
   ehrlich wie bei Piper); `DiaryService` erhält einen injizierbaren
   Embedder analog zum Python-`embed_fn`-Muster: mit Pack e5 (384-dim,
   eigener `model_name`), ohne Pack unverändert `liveflow-ngram-v1`.
6. **Datenpflege:** Backfill-Job, der nach Pack-Aktivierung alle
   Bestandseinträge neu embeddet (Chunking bei >512 Tokens, Mittelung
   oder erster Chunk — Entscheidung im Bau dokumentieren, nicht still
   treffen); Suche fragt nur Vektoren des aktiven Modells ab.
7. **Tests/Absicherung:** Dart-Unit-Tests (Pooling, Chunking, Fallback),
   nativer Host-Test des Moduls (Muster der bestehenden Host-Builds),
   CI-Lauf; `docs/licenses_and_sources.md` um Modell + ONNX-Runtime-
   Wiederverwendung ergänzen.
   Grobe Größenordnung: ein eigenes Change-Set in der Größenordnung der
   bisherigen mittleren Change-Sets; der Tokenizer (Schritt 4) ist der
   kritische Pfad.

---

## E2 — PDF-Text-Extraktion für den Reader

### Ausgangsbehauptung, korrigiert

Die in CS7 und im Aufgabenkontext stehende Annahme „`PdfRenderer` liefert
nur Bitmaps, keinen Text-Layer" ist **nur für die klassische API richtig**
und seit Android 15 (API 35) überholt. Beides ist aus der offiziellen
Android-Dokumentation belegbar:

- **Klassischer `PdfRenderer` (API 21–34):** Die gesamte öffentliche
  Fläche ist: Konstruktor aus einem *seekable* `ParcelFileDescriptor`,
  `getPageCount()`, `openPage(index)`, `Page.render(Bitmap, …)`,
  `close()`. Es gibt **keine** Text-, Such- oder Formular-Methode.
  Der Konstruktor wirft `SecurityException`, „if the file requires a
  password or the security scheme is not supported".
  Quelle: https://developer.android.com/reference/android/graphics/pdf/PdfRenderer
- **`PdfRenderer` ab API 35 (Android 15, „V"):** Die Klasse wurde
  (als Mainline-Modul) neu aufgebaut und hat u. a.
  `PdfRenderer.Page.getTextContents()` („Return list of
  `PdfPageTextContent` found on the page, ordered left to right and top
  to bottom"), `searchText(query)`, `selectContent(...)`,
  `getPdfFormType()`, `getFormWidgetInfos()`, sowie einen
  passwortfähigen Konstruktor `PdfRenderer(ParcelFileDescriptor,
  LoadParams)` (`SecurityException` bei falschem Passwort).
  Quellen: https://developer.android.com/reference/android/graphics/pdf/PdfRenderer
  und https://developer.android.com/reference/android/graphics/pdf/PdfRenderer.Page
- **`PdfRendererPreV` / AndroidX PDF:** Dieselbe erweiterte Fläche wird
  über `PdfRendererPreV` auf Geräten ab API 30/31 nur mit passender
  SDK-Extension (S Extensions ≥ 13) verfügbar; die Jetpack-Bibliothek
  `androidx.pdf` kapselt das, ist aber nach den vorliegenden Angaben
  noch im Alpha-Stadium (1.0.0-alpha19) mit eigener Mindest-API-Lage.
  Quellen (Sekundär, nicht die offizielle Doku):
  https://medium.com/@lucf15/a-field-guide-to-androids-pdf-rendering-apis-what-you-get-on-each-version-and-what-to-call-5095479975ae
  und AndroidX-Hinweise in
  https://www.itechguides.com/how-to-render-pdfs-in-android-a-complete-guide/.
  Die genaue Verfügbarkeitsmatrix (Gerät × OS × Extension-Version) ist
  damit **nicht abschließend verifiziert** — sie ist geräteabhängig und
  von der App nicht beeinflussbar.

Für LiveFlow heißt das: Die App läuft auch auf Geräten unter API 35
(`:native_piper` deklariert `minSdk = 24`; das App-Modul übernimmt
`flutter.minSdkVersion` — der exakte Wert ist in dieser Evaluation
**ungeprüft**, liegt aber unter 35). Ein PDF-Import, der sich auf
`getTextContents()` stützt, würde also **nur auf einem Teil der
installierten Geräte überhaupt Text liefern** und auf dem Rest auf den
Bitmap-Weg (OCR) angewiesen sein.

### Kandidaten-Tabelle E2

| Weg | Liefert | Lizenz | Geräteabdeckung | Bewertung |
|---|---|---|---|---|
| Klassischer `PdfRenderer` (API 21+) + OCR über Bitmaps | Seiten-Bitmaps (ARGB_8888), sonst nichts | Plattform-API, keine Zusatzlizenz | Alle Geräte ab API 21 | Text entsteht **ausschließlich** per OCR — auch für PDFs mit eingebettetem Text-Layer; Qualität = OCR-Qualität |
| `PdfRenderer` API 35+ (`getTextContents`) | Echten Text-Layer pro Seite, geordnet links→rechts, oben→unten; Suche; Formular-*Typ/Infos* | Plattform-API | Nur Android 15+ (plus Teilmenge älterer Geräte über PreV/Extensions, siehe oben) | Sauber für Text-PDFs — aber nur auf einem Teil der Geräte |
| Tesseract (OCR-Engine, nativ) | Text aus Bitmaps, 100+ Sprachen laut Projektangabe, `traineddata` je Sprache nötig | **Apache-2.0** (LICENSE im Repo `tesseract-ocr/tesseract`; Abhängigkeit Leptonica BSD-2-Clause) | Alle Geräte (eigene native Bibliothek, arm64) | Lizenz sauber; Engine + Sprachdaten sind ein neues natives Modul + neue Packs; Qualität bei Scans/layoutlastigen Seiten schwankend |
| `syncfusion_flutter_pdf` (CS7-Stand) | Echte Text-Extraktion in Dart, geräteunabhängig | **Kommerziell**; Community License = Inhaber-Entscheidung, nicht gefallen | Alle Geräte | Unverändert keine Implementierungs-, sondern eine Lizenz-Entscheidung des Inhabers; diese Evaluation ändert daran nichts |
| Reiner-Dart-PDF-Parser (Eigenbau) | Theoretisch Text-Layer | — | — | Bereits in CS7 ausgeschlossen (handgeschriebener Minimal-Parser); diese Evaluation findet keinen neuen Grund, das zu revidieren: PDF-Content-Streams, Font-Encoding/ToUnicode-CMaps und Kompression machen einen ehrlichen Parser zu einem eigenen Projekt |

Quellen E2 (ergänzend): Tesseract-Lizenz Apache-2.0:
https://github.com/tesseract-ocr/tesseract (LICENSE-Datei und
README-Abschnitt „License" im Repo).

### Befund

1. **Es gibt keinen geräteübergreifend einheitlichen freien Weg.**
   Der ehrliche Import müsste zweigleisig fahren: Text-Layer per API 35+
   wo vorhanden, OCR über Bitmaps überall sonst (und für Scan-PDFs auch
   auf API-35-Geräten). Zwei Extraktionspfade mit unterschiedlicher
   Textqualität, unterschiedlicher Fehlerfläche und unterschiedlichem
   Verhalten pro Gerät — für eine App, deren Reader importierte Bücher
   als gleichwertige Kapitel mit Vorlese-Funktion behandelt, ist das
   ein dauerhafter Support- und Ehrlichkeits-Nachteil: Dasselbe PDF
   ergäbe auf zwei Geräten verschiedene Bücher.
2. **Unerreichbare bzw. nur teilweise erreichbare PDF-Klassen:**
   - **Verschlüsselte/passwortgeschützte PDFs:** klassischer Renderer →
     `SecurityException`, kein Import. API 35+ könnte Passwörter über
     `LoadParams`, bräuchte dafür aber eine Passwort-Eingabe-UX und
     bleibt eine Teilgeräte-Funktion. Nicht unterstützte
     Sicherheitsverfahren scheitern auf allen Wegen.
   - **Formulare (AcroForm/XFA):** Ausfüll-*Werte* sind kein Fließtext.
     Die API-35-Fläche meldet nur Formular-Typ und Widget-Infos; eine
     verlässliche Extraktion der Feldwerte als Lesetext ist damit nicht
     belegt (**ungeprüft**, ob `getTextContents()` gerenderte Feldwerte
     enthält). XFA-Formulare sind zusätzlich ein bekannter
     Sonderfall — als Reader-Text ehrlich als nicht unterstützt zu
     führen.
   - **Scans ohne Text-Layer:** nur per OCR erreichbar, mit deren
     Fehlerrate; mehrspaltige Layouts, Tabellen und handschriftliche
     Inhalte bleiben qualitativ unsicher. Arabische Scans hängen am
     jeweiligen `traineddata`-Bestand (Verfügbarkeit/Qualität von
     `ara.traineddata` im Einzelnen **ungeprüft**).
   - **PDFs ohne ToUnicode-Mapping / mit kaputtem Encoding:** Der
     Text-Layer kann trotz vorhandenem Text unbrauchbare Zeichen liefern;
     `getTextContents()` kann das nicht reparieren (nur OCR über die
     Bitmap könnte es, mit eigenen Fehlern). Anteil in realen
     Beständen **ungeprüft**.
3. **OCR wäre ein kompletter Neubau, keine Ergänzung.** Im Repo existiert
   keine OCR-Komponente (Repo-weite Suche, siehe oben). Tesseract hieße:
   neues natives Modul (Tesseract + Leptonica für arm64 bauen/pinnen,
   CMake-Muster wie bei Piper), `traineddata`-Packs pro Sprache im
   bestehenden Pack-System, Bitmap-Rendering-Pfad über einen neuen
   Kotlin-MethodChannel (`PdfRenderer` ist Plattform-API, aus Dart nicht
   direkt erreichbar), DPI-/Speicher-Disziplin pro Seite und eine
   Qualitäts-/Fortschritts-UX für lange Bücher. Das ist von der
   Größenordnung her mit dem Piper-Einbau vergleichbar — für eine
   Funktion, die auf Altgeräten trotzdem nur OCR-Qualität liefert.
4. **Vergleich zum CS7-Stand:** CS7 sagte „kein sauberer freier
   Offline-Weg" — das war für den damaligen Wissensstand (nur klassischer
   `PdfRenderer` betrachtet) korrekt, ist aber seit API 35 **zu pauschal**:
   Für Text-PDFs auf Android-15+-Geräten existiert inzwischen ein freier,
   lizenzsauberer Plattform-Weg ganz ohne Syncfusion. Die CS7-Schluss-
   folgerung (PDF nicht in `bookFormats` versprechen) bleibt trotzdem
   richtig, weil der Weg nicht für alle unterstützten Geräte gilt und
   der Restweg (OCR) ein eigenes Großpaket ist. Die CS7-Formulierung in
   `docs/licenses_and_sources.md` („es gibt keinen sauberen Weg") sollte
   bei nächster Gelegenheit um den API-35-Vorbehalt präzisiert werden —
   das ist eine Doku-Korrektur, keine Codeänderung, und wurde hier
   **nicht** vorgenommen (diese Evaluation schreibt nur diese Datei).

### Urteil E2: **Nicht sauber umsetzbar in dieser Phase — später, zweigeteilt**

Ein ehrlicher PDF-Import für *alle* unterstützten Geräte ist in dieser
Phase nicht zu haben: Der freie Plattform-Textweg (API 35+) deckt nur
einen Teil der Geräte ab, und der universelle Restweg ist ein neues
OCR-Großmodul. PDF in `bookFormats` aufzunehmen, hieße heute, ein
Versprechen zu machen, dessen Einlösung vom Gerät des Nutzers abhängt.
`bookFormats = ['txt', 'epub', 'md']` bleibt der ehrliche Stand.

### Bauplan-Skizze E2 (für „später")

1. **Schritt 1 (klein, eigenständig baubar): PDF-Textimport nur über den
   Text-Layer, mit harter Geräteweiche.**
   - Neuer Kotlin-MethodChannel (Muster der bestehenden Channels):
     Datei seekable öffnen, ab API 35 `getTextContents()` pro Seite,
     Seiten als Kapitel in das bestehende `ImportedBookData`-Format
     überführen; `BookImport`/`ReaderService` um Format `pdf`
     erweitern — **nur** hinter einem Capability-Check.
   - Unter API 35 bzw. ohne Extension: Import wird mit ehrlicher
     Meldung abgelehnt („PDF-Textimport braucht Android 15+ auf diesem
     Gerät") statt still zu scheitern; `bookFormats` bleibt dynamisch
     bzw. die UI zeigt die Einschränkung vor der Dateiauswahl.
   - Leere `getTextContents()`-Ergebnisse (Scan-PDF) → ehrliche Meldung
     „kein Text-Layer gefunden", kein still importiertes leeres Buch.
   - Passwort-PDFs: zunächst Ablehnung mit Meldung; Passwort-UX nur als
     eigener Folgeschritt.
   - Tests: Fixture-PDFs (Text-Layer mehrsprachig inkl. Arabisch,
     Scan-PDF, verschlüsseltes PDF, Formular-PDF) mit definiertem
     Erwartungsverhalten je Klasse.
2. **Schritt 2 (groß, nur bei echtem Bedarf): OCR-Pack.**
   Tesseract (Apache-2.0) als neues natives Modul + `traineddata` als
   Sprach-Packs; Bitmap-Pfad über denselben Kotlin-Channel
   (`Page.render` in ausreichender DPI, seitenweise, Speicher gedeckelt
   durch Verarbeitung Seite für Seite); Einsatz nur für Seiten ohne
   Text-Layer bzw. auf Geräten ohne API-35-Weg; OCR-Herkunft pro Kapitel
   ehrlich markieren (Fehler möglich). Erst nach Schritt 1 und nur,
   wenn Scan-PDFs ein belegter Nutzerbedarf sind.
3. **Unberührt davon:** Die Syncfusion-Option bleibt, was sie in CS7
   war — eine Lizenz-Entscheidung des Inhabers. Fällt sie je positiv,
   wäre sie der einzige *geräteunabhängige Dart-Weg* und würde Schritt 1
   ersetzen, nicht ergänzen.

---

## Zusammenfassung der Urteile

| Evaluation | Urteil | Kernsatz |
|---|---|---|
| E1 Embedding-Pack | **Bauen — aber später** | e5-small (MIT, 384-dim, INT8 ~118 MB) ist lizenz- und größensauber; native ONNX-Brücke + SentencePiece-Tokenizer-Parität + Qualitäts-Gate sind ein eigenes Change-Set. |
| E2 PDF-Extraktion | **Nicht sauber in dieser Phase — später, zweigeteilt** | Freier Text-Weg existiert erst ab API 35 und damit nicht geräteübergreifend; Universalausweg OCR ist ein Großmodul. Ehrlicher erster Schritt später: API-35-Textimport mit harter Geräteweiche. |

## Ausdrücklich ungeprüft geblieben

- Volltext der LICENSE-Dateien der vier Embedding-Modelle in der jeweils
  zu pinnenden Revision (Lizenz-Tags/Modellkarten + Zweitquellen geprüft).
- Embedding-Qualität (e5 vs. MiniLM) auf tagebuchähnlichen ar/de/en-Texten;
  Geräte-Latenz/RAM aller Modelle auf Zielgeräten.
- SentencePiece-Bibliotheks-Lizenz und Dart-Tokenizer-Aufwand im Detail
  (nur Größenordnung eingeschätzt).
- Exakter `minSdk`-Wert des App-Moduls (übernimmt Flutter-Default) und
  die reale Geräteverteilung der Nutzerbasis (API 35+ vs. darunter).
- Ob `getTextContents()` gerenderte Formular-Feldwerte enthält; Anteil
  von PDFs mit defektem Text-Encoding in realen Beständen.
- Qualität/Verfügbarkeit einzelner Tesseract-`traineddata` (insb.
  Arabisch) auf Scan-PDFs.
