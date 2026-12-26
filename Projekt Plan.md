
🎯 Die korrigierte Produktvision: Dein persönlicher, sprachgesteuerter KI-Desktop

Statt nur vorprogrammierter Text-Templates wird dein Board zu einem interaktiven, sprechenden und denkenden Begleiter. Die Kernidee bleibt: Ein elegantes Touch-Display auf dem Schreibtisch, das dich proaktiv unterstützt und auf Zuruf komplexe Aufgaben löst.

Die neue Kern-Architektur:

· Pro-Modus (Dein „ChatGPT“-Erlebnis): Über die OpenRouter-API wird das Modell GLM 5.3 Flash angebunden. OpenRouter bietet dieses Modell in einer kostenlosen Version an (z-ai/glm-5.3-flash:free), sodass du auch hierfür keine API-Gebühren zahlen musst.
· Lokaler Sprachassistent („Always-On“): Die gesamte Sprachsteuerung (STT) und Sprachausgabe (TTS) läuft offline und privat auf dem Raspberry Pi 5. Das System hört per Mikrofon zu, wandelt deine Sprache in Text um, versteht dich und antwortet dir mit einer natürlichen Stimme – ganz ohne Cloud-Zwang.
· Kostenlose Live-Dienste: Dein Board zieht sich aktuelle Wetterdaten für Berlin (via Open-Meteo) und die neuesten Nachrichten (via ntv-MCP oder Tagesschau-API) – ohne API-Schlüssel und ohne Kosten.

---

🛠️ Die aktualisierte Software-Architektur (4 Säulen)

Dein System besteht nun aus vier intelligenten Modulen, die perfekt zusammenspielen:

1. 🎤 Lokale Sprach-Pipeline (Das „Ohr“ und der „Mund“)
   · Speech-to-Text (STT): Whisper.cpp (eine C++-Portierung von OpenAIs Whisper-Modell) läuft hocheffizient auf dem Pi 5 und wandelt deine Sprache in Text um.
   · Text-to-Speech (TTS): Piper erzeugt eine natürliche, lokal generierte Stimme, die deine Antworten vorliest.
   · Orchestrierung: Das Projekt LUMO zeigt, wie man diese Pipeline auf einem Raspberry Pi 5 mit 8 GB RAM zu einer vollständig offline funktionierenden Einheit verbindet.
2. ☁️ KI-Gehirn (Pro-Modus – Die „Intelligenz“)
   · Anbindung: Eine API-Anfrage (z. B. via Python requests) geht an den OpenRouter-Endpunkt für GLM 5.3 Flash.
   · Funktion: Es verarbeitet deine per Sprache gestellten Fragen, führt Code aus, analysiert Bilder (Multimodalität) und generiert die Antwort, die dann lokal vorgelesen oder angezeigt wird.
3. 🌐 Kostenlose Datenquellen (Die „Sinne“ für die Außenwelt“)
   · Wetter (Berlin): Open-Meteo liefert präzise Wetterdaten und Vorhersagen. Kein API-Key erforderlich.
   · Nachrichten: ntv-mcp ist ein Server, der die offiziellen RSS-Feeds von n-tv.de ausliest. Kein Schlüssel, kein Login. Alternativ kannst du die Tagesschau-API für deutsche Nachrichten nutzen.
4. 🖥️ Canvas & Touch-Engine (Die „Anzeige“)
   · Bleibt bestehen: Stellt die vom KI-Modell generierten Inhalte (Text, Diagramme, Bilder) als flüssige, animierte Darstellung auf dem Display dar.

---

📋 Der korrigierte Projektplan (5 Phasen)

Phase 1: Hardware-Setup & Basis-OS

· Ziel: Dein Pi 5 läuft mit Display, Audio und einer stabilen Linux-Basis.
· Schritte:
  1. Aufbau: Montiere den Active Cooler, verbinde das DSI-Display und das USB-Audio-Codec.
  2. OS: Installiere Raspberry Pi OS (64-bit) auf der microSD-Karte.
  3. Audio-Test: Prüfe mit arecord -l und aplay -l, ob Mikrofon und Lautsprecher erkannt werden.

Phase 2: Die lokale Sprach-Pipeline (Offline)

· Ziel: Dein Board versteht dich und kann sprechen – ohne Internet.
· Schritte:
  1. STT mit Whisper.cpp: Lade das Modell ggml-tiny.bin oder ggml-base.bin herunter. Kompiliere whisper.cpp und teste die Transkription deiner Stimme über das Mikrofon.
  2. TTS mit Piper: Lade eine deutsche Stimmdatei (z. B. de_DE-thorsten-medium.onnx) herunter und installiere piper. Teste die Sprachausgabe über die Lautsprecher.
  3. Orchestrierung: Baue ein Python-Skript, das kontinuierlich zuhört, bei Sprachaktivität whisper.cpp aufruft und das Ergebnis an die nächste Stufe weitergibt.

Phase 3: Die Intelligenz (GLM 5.3 Flash via OpenRouter)

· Ziel: Dein Board kann denken und chatten.
· Schritte:
  1. API-Key: Erstelle einen kostenlosen Account auf OpenRouter.ai und generiere einen API-Schlüssel.
  2. API-Call: Schreibe ein Python-Skript, das den erkannten Text an die OpenRouter-API sendet. Nutze das Modell z-ai/glm-5.3-flash:free. Teste die Antwort im Terminal.
  3. Integration: Verbinde die Pipeline: Spracheingabe → Whisper.cpp (Text) → OpenRouter (Antwort) → Piper (Sprachausgabe).

Phase 4: Kostenlose Live-Dienste (Wetter & Nachrichten)

· Ziel: Dein Board wird nützlich.
· Schritte:
  1. Wetter-Modul: Implementiere eine Funktion, die bei Fragen wie „Wie wird das Wetter in Berlin?“ die Open-Meteo-API abfragt.
  2. Nachrichten-Modul: Binde den ntv-mcp-Server ein oder parse die RSS-Feeds von n-tv.de / tagesschau.de, um die neuesten Schlagzeilen abzurufen und vorzulesen.

Phase 5: Gehäuse, Touch-UI & Finalisierung

· Ziel: Ein fertiges, schickes Produkt.
· Schritte:
  1. UI-Design: Entwickle eine einfache Touch-Oberfläche (z. B. mit Kivy), die den Chat-Verlauf und die visualisierten Antworten (Diagramme, Tabellen) anzeigt.
  2. Gehäuse: Drucke ein 3D-Gehäuse mit Aussparungen für Display, Button, USB-C und Magnete.
  3. Integration: Verknüpfe alle Module zu einem autarken System, das beim Booten automatisch startet.

---

💡 Wichtige Erkenntnisse & Tipps

· GLM 5.3 Flash ist kostenlos: Über OpenRouter kannst du das Modell z-ai/glm-5.3-flash:free ohne Kosten nutzen. Es ist ein leistungsstarkes, multimodales Modell, das für Codierung und Agenten-Aufgaben optimiert ist.
· Alles bleibt privat: Deine Sprachdaten verlassen niemals dein Gerät, da sowohl STT als auch TTS lokal auf dem Pi 5 laufen.
· Berlin-spezifische Dienste: Die Kombination aus Open-Meteo (Wetter) und ntv-MCP (Nachrichten) gibt dir einen kostenlosen, lokalen Nachrichten- und Wetter-Überblick.
· LUMO als Referenz: Das LUMO-Paper zeigt, dass ein vollständig offline-fähiger Voice-Assistant auf einem Pi 5 mit 8 GB RAM machbar ist – mit Latenzen von 2–4 Sekunden. Das ist der perfekte Beweis für die Machbarkeit deines Projekts.

Dieser korrigierte Plan gibt dir eine klare, kostenbewusste und technisch fundierte Roadmap für dein LiveFlow Board. Viel Erfolg bei der Umsetzung!