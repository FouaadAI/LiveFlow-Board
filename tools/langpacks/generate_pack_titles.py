#!/usr/bin/env python3
"""Generate the localized pack titles (`titles`) of liveflow_manifest.json.

Pack-title localization (Fouaad's decision, 2026-12-30 — the last open
item of the A1-A14 closing set). The manifest schema gains an additive,
optional `titles` map per pack (schema 1, same pattern as the earlier
`lang`/`content_area`/`audio` additions): language code -> display
title. The existing `title` stays the canonical English title.

Provenance of the title data — nothing here is fetched or invented:

* Language packs (`quran.<lang>`, `adhkar.<lang>`, `kids.<lang>`,
  `recipes.<lang>`) are COMPOSED, not free-translated:
  `<area form in the UI language> — <endonym of the pack language>`.
  The endonyms are the app's own `LiveFlowI18n.nativeNames` (the same
  names the settings picker and coverage badges show). The adhkar and
  recipes area forms are read live from `assets/data/i18n.json`
  (`packs.area.adhkar` / `packs.area.recipes` — bare nouns, already
  singular). Quran and kids need a singular title form ("Quran
  translation", "Kids vocabulary" vs. the plural section labels), so
  their forms are tabled below, derived per language from the shipped
  `packs.area.quran` / `packs.area.kids` labels.
* The six translatable base packs are tabled below as faithful
  translations of their canonical English titles.
* The two model packs (`model.gemma-4-e2b`, `model.whisper`) carry
  proper names + technical size labels; their `titles` repeat the
  canonical title in every language (documented exception — a model
  name is not translated).

The script FAILS LOUDLY on any pack it has no verified title source
for — a missing localization must surface, never be filled silently.

Usage: python3 tools/langpacks/generate_pack_titles.py
Rewrites app/assets/data/liveflow_manifest.json in place (indent 2,
UTF-8) and sets manifest_version + channel_versions.manifest to
2026.12.30.1.
"""

import json
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent / "app"
MANIFEST_PATH = APP / "assets" / "data" / "liveflow_manifest.json"
I18N_PATH = APP / "assets" / "data" / "i18n.json"

MANIFEST_VERSION = "2026.12.30.1"

# The 40 app languages, in i18n.json order (keys of the `titles` maps).
LANGUAGES = [
    "ar", "bg", "bn", "cs", "da", "de", "el", "en", "en-GB", "es",
    "fa", "fi", "fr", "he", "hi", "hr", "hu", "id", "it", "ja",
    "ko", "ms", "nl", "no", "pl", "pt", "ro", "ru", "sk", "sr",
    "sv", "sw", "ta", "te", "th", "tr", "uk", "ur", "vi", "zh",
]

# Endonyms — mirror of LiveFlowI18n.nativeNames (lib/core/i18n/i18n.dart).
ENDONYMS = {
    "ar": "العربية", "bg": "Български", "bn": "বাংলা", "cs": "Čeština",
    "da": "Dansk", "de": "Deutsch", "el": "Ελληνικά", "en": "English",
    "en-GB": "English (UK)", "es": "Español", "fa": "فارسی",
    "fi": "Suomi", "fr": "Français", "he": "עברית", "hi": "हिन्दी",
    "hr": "Hrvatski", "hu": "Magyar", "id": "Bahasa Indonesia",
    "it": "Italiano", "ja": "日本語", "ko": "한국어",
    "ms": "Bahasa Melayu", "nl": "Nederlands", "no": "Norsk",
    "pl": "Polski", "pt": "Português", "ro": "Română",
    "ru": "Русский", "sk": "Slovenčina", "sr": "Српски",
    "sv": "Svenska", "sw": "Kiswahili", "ta": "தமிழ்", "te": "తెలుగు",
    "th": "ไทย", "tr": "Türkçe", "uk": "Українська", "ur": "اردو",
    "vi": "Tiếng Việt", "zh": "中文",
}

# Singular pack-title form of the quran area per UI language, derived
# from the shipped plural section label `packs.area.quran`.
QURAN_FORMS = {
    "ar": "ترجمة القرآن", "bg": "Превод на Корана",
    "bn": "কুরআনের অনুবাদ", "cs": "Překlad Koránu",
    "da": "Koran-oversættelse", "de": "Quran-Übersetzung",
    "el": "Μετάφραση Κορανίου", "en": "Quran translation",
    "en-GB": "Quran translation", "es": "Traducción del Corán",
    "fa": "ترجمه قرآن", "fi": "Koraanin käännös",
    "fr": "Traduction du Coran", "he": "תרגום הקוראן",
    "hi": "क़ुरआन का अनुवाद", "hr": "Prijevod Kur'ana",
    "hu": "Korán-fordítás", "id": "Terjemahan Al-Qur'an",
    "it": "Traduzione del Corano", "ja": "クルアーンの翻訳",
    "ko": "쿠란 번역", "ms": "Terjemahan Al-Quran",
    "nl": "Koranvertaling", "no": "Koran-oversettelse",
    "pl": "Tłumaczenie Koranu", "pt": "Tradução do Alcorão",
    "ro": "Traducere a Coranului", "ru": "Перевод Корана",
    "sk": "Preklad Koránu", "sr": "Превод Кур'ана",
    "sv": "Koranöversättning", "sw": "Tafsiri ya Qur'an",
    "ta": "குர்ஆன் மொழிபெயர்ப்பு", "te": "ఖురాన్ అనువాదం",
    "th": "คำแปลอัลกุรอาน", "tr": "Kur'an çevirisi",
    "uk": "Переклад Корану", "ur": "قرآن کا ترجمہ",
    "vi": "Bản dịch Kinh Qur'an", "zh": "《古兰经》译本",
}

# Singular pack-title form of the kids area per UI language ("<kids>
# vocabulary"), built on the shipped `packs.area.kids` labels.
KIDS_FORMS = {
    "ar": "مفردات الأطفال", "bg": "Детски речник",
    "bn": "শিশুদের শব্দভাণ্ডার", "cs": "Dětská slovní zásoba",
    "da": "Børneordforråd", "de": "Kinderwortschatz",
    "el": "Παιδικό λεξιλόγιο", "en": "Kids vocabulary",
    "en-GB": "Kids vocabulary", "es": "Vocabulario infantil",
    "fa": "واژگان کودکان", "fi": "Lasten sanasto",
    "fr": "Vocabulaire pour enfants", "he": "אוצר מילים לילדים",
    "hi": "बच्चों की शब्दावली", "hr": "Dječji rječnik",
    "hu": "Gyermekszókincs", "id": "Kosakata anak",
    "it": "Vocabolario per bambini", "ja": "子供の語彙",
    "ko": "어린이 어휘", "ms": "Perbendaharaan kata kanak-kanak",
    "nl": "Kinderwoordenschat", "no": "Barneordforråd",
    "pl": "Słownictwo dla dzieci", "pt": "Vocabulário infantil",
    "ro": "Vocabular pentru copii", "ru": "Детский словарь",
    "sk": "Detská slovná zásoba", "sr": "Дечји речник",
    "sv": "Barnordförråd", "sw": "Msamiati wa watoto",
    "ta": "குழந்தைகள் சொல்லகராதி", "te": "పిల్లల పదజాలం",
    "th": "คำศัพท์สำหรับเด็ก", "tr": "Çocuk kelime hazinesi",
    "uk": "Дитячий словник", "ur": "بچوں کے الفاظ",
    "vi": "Từ vựng trẻ em", "zh": "儿童词汇",
}
# Faithful translations of the six translatable base-pack titles.
# Counter-check 2026-12-30 (Fouaad's order): all 55 titles in en, ar,
# de and uk were re-read for naturalness; two "mirror download"
# calques were corrected — de "Spiegel-Download" -> "Spiegelserver-
# Download" and ar "تنزيل المرآة" -> "تنزيل من مرآة" (quran.audio.
# alafasy). All other en/ar/de/uk titles were verified clean.
# Row order per language: db.content, voice.piper,
# quran.audio.alafasy (mirror), quran.audio.alafasy.archive,
# pack.core, db.liveflow.schema. `en`/`en-GB` repeat the canonical
# titles. Proper names (LiveFlow, Piper, Alafasy) stay untranslated;
# the Quran word follows each language's own packs.area.quran label.
BASE_ROWS = {
    "ar": [
        "قواعد بيانات محتوى LiveFlow",
        "أصوات Piper (38 لغة)",
        "صوت القرآن (العفاسي) - تنزيل من مرآة لكل آية",
        "صوت القرآن (العفاسي) - أرشيف كامل دون اتصال",
        "حزمة واجهة LiveFlow الأساسية",
        "مخطط قاعدة بيانات مستخدم LiveFlow",
    ],
    "bg": [
        "Бази данни със съдържание на LiveFlow",
        "Гласове Piper (38 езика)",
        "Аудио на Корана (Алафаси) - огледално изтегляне по айяти",
        "Аудио на Корана (Алафаси) - пълен офлайн архив",
        "Основен UI пакет на LiveFlow",
        "Схема на потребителската база данни на LiveFlow",
    ],
    "bn": [
        "LiveFlow কন্টেন্ট ডাটাবেস",
        "Piper কণ্ঠস্বর (৩৮টি ভাষা)",
        "কুরআন অডিও (আলাফাসি) - আয়াত অনুযায়ী মিরর ডাউনলোড",
        "কুরআন অডিও (আলাফাসি) - সম্পূর্ণ অফলাইন আর্কাইভ",
        "LiveFlow মূল UI প্যাক",
        "LiveFlow ব্যবহারকারী ডাটাবেস স্কিমা",
    ],
    "cs": [
        "Obsahové databáze LiveFlow",
        "Hlasy Piper (38 jazyků)",
        "Audio Koránu (Alafasy) - zrcadlové stahování po ájích",
        "Audio Koránu (Alafasy) - kompletní offline archiv",
        "Základní balíček UI LiveFlow",
        "Schéma uživatelské databáze LiveFlow",
    ],
    "da": [
        "LiveFlow-indholdsdatabaser",
        "Piper-stemmer (38 sprog)",
        "Koran-lyd (Alafasy) - spejldownload pr. vers",
        "Koran-lyd (Alafasy) - komplet offlinearkiv",
        "LiveFlow kerne-UI-pakke",
        "LiveFlow-brugerdatabaseskema",
    ],
    "de": [
        "LiveFlow-Inhaltsdatenbanken",
        "Piper-Stimmen (38 Sprachen)",
        "Quran-Audio (Alafasy) - Spiegelserver-Download pro Vers",
        "Quran-Audio (Alafasy) - komplettes Offline-Archiv",
        "LiveFlow-Kern-UI-Paket",
        "LiveFlow-Benutzerdatenbank-Schema",
    ],
    "el": [
        "Βάσεις δεδομένων περιεχομένου LiveFlow",
        "Φωνές Piper (38 γλώσσες)",
        "Ήχος Κορανίου (Alafasy) - λήψη ανά στίχο από καθρέπτη",
        "Ήχος Κορανίου (Alafasy) - πλήρες αρχείο εκτός σύνδεσης",
        "Βασικό πακέτο UI του LiveFlow",
        "Σχήμα βάσης δεδομένων χρήστη LiveFlow",
    ],
    "en": [
        "LiveFlow content databases",
        "Piper voices (38 languages)",
        "Quran audio (Alafasy) - per-ayah mirror download",
        "Quran audio (Alafasy) - complete offline archive",
        "LiveFlow core UI pack",
        "LiveFlow user database schema",
    ],
    "en-GB": [
        "LiveFlow content databases",
        "Piper voices (38 languages)",
        "Quran audio (Alafasy) - per-ayah mirror download",
        "Quran audio (Alafasy) - complete offline archive",
        "LiveFlow core UI pack",
        "LiveFlow user database schema",
    ],
    "es": [
        "Bases de datos de contenido de LiveFlow",
        "Voces de Piper (38 idiomas)",
        "Audio del Corán (Alafasy) - descarga espejo por aleya",
        "Audio del Corán (Alafasy) - archivo completo sin conexión",
        "Paquete de IU principal de LiveFlow",
        "Esquema de la base de datos de usuario de LiveFlow",
    ],
    "fa": [
        "پایگاه‌های داده محتوای LiveFlow",
        "صداهای Piper (۳۸ زبان)",
        "صوت قرآن (العفاسی) - دانلود آینه‌ای به‌ازای هر آیه",
        "صوت قرآن (العفاسی) - آرشیو کامل آفلاین",
        "بسته رابط کاربری اصلی LiveFlow",
        "طرح پایگاه داده کاربر LiveFlow",
    ],
    "fi": [
        "LiveFlow-sisältötietokannat",
        "Piper-äänet (38 kieltä)",
        "Koraanin ääni (Alafasy) - peililataus jakeittain",
        "Koraanin ääni (Alafasy) - täydellinen offline-arkisto",
        "LiveFlow-ydin-UI-paketti",
        "LiveFlow-käyttäjätietokannan skeema",
    ],
    "fr": [
        "Bases de données de contenu LiveFlow",
        "Voix Piper (38 langues)",
        "Audio du Coran (Alafasy) - téléchargement miroir par verset",
        "Audio du Coran (Alafasy) - archive hors ligne complète",
        "Pack d'interface principal LiveFlow",
        "Schéma de la base de données utilisateur LiveFlow",
    ],
    "he": [
        "מסדי נתוני התוכן של LiveFlow",
        "קולות Piper (38 שפות)",
        "שמע הקוראן (אל-עפסי) - הורדת מראה לפי פסוק",
        "שמע הקוראן (אל-עפסי) - ארכיון לא מקוון מלא",
        "חבילת ממשק הליבה של LiveFlow",
        "סכמת מסד הנתונים של משתמש LiveFlow",
    ],
    "hi": [
        "LiveFlow सामग्री डेटाबेस",
        "Piper आवाज़ें (३८ भाषाएँ)",
        "क़ुरआन ऑडियो (अलाफ़सी) - प्रति-आयत मिरर डाउनलोड",
        "क़ुरआन ऑडियो (अलाफ़सी) - पूर्ण ऑफ़लाइन संग्रह",
        "LiveFlow कोर UI पैक",
        "LiveFlow उपयोगकर्ता डेटाबेस स्कीमा",
    ],
    "hr": [
        "Baze podataka sadržaja LiveFlow",
        "Piper glasovi (38 jezika)",
        "Audio Kur'ana (Alafasy) - zrcalno preuzimanje po ajetima",
        "Audio Kur'ana (Alafasy) - potpuna izvanmrežna arhiva",
        "Osnovni UI paket LiveFlow",
        "Shema korisničke baze podataka LiveFlow",
    ],
    "hu": [
        "LiveFlow tartalmi adatbázisok",
        "Piper hangok (38 nyelv)",
        "Korán-hang (Alafasy) - tükrözött letöltés ájánként",
        "Korán-hang (Alafasy) - teljes offline archívum",
        "LiveFlow alap UI-csomag",
        "LiveFlow felhasználói adatbázis-séma",
    ],
    "id": [
        "Database konten LiveFlow",
        "Suara Piper (38 bahasa)",
        "Audio Al-Qur'an (Alafasy) - unduhan cermin per ayat",
        "Audio Al-Qur'an (Alafasy) - arsip luring lengkap",
        "Paket UI inti LiveFlow",
        "Skema database pengguna LiveFlow",
    ],
    "it": [
        "Database dei contenuti LiveFlow",
        "Voci Piper (38 lingue)",
        "Audio del Corano (Alafasy) - download speculare per versetto",
        "Audio del Corano (Alafasy) - archivio offline completo",
        "Pacchetto UI principale di LiveFlow",
        "Schema del database utente LiveFlow",
    ],
    "ja": [
        "LiveFlowコンテンツデータベース",
        "Piper音声（38言語）",
        "クルアーン音声（アラファシー） - アーヤごとのミラーダウンロード",
        "クルアーン音声（アラファシー） - 完全オフラインアーカイブ",
        "LiveFlowコアUIパック",
        "LiveFlowユーザーデータベーススキーマ",
    ],
    "ko": [
        "LiveFlow 콘텐츠 데이터베이스",
        "Piper 음성 (38개 언어)",
        "쿠란 오디오 (알라파시) - 아야별 미러 다운로드",
        "쿠란 오디오 (알라파시) - 전체 오프라인 아카이브",
        "LiveFlow 핵심 UI 팩",
        "LiveFlow 사용자 데이터베이스 스키마",
    ],
    "ms": [
        "Pangkalan data kandungan LiveFlow",
        "Suara Piper (38 bahasa)",
        "Audio Al-Quran (Alafasy) - muat turun cermin mengikut ayat",
        "Audio Al-Quran (Alafasy) - arkib luar talian lengkap",
        "Pek UI teras LiveFlow",
        "Skema pangkalan data pengguna LiveFlow",
    ],
    "nl": [
        "LiveFlow-inhoudsdatabases",
        "Piper-stemmen (38 talen)",
        "Koran-audio (Alafasy) - spiegel-download per vers",
        "Koran-audio (Alafasy) - compleet offline archief",
        "LiveFlow kern-UI-pakket",
        "LiveFlow-gebruikersdatabaseschema",
    ],
    "no": [
        "LiveFlow-innholdsdatabaser",
        "Piper-stemmer (38 språk)",
        "Koran-lyd (Alafasy) - speilnedlasting per vers",
        "Koran-lyd (Alafasy) - komplett frakoblet arkiv",
        "LiveFlow kjerne-UI-pakke",
        "LiveFlow-brukerdatabaseskjema",
    ],
    "pl": [
        "Bazy danych treści LiveFlow",
        "Głosy Piper (38 języków)",
        "Audio Koranu (Alafasy) - pobieranie lustrzane co aja",
        "Audio Koranu (Alafasy) - pełne archiwum offline",
        "Podstawowy pakiet UI LiveFlow",
        "Schemat bazy danych użytkownika LiveFlow",
    ],
    "pt": [
        "Bases de dados de conteúdo do LiveFlow",
        "Vozes Piper (38 idiomas)",
        "Áudio do Alcorão (Alafasy) - download espelho por versículo",
        "Áudio do Alcorão (Alafasy) - arquivo offline completo",
        "Pacote de IU principal do LiveFlow",
        "Esquema da base de dados de utilizador do LiveFlow",
    ],
    "ro": [
        "Baze de date de conținut LiveFlow",
        "Voci Piper (38 de limbi)",
        "Audio Coran (Alafasy) - descărcare oglindă per verset",
        "Audio Coran (Alafasy) - arhivă offline completă",
        "Pachet UI de bază LiveFlow",
        "Schema bazei de date a utilizatorului LiveFlow",
    ],
    "ru": [
        "Базы данных контента LiveFlow",
        "Голоса Piper (38 языков)",
        "Аудио Корана (Алафаси) - зеркальная загрузка по аятам",
        "Аудио Корана (Алафаси) - полный офлайн-архив",
        "Основной UI-пакет LiveFlow",
        "Схема базы данных пользователя LiveFlow",
    ],
    "sk": [
        "Obsahové databázy LiveFlow",
        "Hlasy Piper (38 jazykov)",
        "Audio Koránu (Alafasy) - zrkadlové sťahovanie po ájach",
        "Audio Koránu (Alafasy) - kompletný offline archív",
        "Základný balíček UI LiveFlow",
        "Schéma používateľskej databázy LiveFlow",
    ],
    "sr": [
        "Базе података садржаја LiveFlow",
        "Piper гласови (38 језика)",
        "Аудио Кур'ана (Алафаси) - огледално преузимање по ајетима",
        "Аудио Кур'ана (Алафаси) - потпуна офлајн архива",
        "Основни UI пакет LiveFlow",
        "Шема корисничке базе података LiveFlow",
    ],
    "sv": [
        "LiveFlow-innehållsdatabaser",
        "Piper-röster (38 språk)",
        "Koranljud (Alafasy) - spegelnedladdning per vers",
        "Koranljud (Alafasy) - komplett offlinearkiv",
        "LiveFlow kärn-UI-paket",
        "LiveFlow-användardatabasschema",
    ],
    "sw": [
        "Hifadhidata za maudhui za LiveFlow",
        "Sauti za Piper (lugha 38)",
        "Sauti ya Qur'an (Alafasy) - upakuaji wa kioo kwa kila aya",
        "Sauti ya Qur'an (Alafasy) - kumbukumbu kamili ya nje ya mtandao",
        "Kifurushi cha msingi cha UI cha LiveFlow",
        "Skimu ya hifadhidata ya mtumiaji ya LiveFlow",
    ],
    "ta": [
        "LiveFlow உள்ளடக்க தரவுத்தளங்கள்",
        "Piper குரல்கள் (38 மொழிகள்)",
        "குர்ஆன் ஒலி (அலாஃபாஸி) - வசனம் வாரியான மிரர் பதிவிறக்கம்",
        "குர்ஆன் ஒலி (அலாஃபாஸி) - முழுமையான ஆஃப்லைன் காப்பகம்",
        "LiveFlow மைய UI தொகுப்பு",
        "LiveFlow பயனர் தரவுத்தள திட்டம்",
    ],
    "te": [
        "LiveFlow కంటెంట్ డేటాబేస్‌లు",
        "Piper వాయిస్‌లు (38 భాషలు)",
        "ఖురాన్ ఆడియో (అలాఫసీ) - ఆయత్ వారీగా మిర్రర్ డౌన్‌లోడ్",
        "ఖురాన్ ఆడియో (అలాఫసీ) - పూర్తి ఆఫ్‌లైన్ ఆర్కైవ్",
        "LiveFlow కోర్ UI ప్యాక్",
        "LiveFlow వినియోగదారు డేటాబేస్ స్కీమా",
    ],
    "th": [
        "ฐานข้อมูลเนื้อหา LiveFlow",
        "เสียง Piper (38 ภาษา)",
        "เสียงอัลกุรอาน (Alafasy) - ดาวน์โหลดมิเรอร์ทีละอายะห์",
        "เสียงอัลกุรอาน (Alafasy) - คลังออฟไลน์ฉบับสมบูรณ์",
        "แพ็ก UI หลักของ LiveFlow",
        "สคีมาฐานข้อมูลผู้ใช้ LiveFlow",
    ],
    "tr": [
        "LiveFlow içerik veritabanları",
        "Piper sesleri (38 dil)",
        "Kur'an sesi (Alafasy) - ayet ayet ayna indirme",
        "Kur'an sesi (Alafasy) - eksiksiz çevrimdışı arşiv",
        "LiveFlow çekirdek UI paketi",
        "LiveFlow kullanıcı veritabanı şeması",
    ],
    "uk": [
        "Бази даних вмісту LiveFlow",
        "Голоси Piper (38 мов)",
        "Аудіо Корану (Алафасі) - дзеркальне завантаження по аятах",
        "Аудіо Корану (Алафасі) - повний офлайн-архів",
        "Основний UI-пакет LiveFlow",
        "Схема бази даних користувача LiveFlow",
    ],
    "ur": [
        "LiveFlow مواد ڈیٹا بیسز",
        "Piper آوازیں (۳۸ زبانیں)",
        "قرآن آڈیو (العفاسی) - فی آیت مرر ڈاؤن لوڈ",
        "قرآن آڈیو (العفاسی) - مکمل آف لائن آرکائیو",
        "LiveFlow بنیادی UI پیک",
        "LiveFlow صارف ڈیٹا بیس اسکیما",
    ],
    "vi": [
        "Cơ sở dữ liệu nội dung LiveFlow",
        "Giọng Piper (38 ngôn ngữ)",
        "Âm thanh Qur'an (Alafasy) - tải xuống bản sao theo từng câu",
        "Âm thanh Qur'an (Alafasy) - kho lưu trữ ngoại tuyến đầy đủ",
        "Gói UI lõi LiveFlow",
        "Lược đồ cơ sở dữ liệu người dùng LiveFlow",
    ],
    "zh": [
        "LiveFlow 内容数据库",
        "Piper 语音（38 种语言）",
        "古兰经音频（Alafasy）- 按节镜像下载",
        "古兰经音频（Alafasy）- 完整离线存档",
        "LiveFlow 核心 UI 包",
        "LiveFlow 用户数据库架构",
    ],
}

BASE_PACK_IDS = [
    "db.content",
    "voice.piper",
    "quran.audio.alafasy",
    "quran.audio.alafasy.archive",
    "pack.core",
    "db.liveflow.schema",
]

BASE_TITLES = {
    pack_id: {lang: BASE_ROWS[lang][i] for lang in BASE_ROWS}
    for i, pack_id in enumerate(BASE_PACK_IDS)
}

# Proper-name packs: the canonical title IS the title in every
# language (model name + technical size label — not translated).
PROPER_NAME_PACKS = {"model.gemma-4-e2b", "model.whisper"}


def endonym_for(pack_lang: str) -> str:
    for code, name in ENDONYMS.items():
        if code.lower() == pack_lang.lower():
            return name
    raise SystemExit(f"No endonym for pack language {pack_lang!r}")


def titles_for(pack: dict, area_labels: dict) -> dict:
    pack_id = pack["id"]
    if pack_id in BASE_TITLES:
        titles = BASE_TITLES[pack_id]
        missing = [lang for lang in LANGUAGES if lang not in titles]
        if missing:
            raise SystemExit(f"{pack_id}: base titles missing {missing}")
        return {lang: titles[lang] for lang in LANGUAGES}
    if pack_id in PROPER_NAME_PACKS:
        return {lang: pack["title"] for lang in LANGUAGES}
    area = pack.get("content_area")
    lang = pack.get("lang")
    if area and lang:
        if area == "quran":
            forms = QURAN_FORMS
        elif area == "kids":
            forms = KIDS_FORMS
        elif area in ("adhkar", "recipes"):
            forms = area_labels[area]
        else:  # pragma: no cover - manifest parser guards this too
            raise SystemExit(f"{pack_id}: no title form for area {area!r}")
        missing = [code for code in LANGUAGES if code not in forms]
        if missing:
            raise SystemExit(f"{pack_id}: area forms missing {missing}")
        suffix = endonym_for(lang)
        return {code: f"{forms[code]} — {suffix}" for code in LANGUAGES}
    raise SystemExit(
        f"{pack_id}: no verified title source — refusing to invent one"
    )


def main() -> int:
    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    i18n = json.loads(I18N_PATH.read_text(encoding="utf-8"))
    translations = i18n["translations"]
    area_labels = {
        "adhkar": translations["packs.area.adhkar"],
        "recipes": translations["packs.area.recipes"],
    }
    if i18n["languages"] != LANGUAGES:
        raise SystemExit("LANGUAGES table out of sync with i18n.json")

    packs = manifest["packs"]
    for pack in packs:
        titles = titles_for(pack, area_labels)
        rebuilt = {}
        for key, value in pack.items():
            # Skip the stale `titles` of a previous generation: it sits
            # behind `title` in key order and would otherwise overwrite
            # the freshly generated titles below (found in the
            # 2026-12-30 counter-check — re-running the generator
            # silently kept the old titles).
            if key == "titles":
                continue
            rebuilt[key] = value
            if key == "title":
                rebuilt["titles"] = titles
        pack.clear()
        pack.update(rebuilt)

    manifest["manifest_version"] = MANIFEST_VERSION
    manifest["channel_versions"]["manifest"] = MANIFEST_VERSION
    manifest["generated_at"] = (
        datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    )
    MANIFEST_PATH.write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"Wrote titles for {len(packs)} packs, "
          f"manifest_version {MANIFEST_VERSION}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
