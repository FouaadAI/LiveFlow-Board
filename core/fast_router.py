"""LiveFlow OS - core/fast_router.py

Deterministic 0-ms-LLM intent router (Phase 2).

Classifies a user utterance into one of the fixed LiveFlow intents by pure
keyword/pattern matching. Guarantees:
  - absolutely NO LLM call for any of the fixed features
  - < 5 ms classification latency on CM5 hardware
  - multilingual trigger words (BCP-47): en, de, ar (+ dialect aliases), and
    a few more languages for the core patterns
  - parameter extraction (timer duration, list item, surah/ayah references,
    recipe name, kid word, prayer times, system status) without an LLM.

FastRouter.route(text) -> RouteDecision(intent, confidence, params)
Unknown utterances return intent="smalltalk"/"unknown" so the caller may
escalate to the local LLM (llm_worker) or the Pro GLM hook.
"""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple


@dataclass
class RouteDecision:
    intent: str
    confidence: float
    params: Dict[str, Any] = field(default_factory=dict)
    route_latency_ms: float = 0.0

    def __repr__(self) -> str:  # pragma: no cover - debug aid
        return (f"RouteDecision(intent={self.intent!r}, conf={self.confidence:.2f}, "
                f"latency={self.route_latency_ms:.2f}ms, params={self.params})")


# ---------------------------------------------------------------------------
# multilingual pattern tables
# ---------------------------------------------------------------------------

def _acc(s: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFD", s or "") if not unicodedata.combining(c))


RECIPE_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(rezept|koch|koche|zubereiten|kochen|zutaten)\b", re.I), 0.8),
    (re.compile(r"\b(recipe|cook|cooking|make|prepare|ingredients)\b", re.I), 0.8),
    (re.compile(r"\b(وصفة|وصفات|اطبخ|طبخ|اكل|طعام|حلوى)\b", re.I), 0.9),
]
LIST_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(einkaufsliste|einkauf|notier|hinzufügen|auf die liste|todo|to-do|aufgabe)\b", re.I), 0.85),
    (re.compile(r"\b(shopping list|add to list|note down|todo|buy)\b", re.I), 0.85),
    (re.compile(r"\b(قائمة|اشتري|ضيف|سجل|أضف)\b", re.I), 0.9),
]
TIMER_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(timer|wecker|alarm|stoppuhr| countdown)\b", re.I), 0.85),
    (re.compile(r"\b(timer|alarm|countdown|remind me in)\b", re.I), 0.85),
    (re.compile(r"\b(مؤقت|منبه|عداد)\b", re.I), 0.9),
]
QURAN_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(koran|quran|sure|vers|ayah|mushaf|hizb|juz)\b", re.I), 0.85),
    (re.compile(r"\b(quran|koran|surah|verse|recite|mushaf)\b", re.I), 0.85),
    (re.compile(r"\b(قرآن|سورة|آية|آيات|مصحف|تلاوة|جزء)\b", re.I), 0.9),
]
ADHKAR_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(adhkar|tasbih|dhikr|adhkar morgens|abends)\b", re.I), 0.8),
    (re.compile(r"\b(adhkar|dhikr|tasbih|remembrance)\b", re.I), 0.8),
    (re.compile(r"\b(أذكار|ذكر|تسبيح)\b", re.I), 0.9),
]
PRAYER_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(gebet|gebetzeit|gebetzeiten|beten|salah|fajr|maghrib|isha|zuhr|asr)\b", re.I), 0.85),
    (re.compile(r"\b(prayer|pray|prayer times|salah|fajr|maghrib|isha|zuhr|asr)\b", re.I), 0.85),
    (re.compile(r"\b(صلاة|صلاة الفجر|المغرب|العشاء|الظهر|العصر|أذان|مواقيت)\b", re.I), 0.9),
]
KIDS_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(kinder|kind|kids mode|kindermodus|lernkarten|abc|schreiben lernen)\b", re.I), 0.85),
    (re.compile(r"\b(kids|kid mode|children|abc|learn letters|trace)\b", re.I), 0.85),
    (re.compile(r"\b(أطفال|طفل|وضع الأطفال|حروف|تعلم الكتابة)\b", re.I), 0.9),
]
STATUS_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(akkustand|batterie|temperatur|speicher|ram|status|system)\b", re.I), 0.8),
    (re.compile(r"\b(battery|temperature|memory|storage|status|system)\b", re.I), 0.8),
    (re.compile(r"\b(بطارية|حرارة|ذاكرة|مساحة|حالة|نظام)\b", re.I), 0.9),
]
BOOK_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(lese|buch|vorlesen|weiterlesen|e-book|ebook)\b", re.I), 0.85),
    (re.compile(r"\b(read|book|read aloud|continue reading)\b", re.I), 0.85),
    (re.compile(r"\b(اقرأ|كتاب|احك لي|متابعة|قراءة)\b", re.I), 0.9),
]
HEALTH_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(workout|training|atmung|mikropause|dehnen|routine|7-minuten)\b", re.I), 0.85),
    (re.compile(r"\b(workout|exercise|breathing|micro break|stretch)\b", re.I), 0.85),
    (re.compile(r"\b(تمرين|رياضة|تنفس|استراحة|تمدد)\b", re.I), 0.9),
]
DIARY_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(tagebuch|eintrag notieren|moment noch festhalten)\b", re.I), 0.8),
    (re.compile(r"\b(diary|journal|log this)\b", re.I), 0.8),
    (re.compile(r"\b(يوميات|سجل|دون|تدوين)\b", re.I), 0.9),
]
FLASHCARD_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(vokabeln|lernkarten|abfragen|karteikarten)\b", re.I), 0.8),
    (re.compile(r"\b(flashcards|vocabulary|quiz me)\b", re.I), 0.8),
    (re.compile(r"\b(مفردات|كلمات|اختبرني)\b", re.I), 0.9),
]
CAL_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(kalender|termin|erinnerung|alarm|vereinbarung)\b", re.I), 0.8),
    (re.compile(r"\b(calendar|appointment|reminder|event)\b", re.I), 0.8),
    (re.compile(r"\b(تقويم|موعد|تذكير)\b", re.I), 0.9),
]
SCRIBE_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(schreibtafel|impulstafel|schreib-board|schrifttafel)\b"
                r"|\b(tafel \u00f6ffnen)\b|\b(ich schreibe (jetzt|mal))\b"
                r"|\b(schreib (mal )?auf dem bildschirm|schreib mal mit)\b", re.I), 0.85),
    (re.compile(r"\b(scribe board|writing board|open board|i am writing now)\b"
                r"|\b(write on (the )?screen)\b", re.I), 0.85),
    (re.compile(r"\b(لوحة الكتابة)\b|\b(اكتب على الشاشة|أكتب على الشاشة)\b"
                r"|\b(أكتب الآن|اكتب الآن)\b", re.I), 0.9),
]
VOLUME_UP_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(lauter|lautstärke (erhöhen|höher|rauf)|laut mach[enr]?)\b"
                r"|\b(ein bisschen lauter|deutlich lauter|viel lauter)\b", re.I), 0.85),
    (re.compile(r"\b(louder|turn (it )?up|increase volume|a bit louder|much louder)\b", re.I), 0.85),
    (re.compile(r"\b(أعلى (?:ال)?صوت|ارفع (?:ال)?صوت|الصوت أعلى)\b", re.I), 0.9),
]
VOLUME_DOWN_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(leiser|leise(r|rer)|lautstärke (senken|runter|niedriger)|ton runter)\b"
                r"|\b(ein bisschen leiser|deutlich leiser|viel leiser)\b", re.I), 0.85),
    (re.compile(r"\b(quieter|softer|turn (it )?down|decrease volume|a bit softer|much quieter)\b", re.I), 0.85),
    (re.compile(r"\b(أخفض (?:ال)?صوت|اخفض (?:ال)?صوت|صوت أقل|الصوت أخفض)\b", re.I), 0.9),
]
VOLUME_MUTE_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(stumm|stummschalt(en)?|ton aus|lautlos|schalte den ton aus)\b", re.I), 0.9),
    (re.compile(r"\b(mute|silence|turn (the )?sound off)\b", re.I), 0.9),
    (re.compile(r"\b(كتم الصوت|اصمت|الصوت مغلق)\b", re.I), 0.9),
]
VOLUME_UNMUTE_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(ton wieder an|ton an|lautstärke an|entstumm(en|schalten))\b", re.I), 0.9),
    (re.compile(r"\b(unmute|sound back on|sound on|restore sound)\b", re.I), 0.9),
    (re.compile(r"\b(شغل الصوت|افتح الصوت|الصوت مرة أخرى)\b", re.I), 0.9),
]
VOLUME_SET_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(lautstärke)\b.*(\d{1,3})\s*(?:%|prozent)"
                r"|(\d{1,3})\s*(?:%|prozent).*\b(lautstärke)\b", re.I), 0.9),
    (re.compile(r"\b(set volume|volume (to|at))\b.*(\d{1,3})"
                r"|(\d{1,3})\s*(?:%|percent)\s*(volume|loudness)", re.I), 0.9),
    (re.compile(r"\b(الصوت)\s*(?:على|إلى)?\s*(\d{1,3})\s*(?:بالمئة|في المئة|%)", re.I), 0.9),
]
COMFORT_BACK_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(zurück|geh zurück|eine seite zurück)\b", re.I), 0.85),
    (re.compile(r"\b(back|go back|previous screen)\b", re.I), 0.85),
    (re.compile(r"\b(رجوع|عودة|ارجع)\b", re.I), 0.9),
]
COMFORT_HOME_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(startseite|home|zum start|hauptbildschirm)\b", re.I), 0.85),
    (re.compile(r"\b(home|home screen|go home)\b", re.I), 0.85),
    (re.compile(r"\b(الرئيسية|الشاشة الرئيسية|الصفحة الرئيسية)\b", re.I), 0.9),
]
COMFORT_DISPLAY_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(display aus|bildschirm aus|display dämpfen)\b", re.I), 0.85),
    (re.compile(r"\b(display off|screen off|dim display)\b", re.I), 0.85),
    (re.compile(r"\b(أطفئ الشاشة|شاشة مقفلة|الشاشة خافتة)\b", re.I), 0.9),
]
COMFORT_FONT_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(schrift (größer|kleiner)|text (größer|kleiner))\b", re.I), 0.85),
    (re.compile(r"\b((make )?font (bigger|smaller)|((make )?text (bigger|smaller)))\b", re.I), 0.85),
    (re.compile(r"\b(كبر الخط|صغر الخط|زايد الخط|قلص الخط)\b", re.I), 0.9),
]
COMFORT_THEME_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(theme (wechseln|wechsel)|design wechseln)\b", re.I), 0.85),
    (re.compile(r"\b(switch theme|change theme|toggle theme)\b", re.I), 0.85),
    (re.compile(r"\b(بدل النمط|غیر النمط|النسق)\b", re.I), 0.9),
]
PANIC_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(alles stoppen|hör auf|stoppe alles|alles anhalten)\b", re.I), 0.95),
    (re.compile(r"\b((stop|cancel) everything|all stop|panic)\b", re.I), 0.95),
    (re.compile(r"\b(أوقف كل شيء|وقف الكل|توقف عن كل شيء)\b", re.I), 0.95),
]
# Phase 12: setup-gated Al-Afasy Quran learn & sleep intents
AFASY_PLAY_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(al[-\s]?afasy|afasi)\b.*\b(spiel|start|rezi|"
                r"hör|weiter|beginn)", re.I), 0.88),
    (re.compile(r"\b(rezitation (von|mit)? ?al[-\s]?afasy)\b"
                r"|\b(starte|spiele|öffne) (die |the )?(al[-\s]?afasy|"
                r"rezitation)\b", re.I), 0.88),
    (re.compile(r"\b(play (the )?(al[-\s]?)?afasy|start alafasy)\b", re.I),
     0.88),
    (re.compile(r"\b(العفاسي)\b\s*(شغل|ابدأ|تشغيل|استماع|تلاوة)?\b"
                r"|\b(تلاوة العفاسي|ابدأ العفاسي|شغل العفاسي|العفاسي)\b"
                r"|\b(ابدأ تلاوة|شغل تلاوة)\b", re.I), 0.9),
]
AFASY_STATUS_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(download[-\s]?status|verfügbar|heruntergeladen|"
                r"pr(?:ü|ue)fe?)\b.*\b(al[-\s]?afasy|afasi|rezitation)\b", re.I),
     0.85),
    (re.compile(r"\b(al[-\s]?afasy).*(status|verfügbar|heruntergeladen|"
                r"download)", re.I), 0.85),
    (re.compile(r"\b(al[-\s]?afasy).*(download|available|status|"
                r"downloaded)\b|"
                r"\b(check download|download status).*(afasy|recitation)\b",
                re.I), 0.85),
    (re.compile(r"\b(حالة التنزيل|هل تم تنزيل|متاح|نزّلت|تم تحميل)\b"
                r".*?(العفاسي|التلاوة|القرآن|السورة)\b"
                r"|\b(تنزيل العفاسي|العفاسي).*(تنزيل|متاح|حالة)\b", re.I), 0.9),
]
AFASY_RESUME_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(genau (dort )?weiter|mache (dort )?weiter|fortsetzen|"
                r"weiter (hören|machen) (wo|dort))\b"
                r"|\b(dort weitermachen|von der stelle weiter)\b", re.I), 0.9),
    (re.compile(r"\b(exactly (there )?continue|pick up where i left|"
                r"resume (sleep )?recitation|continue where (i|we) stopped)\b",
                re.I), 0.9),
    (re.compile(r"\b(أكمل من حيث توقفت|استئناف|واصِل من نفس الموضع)\b", re.I),
     0.92),
]
AFASY_TRANSLATION_PATTERNS: List[Tuple[re.Pattern, float]] = [
    # _acc strips Umlaut accents (Übersetzung -> ubersetzung); typed text may
    # also spell it "Uebersetzung"/"uebersetzung"/"translation" — match ALL.
    (re.compile(r"übersetzung|uebersetzung|ubersetzung|translation", re.I),
     0.85),
    (re.compile(r"\b(الترجمة|الترجم[ةه])\b", re.I), 0.88),
]
AFASY_REPEAT_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(vers wiederholen|wiederh[oö]l(e[nr]?)? (den )?vers|"
                r"noch einmal|hör nochmal)\b", re.I), 0.9),
    (re.compile(r"\b(repeat (the )?verse|verse again|again please|"
                r"play (it )?again)\b", re.I), 0.9),
    (re.compile(r"\b(أعد الآية|كرر الآية|مرة أخرى)\b", re.I), 0.92),
]
SLEEP_ALARM_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(schlaf[- ]?timer|einschlafe?n|zum einschlafen|"
                r"einschlaf-timer)\b", re.I), 0.9),
    (re.compile(r"\b(sleep timer|sleep mode|while falling asleep|"
                r"fall asleep)\b", re.I), 0.9),
    (re.compile(r"\b(مؤقت النوم|وضع النوم|أثناء النوم|للنوم)\b", re.I), 0.92),
]
# Phase 14: healthy kitchen, smart nutrition & 50+ low-impact movement
HEALTHY_MEAL_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(gesund(?:e|es)?s?\s*(essen|rezept|hauptgericht|"
                r"koch|speise|gericht|mahlzeit)|"
                r"hauptspeise|gesundes essen)"
                r"|\b(hauptspeis|gesunde hauptspeise)"
                r"|\b(healthy (meal|food|recipe|dish))\b"
                r"|\b(leichte\s*(k[üu]che|kost|mahlzeit))\b", re.I),
     0.86),
    (re.compile(r"\b(أكلة صحية|وصفة صحية|طعام صحي|وجبة صحية)\b", re.I),
     0.92),
]
HEALTHY_SWEETS_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(gesund(?:e|es)?s?\s*(süßigkeit|suessigkeit|dessert|"
                r"nachspeise|nachtisch))"
                r"|\b(healthy (sweets?|dessert))\b", re.I), 0.88),
    (re.compile(r"\b(حلويات صحية|حلوى صحية)\b", re.I), 0.92),
]
HEALTHY_GOAL_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(kalorien|kalory|calorie[s]?\b).*\b(limit|ziel|un"
                r"ter|maximal|max)\b"
                r"|\b(protein).*\b(ziel|mindestens|goal|at least)\b"
                r"|\b(mit|unter) (\d{2,4})\s*k?cal\b"
                r"|\b(prot[eë]in ?gehalt|ziel ?protein)\b", re.I), 0.86),
    (re.compile(r"\b(أقل من|الحد الأقصى)\s*\d+\s*(سعرة|كالوري)\b"
                r"|\b(بروتين)\s*(\d+|هدف)\b", re.I), 0.9),
]
SENIOR50_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(bewegung|gymnastik|[üu]bung|routine|training)\b"
                r".*\b(50|fünfzig|senior|gelenk|gelenkschonend|schonend)\b"
                r"|\b(gelenkschonende?)\b(\s*[üu]bung|\s*routine)?\b"
                r"|\b(senior[s]? (routine|exercise)|50\+ (routine|training))\b",
                re.I), 0.86),
    (re.compile(r"\b(تمارين|حركة|رياضة)\b.*\b(50|خمسين|مفاصل|لطف)\b", re.I),
     0.9),
]
STEP_NEXT_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(n[äa]e?chster schritt|weiter zum n[äa]chsten|"
                r"n[äa]chste [üu]bung)\b"
                r"|\b(next step|next exercise)\b"
                r"|\b(الخطوة التالية|التمرين التالي)\b", re.I), 0.9),
]
STEP_PREV_PATTERNS: List[Tuple[re.Pattern, float]] = [
    # match BOTH raw (zurück/zuruck) and typed (zurueck) variants: the
    # router folds ü->u, but users may type 'ue' (see Phase-11 learning)
    (re.compile(r"\b(schritt zur(ü|ue|u|ue)ck|vorheriger schritt|"
                r"letzte [üu]bung nochmal)\b"
                r"|\b(previous step|last step)\b"
                r"|\b(الخطوة السابقة)\b", re.I), 0.9),
]
EXEC_PAUSE_PATTERNS: List[Tuple[re.Pattern, float]] = [
    (re.compile(r"\b(pause|pausieren|mache pause|halte durch|warte)\b"
                r"|\b(pause|pause the (exercise|workout))\b"
                r"|\b(استراحة|توقف مؤقت)\b", re.I), 0.88),
]

INTENT_TABLE = [
    ("recipes_search", RECIPE_PATTERNS),
    ("lists_add", LIST_PATTERNS),
    ("timer_set", TIMER_PATTERNS),
    ("quran_open", QURAN_PATTERNS),
    ("adhkar_open", ADHKAR_PATTERNS),
    ("prayer_times", PRAYER_PATTERNS),
    ("kids_open", KIDS_PATTERNS),
    ("system_status", STATUS_PATTERNS),
    ("book_read", BOOK_PATTERNS),
    ("health_routine", HEALTH_PATTERNS),
    ("diary_add", DIARY_PATTERNS),
    ("flashcard_quiz", FLASHCARD_PATTERNS),
    ("calendar_add", CAL_PATTERNS),
    ("scribe_open", SCRIBE_PATTERNS),
    ("afasy_play", AFASY_PLAY_PATTERNS),
    ("afasy_status", AFASY_STATUS_PATTERNS),
    ("afasy_resume", AFASY_RESUME_PATTERNS),
    ("afasy_translation", AFASY_TRANSLATION_PATTERNS),
    ("afasy_repeat", AFASY_REPEAT_PATTERNS),
    ("sleep_timer", SLEEP_ALARM_PATTERNS),
    ("healthy_meals", HEALTHY_MEAL_PATTERNS),
    ("healthy_sweets", HEALTHY_SWEETS_PATTERNS),
    ("healthy_goal", HEALTHY_GOAL_PATTERNS),
    ("senior50_routine", SENIOR50_PATTERNS),
    ("step_next", STEP_NEXT_PATTERNS),
    ("step_prev", STEP_PREV_PATTERNS),
    ("exercise_pause", EXEC_PAUSE_PATTERNS),
    ("volume_up", VOLUME_UP_PATTERNS),
    ("volume_down", VOLUME_DOWN_PATTERNS),
    ("volume_mute", VOLUME_MUTE_PATTERNS),
    ("volume_unmute", VOLUME_UNMUTE_PATTERNS),
    ("volume_set", VOLUME_SET_PATTERNS),
    ("comfort_back", COMFORT_BACK_PATTERNS),
    ("comfort_home", COMFORT_HOME_PATTERNS),
    ("comfort_display_off", COMFORT_DISPLAY_PATTERNS),
    ("comfort_font", COMFORT_FONT_PATTERNS),
    ("comfort_theme", COMFORT_THEME_PATTERNS),
    ("panic_stop", PANIC_PATTERNS),
]

# ---------------------------------------------------------------------------
# parameter extraction
# ---------------------------------------------------------------------------

DURATION_RE = re.compile(
    r"\b(\d+|eine[s]?|zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn|one|two|three|four|five|"
    r"six|seven|eight|nine|ten|واحد|اثنين|ثلاثة|أربعة|خمسة|عشرة)\s*"
    r"(sekunden?|minuten?|stunden?|seconds?|minutes?|hours?|ثواني|دقائق|دقيقة|ساعات|ساعة)\b", re.I)
NUM_WORD = {"ein": 1, "eine": 1, "eins": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5,
            "sechs": 6, "sieben": 7, "acht": 8, "neun": 9, "zehn": 10,
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
            "eight": 8, "nine": 9, "ten": 10,
            "واحد": 1, "اثنين": 2, "ثلاثة": 3, "أربعة": 4, "خمسة": 5, "عشرة": 10}
UNIT_SECONDS = {"sekunde": 1, "sekunden": 1, "minute": 60, "minuten": 60, "stunde": 3600,
                "stunden": 3600, "second": 1, "seconds": 1, "minute": 60, "minutes": 60,
                "hour": 3600, "hours": 3600, "ثانية": 1, "ثواني": 1, "دقيقة": 60, "دقائق": 60,
                "ساعة": 3600, "ساعات": 3600}

QURAN_REF_RE = re.compile(
    r"\b(?:sure|surah|سور[ةه])\s*(\d{1,3}|البقر[ةه]|الفاتح[ةه]|ياسين|الكهف|الملك)"
    r"(?:\s*[:,.\-]?\s*(?:vers|aya[th]?|آي[ةه])?\s*(\d{1,3}))?", re.I)
SURAH_NAME_TO_NUM = {"البقرة": 2, "الفاتحة": 1, "ياسين": 36, "الكهف": 18, "الملك": 67,
                     "al-baqara": 2, "al-fatiha": 1, "ya-sin": 36, "al-kahf": 18, "al-mulk": 67}

AMOUNT_RE = re.compile(r"\b(\d+(?:[.,]\d+)?)\s*(kg|gramm|g|liter|l|stück|pc|kilo|grams?|liters?|pcs?|كيلو|جرام|لتر|حبة)\b", re.I)
LIST_ITEM_RE = re.compile(
    r"\b(einkaufsliste|hinzuf(?:ü|u)g(?:e|en)|schreibe|setz|add|put|note|ضيف|أضف)[:, ]+(.{2,60}?)(?:\s*(?:auf|to|على|إلى)(?: die| the)?(?: liste| list| قائمة))?[.!]?$", re.I)


def parse_duration(text: str) -> Optional[int]:
    for m in DURATION_RE.finditer(text):
        num_tok, unit_tok = m.group(1), m.group(2)
        try:
            n = int(num_tok)
        except ValueError:
            n = NUM_WORD.get(num_tok.casefold())
        sec = UNIT_SECONDS.get(unit_tok.casefold())
        if n and sec:
            return n * sec
    return None


def parse_quran_ref(text: str) -> Dict[str, int]:
    """Numeric 'Sure 2:255' / named 'Sure Al-Mulk' / Arabic 'سورة الملك' references."""
    params: Dict[str, int] = {}
    m = QURAN_REF_RE.search(text)
    if m:
        surah = m.group(1)
        norm_low = _acc(surah).casefold()
        if surah.isdigit():
            params["surah"] = int(surah)
            if m.group(2):
                params["ayah"] = int(m.group(2))
            return params
    # named fallback (latin transliteration or arabic name)
    norm_all = _acc(text).casefold()
    for name_key, num in SURAH_NAME_TO_NUM.items():
        if name_key in norm_all:
            params["surah"] = num
            break
    if not params:
        return {}
    # ayah after name
    m2 = re.search(r"(?:vers|aya[th]?|آي[ةه])\s*(\d{1,3})", text, re.I)
    if m2:
        params["ayah"] = int(m2.group(1))
    return params


def parse_list_item(text: str) -> Dict[str, Any]:
    acc = _acc(text)
    low = acc.casefold()
    # accent folding turns "أضف" into "اضف"; match both raw & folded variants
    triggers = ["add ", "put ", "note ", "schreibe ", "hinzufuge", "setz ", "kaufe ",
                "ضيف", "اضف", "أضف", "سجل"]
    for t in triggers:
        idx = low.find(t)
        if idx >= 0:
            after = acc[idx + len(t):]
            # stop at target clause markers
            for stop in [" to the", " to my", " to ", " auf die", " auf mein", "到我",
                         " الى", " الى", " auf ", "على", "إلى"]:
                s_idx = after.casefold().find(stop)
                if s_idx > 0:
                    after = after[:s_idx]
            item = after.strip(" ,.:!؟?\"'")
            amount = unit = None
            am = AMOUNT_RE.search(item)
            if am:
                amount = float(am.group(1).replace(",", "."))
                unit_raw = am.group(2).casefold()
                unit_map = {"kg": "kg", "kilo": "kg", "كيلو": "kg", "gramm": "g", "grams": "g",
                            "g": "g", "جرام": "g", "liter": "l", "l": "l", "liters": "l",
                            "لتر": "l", "stück": "pc", "pc": "pc", "pcs": "pc", "حبة": "pc"}
                unit = unit_map.get(unit_raw, unit_raw)
                item = (item[:am.start()] + item[am.end():]).strip(" ,.")
            item = item.strip()
            if item:
                return {"title": item, "amount": amount, "unit": unit}
    return {}


def parse_prayer_name(text: str) -> Optional[str]:
    names = {"fajr": "fajr", "frühgebet": "fajr", "الفجر": "fajr",
             "dhuhr": "dhuhr", "zuhr": "dhuhr", "mittag": "dhuhr", "الظهر": "dhuhr",
             "asr": "asr", "nachmittag": "asr", "العصر": "asr",
             "maghrib": "maghrib", "sonnenuntergang": "maghrib", "المغرب": "maghrib",
             "isha": "isha", "nachtgebet": "isha", "العشاء": "isha"}
    low = _acc(text).casefold()
    for key, val in names.items():
        if key in low:
            return val
    return None


# ---------------------------------------------------------------------------
# Phase 11: volume / comfort parameter extraction
# ---------------------------------------------------------------------------
CHANNEL_ALIASES = {"sprecher": "system_tts", "sprache": "system_tts",
                   "stimme": "system_tts", "tts": "system_tts",
                   "system": "system_tts", "voice": "system_tts",
                   "koran": "media_quran_books", "quran": "media_quran_books",
                   "media": "media_quran_books", "buch": "media_quran_books",
                   "rezitation": "media_quran_books",
                   "قرآن": "media_quran_books", "تلاوة": "media_quran_books",
                   "wecker": "alarm_prayer", "alarme": "alarm_prayer",
                   "alarm": "alarm_prayer", "gebet": "alarm_prayer",
                   "adhan": "alarm_prayer", "أذان": "alarm_prayer",
                   "منبه": "alarm_prayer"}

PERCENT_VAL_RE = re.compile(r"(\d{1,3})\s*(?:%|prozent|percent|بالمئة|في المئة)", re.I)
CHANNEL_HINT_RE = re.compile(
    r"\b(sprecher|sprache|stimme|tts|system|voice|koran|quran|media|buch|rezitation|"
    r"wecker|alarme|alarm|gebet|adhan|قرآن|تلاوة|أذان|منبه)\b", re.I)
STRENGTH_FINE_RE = re.compile(
    r"\b(ein bisschen|leicht|wenig|slightly|a bit|klein|بشكل خفيف|قليل)\b", re.I)
STRENGTH_STRONG_RE = re.compile(
    r"\b(deutlich|viel|stark|sehr|much|a lot|strong|كثير|بشكل كبير|جدا)\b", re.I)


# ---------------------------------------------------------------------------
# Phase 12: Al-Afasy learn & sleep parameter extraction
# ---------------------------------------------------------------------------
SLEEP_MINUTES_RE = re.compile(
    r"\b(\d{1,3})\s*(?:minuten?|minutes?|دقائق|دقيقة)\b", re.I)
SLEEP_WORD_MINUTES: Dict[str, int] = {"fünf": 5, "zehn": 10, "zwanzig": 20,
                                      "dreißig": 30, "vierzig": 45,
                                      "fünf": 5, "ten": 10, "twenty": 20,
                                      "five": 5, "twenty's": 20}


def parse_sleep_minutes(text: str) -> Optional[int]:
    """Sleep-timer minutes: numbers OR German/English words (5/10/20)."""
    m = SLEEP_MINUTES_RE.search(text)
    if m:
        val = int(m.group(1))
        if 1 <= val <= 720:
            return val
    low = _acc(text).casefold()
    for word, val in (("fünf", 5), ("zehn", 10), ("zwanzig", 20),
                      ("dreißig", 30), ("five", 5), ("ten", 10),
                      ("twenty", 20), ("thirty", 30),
                      ("خمس", 5), ("عشر", 10), ("عشرين", 20)):
        if re.search(r"\b%s\b" % re.escape(word), low):
            return val
    return None


def parse_translation_toggle(text: str) -> Optional[str]:
    """Translation toggle direction: 'on' | 'off' (None = unknown)."""
    low = _acc(text).casefold()
    if re.search(r"\b(ohne (übersetzung|translation)|aus|off|hide|keine)\b", low):
        return "off"
    if re.search(r"\b(an|auf|ein|on|show|zeigen|appears?)\b", low):
        return "on"
    return None


def parse_volume_strength(text: str) -> str:
    """fine (ein bisschen/leicht/a bit) | strong (deutlich/viel/much) | coarse."""
    if STRENGTH_FINE_RE.search(_acc(text)):
        return "fine"
    if STRENGTH_STRONG_RE.search(_acc(text)):
        return "strong"
    return "coarse"


def parse_volume_params(text: str, intent: str) -> Dict[str, Any]:
    """Extract channel/strength/percent for the volume/comfort intents."""
    params: Dict[str, Any] = {}
    acc = _acc(text)
    params["strength"] = parse_volume_strength(text) \
        if intent in ("volume_up", "volume_down") else None
    # percent value (absolute set)
    pm = PERCENT_VAL_RE.search(acc)
    if pm:
        val = int(pm.group(1))
        if 0 <= val <= 100:
            params["percent"] = val
    # channel hint
    cm = CHANNEL_HINT_RE.search(text)
    if cm:
        params["channel"] = CHANNEL_ALIASES.get(str(cm.group(1)).casefold())
    # font direction (accent+ß-folded: größer->grosser, so match folded forms)
    if intent == "comfort_font":
        low = acc.casefold()
        if any(k in low for k in ("großer", "grosser", "groser", "bigger",
                                  "كبر", "زايد")):
            params["direction"] = "up"
        elif any(k in low for k in ("kleiner", "smaller", "صغر", "قلص")):
            params["direction"] = "down"
    return params


# ---------------------------------------------------------------------------

class FastRouter:
    """0 ms deterministic intent router — never calls an LLM."""

    def __init__(self, min_confidence: float = 0.5) -> None:
        self.min_confidence = min_confidence

    def route(self, text: str) -> RouteDecision:
        import time as _t
        t0 = _t.perf_counter()
        intent, conf, params = self._classify(text or "")
        latency = (_t.perf_counter() - t0) * 1000
        return RouteDecision(intent=intent, confidence=round(conf, 3), params=params,
                             route_latency_ms=round(latency, 2))

    def _classify(self, text: str) -> Tuple[str, float, Dict[str, Any]]:
        norm = _acc(text)
        best_intent, best_conf = "unknown", 0.0
        results: List[Tuple[str, float]] = []
        for intent_name, patterns in INTENT_TABLE:
            score = 0.0
            matched = 0
            for pat, w in patterns:
                if pat.search(text) or pat.search(norm):
                    score = max(score, w)
                    matched += 1
            if matched >= 2:
                score = min(0.98, score + 0.05)
            if score > 0:
                results.append((intent_name, score))
            if score > best_conf:
                best_intent, best_conf = intent_name, score
        # disambiguation: a strong-matcher pattern must beat weaker intents;
        # 'Ton wieder an' (unmute) must not lose against 'lauter' (up);
        # 'Koran lauter' is VOLUME (contains a volume word), not quran_open:
        # volume/comfort/panic intents win whenever BOTH matched equally.
        PRIORITY = ("volume_mute", "volume_unmute", "volume_set", "volume_up",
                    "volume_down", "panic_stop", "comfort_display_off",
                    "comfort_font", "comfort_back", "comfort_home",
                    "comfort_theme", "afasy_repeat", "afasy_resume",
                    "afasy_translation", "afasy_status", "sleep_timer",
                    "healthy_goal", "step_next", "step_prev",
                    "exercise_pause", "senior50_routine")
        for prio in PRIORITY:
            for intent_name, score in results:
                if intent_name == prio and abs(score - best_conf) < 0.06 \
                        and best_intent not in PRIORITY:
                    best_intent, best_conf = intent_name, score
        if best_conf < self.min_confidence:
            return "unknown", best_conf, {}
        params = self._extract_params(best_intent, text)
        return best_intent, best_conf, params

    def _extract_params(self, intent: str, text: str) -> Dict[str, Any]:
        params: Dict[str, Any] = {}
        if intent == "timer_set":
            dur = parse_duration(text)
            if dur:
                params["duration_sec"] = dur
        elif intent == "sleep_timer":
            minutes = parse_sleep_minutes(text)
            if minutes:
                params["minutes"] = minutes
        elif intent == "healthy_meals":
            params["category"] = "healthy_meals"
        elif intent == "healthy_sweets":
            params["category"] = "healthy_sweets"
        elif intent == "healthy_goal":
            m = re.search(r"(\d{2,4})\s*k?cal", text, re.I)
            if m:
                params["max_kcal"] = int(m.group(1))
            m = re.search(r"protein\w*\s*(?:von|mindestens|at least|>=?|"
                          r"über|over)?\s*(\d{1,3})\s*(?:g|gramm|grams?)?",
                          text, re.I)
            if m:
                params["min_protein_g"] = float(m.group(1))
            # protein-goal preference in %
            m = re.search(r"(\d{1,2})\s*%", text, re.I)
            if m:
                params["goal_protein_pct"] = float(m.group(1))
        elif intent == "senior50_routine":
            low = _acc(text).casefold()
            for slug, key in (("mobilisation", "mobilisation_50"),
                              ("kraft", "low_impact_strength_50"),
                              ("gleichgewicht", "balance_50"),
                              ("balance", "balance_50"),
                              ("dehn", "stretch_50"), ("stretch", "stretch_50")):
                if key.split("_")[0] in low or slug in low:
                    params["slug"] = key
                    break
        elif intent == "afasy_play":
            params.update(parse_quran_ref(text))
        elif intent == "afasy_status":
            pass
        elif intent == "afasy_resume":
            params.update(parse_quran_ref(text))
        elif intent == "afasy_translation":
            toggle = parse_translation_toggle(text)
            if toggle:
                params["toggle"] = toggle
        elif intent == "afasy_repeat":
            pass
        elif intent == "quran_open":
            params.update(parse_quran_ref(text))
            m = re.search(r"\b(seite|page|صفح[ةه])\s*(\d{1,3})\b", text, re.I)
            if m:
                params["page"] = int(m.group(2))
        elif intent == "lists_add":
            params.update(parse_list_item(text))
        elif intent == "prayer_times":
            p = parse_prayer_name(text)
            if p:
                params["prayer"] = p
        elif intent in ("volume_up", "volume_down", "volume_mute",
                        "volume_unmute", "volume_set", "comfort_font",
                        "comfort_display_off", "comfort_back", "comfort_home",
                        "comfort_theme", "panic_stop"):
            params.update(parse_volume_params(text, intent))
        elif intent == "recipes_search":
            # servings check FIRST (before query strip): "for 4 people", "für 6 Personen",
            # "4 servings", "4 pers"
            m = re.search(r"\b(?:for|für)\s+(\d{1,2})\s+(?:people|persons|servings|portions|personen)\b"
                          r"|\b(\d{1,2})\s+(?:servings|portions|pers)\b"
                          r"|\b(\d{1,2})\s+personen\b", text, re.I)
            if m:
                params["servings"] = int(m.group(1) or m.group(2) or m.group(3))
            q = re.sub(r"(?i)\b(rezept|koch|koche|recipe|cook|وصفة|وصفات)\b", " ", text).strip(" :,-")
            if q:
                params["query"] = q.strip()[:80]
        elif intent == "kids_open":
            m = re.search(r"\b(de|en|ar|fr|es|tr|it|ru)\b", text[-40:], re.I)
            if m:
                params["lang_code"] = m.group(1).casefold()
        return params


if __name__ == "__main__":  # pragma: no cover
    r = FastRouter()
    for probe in ["Stelle einen Timer auf 5 Minuten", "أضف حليب إلى قائمة المشتريات",
                  "Öffne Sure 2:255 im Mushaf", "Wie spät ist das Maghrib-Gebet heute?",
                  "Was ist das Wetter morgen?", "I want a cake recipe for 4 people"]:
        print(probe, "->", r.route(probe))
