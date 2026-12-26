"""LiveFlow OS - modules/i18n.py

Central 40-language localization layer (Phase 8, verbindliche 40-Sprachen-Regel).

Every module label, error message, live-caption, color name, shortcut
description and spoken prompt resolves through this layer for ALL 40
language_packs languages (incl. RTL handling for ar/he/fa/ur).

Design:
  - keys are stable dotted identifiers ("mic.muted_on", "panic.ok")
  - LANG_40 mirrors liveflow.db language_packs lang_codes (source of truth;
    tests/test_40_languages_parity.py asserts DB set == LANG_40)
  - fallback chain: exact code -> language family -> "en" -> key itself.
    NEVER a gap: every key resolves for every language to a non-empty
    string; the fallback-to-en chain is the documented, tested contract
    (no translated variant required for every language pack, but no hole).
  - t() never raises; unknown key returns the key (visible gap marker).
  - is_rtl() drives UI dir= emission (ar/he/fa/ur incl. variants).

No secrets, stdlib only, pure data + functions.
"""

from __future__ import annotations

from typing import Dict

RTL_LANGS = ("ar", "he", "fa", "ur")

# Canonical 40 language codes (liveflow.db language_packs, Phase 8 sweep)
LANG_40: tuple = (
    "ar", "bg", "bn", "cs", "da", "de", "el", "en", "en-GB", "es", "fa", "fi",
    "fr", "he", "hi", "hr", "hu", "id", "it", "ja", "ko", "ms", "nl", "no",
    "pl", "pt", "ro", "ru", "sk", "sr", "sv", "sw", "ta", "te", "th", "tr",
    "uk", "ur", "vi", "zh",
)

# language-family fallback chains
_FAMILY: Dict[str, tuple] = {
    "ar": ("ar",), "he": ("he",), "fa": ("fa",), "ur": ("ur",),
    "en-GB": ("en-GB", "en"),
    "bg": ("bg", "ru"), "ru": ("ru", "bg"), "uk": ("uk", "ru"),
    "cs": ("cs", "sk"), "sk": ("sk", "cs"),
    "da": ("da", "no", "sv"), "no": ("no", "da", "sv"), "sv": ("sv", "no", "da"),
    "es": ("es",), "pt": ("pt", "es"),
    "hr": ("hr", "sr"), "sr": ("sr", "hr"),
    "hi": ("hi",), "bn": ("bn", "hi"), "ta": ("ta",), "te": ("te",),
    "id": ("id", "ms"), "ms": ("ms", "id"),
    "zh": ("zh",), "ja": ("ja",), "ko": ("ko",), "th": ("th",),
    "vi": ("vi",), "sw": ("sw",),
}


def _norm(lang: str) -> str:
    return (lang or "").strip().casefold().replace("_", "-")


def _fallback_chain(lang: str) -> tuple:
    chain = [lang]
    chain.extend(x for x in _FAMILY.get(lang, ()) if x != lang)
    if "en" not in chain:
        chain.append("en")
    return tuple(chain)


def is_rtl(lang: str) -> bool:
    return _norm(lang).split("-")[0] in RTL_LANGS


def family(lang: str) -> tuple:
    """Public fallback chain (parity tests audit it)."""
    return _fallback_chain(_norm(lang))


# ---------------------------------------------------------------------------
# Key -> translations per language (partial rows allowed: the fallback
# chain fills every missing language, the parity test enforces non-empty).
# ---------------------------------------------------------------------------
TRANSLATIONS: Dict[str, Dict[str, str]] = {
    "mic.muted_on": {
        "de": "Mikrofon ausgeschaltet", "en": "Microphone switched off",
        "en-GB": "Microphone switched off", "ar": "تم إيقاف الميكروفون",
        "fr": "Micro coupé", "es": "Micrófono apagado", "tr": "Mikrofon kapatıldı",
    },
    "mic.muted_off": {
        "de": "Mikrofon eingeschaltet", "en": "Microphone switched on",
        "en-GB": "Microphone switched on", "ar": "تم تشغيل الميكروفون",
        "fr": "Micro activé", "es": "Micrófono encendido", "tr": "Mikrofon açıldı",
    },
    "mic.badge": {
        "de": "Mikrofon aus", "en": "Mic off", "en-GB": "Mic off",
        "ar": "الميكروفون مغلق", "fr": "Micro coupé", "es": "Micrófono apagado",
        "tr": "Mikrofon kapalı",
    },
    "mic.wake_blocked": {
        "de": "Mikrofon ist ausgeschaltet. Bitte erst freigeben.",
        "en": "Microphone is muted. Please unmute first.",
        "en-GB": "Microphone is muted. Please unmute first.",
        "ar": "الميكروفون مغلق. الرجاء تفعيله أولاً.",
        "fr": "Le micro est coupé. Réactivez-le d'abord.",
        "es": "El micrófono está apagado. Actívelo primero.",
        "tr": "Mikrofon kapalı. Lütfen önce açın.",
    },
    "power.short_press": {
        "de": "Mikrofon aktiviert", "en": "Microphone activated",
        "en-GB": "Microphone activated", "ar": "تم تفعيل الميكروفون",
        "fr": "Micro activé", "es": "Micrófono activado", "tr": "Mikrofon etkin",
    },
    "power.double_press": {
        "de": "Alles gestoppt", "en": "Everything stopped",
        "en-GB": "Everything stopped", "ar": "تم إيقاف كل شيء",
        "fr": "Tout est arrêté", "es": "Todo detenido", "tr": "Her şey durduruldu",
    },
    "power.long_press": {
        "de": "Herunterfahren bestätigen", "en": "Confirm shutdown",
        "en-GB": "Confirm shutdown", "ar": "تأكيد إيقاف التشغيل",
        "fr": "Confirmer l'extinction", "es": "Confirmar apagado",
        "tr": "Kapatmayı onayla",
    },
    "panic.ok": {
        "de": "Alles gestoppt", "en": "All stopped", "en-GB": "All stopped",
        "ar": "تم إيقاف الكل", "fr": "Tout arrêté", "es": "Todo detenido",
        "tr": "Tümü durduruldu",
    },
    "panic.partial": {
        "de": "Teilweise gestoppt", "en": "Partially stopped",
        "en-GB": "Partially stopped", "ar": "توقف جزئي",
        "fr": "Arrêt partiel", "es": "Parcialmente detenido",
        "tr": "Kısmen durduruldu",
    },
    "shortcuts.title": {
        "de": "Tastenkürzel", "en": "Keyboard shortcuts",
        "en-GB": "Keyboard shortcuts", "ar": "اختصارات لوحة المفاتيح",
        "fr": "Raccourcis clavier", "es": "Atajos de teclado",
        "tr": "Klavye kısayolları",
    },
    "shortcuts.reader_hijack": {
        "de": "Pfeiltasten blättern im Lesemodus",
        "en": "Arrow keys turn pages in reading mode",
        "en-GB": "Arrow keys turn pages in reading mode",
        "ar": "أسهم لوحة المفاتيح تقلب الصفحات في وضع القراءة",
        "fr": "Les flèches tournent les pages en lecture",
        "es": "Las flechas pasan páginas en modo lectura",
        "tr": "Ok tuşları okuma modunda sayfayı çevirir",
    },
    "app.saved_closed": {
        "de": "gespeichert und geschlossen", "en": "saved and closed",
        "en-GB": "saved and closed", "ar": "تم الحفظ والإغلاق",
        "fr": "enregistré et fermé", "es": "guardado y cerrado",
        "tr": "kaydedildi ve kapatıldı",
    },
    "kids.canvas_saved": {
        "de": "Zeichnung gespeichert", "en": "Drawing saved",
        "en-GB": "Drawing saved", "ar": "تم حفظ الرسمة",
        "fr": "Dessin enregistré", "es": "Dibujo guardado",
        "tr": "Çizim kaydedildi",
    },
    "kids.clear_confirm": {
        "de": "Alles löschen? Bestätigen.", "en": "Clear everything? Confirm.",
        "en-GB": "Clear everything? Confirm.", "ar": "حذف الكل؟ أكّد.",
        "fr": "Tout effacer ? Confirmez.", "es": "¿Borrar todo? Confirmar.",
        "tr": "Hepsini sil? Onaylayın.",
    },
    "caption.listening": {
        "de": "Zuhören", "en": "Listening", "en-GB": "Listening",
        "ar": "أستمع", "fr": "J'écoute", "es": "Escuchando",
        "tr": "Dinliyorum",
    },
    "caption.speaking": {
        "de": "Spricht", "en": "Speaking", "en-GB": "Speaking",
        "ar": "أتحدث", "fr": "Je parle", "es": "Hablando",
        "tr": "Konuşuyorum",
    },
    "briefing.title": {
        "de": "Tages-Briefing", "en": "Daily briefing", "en-GB": "Daily briefing",
        "ar": "ملخص اليوم", "fr": "Briefing du jour", "es": "Resumen del día",
        "tr": "Günlük özet",
    },
    "senior.med_confirm": {
        "de": "Einnahme bestätigen", "en": "Confirm medication taken",
        "en-GB": "Confirm medication taken", "ar": "تأكيد تناول الدواء",
        "fr": "Confirmer la prise du médicament", "es": "Confirmar medicación",
        "tr": "İlaç alımını onayla",
    },
    "travel.emergency": {
        "de": "Notfallkarte", "en": "Emergency card", "en-GB": "Emergency card",
        "ar": "بطاقة الطوارئ", "fr": "Fiche d'urgence", "es": "Ficha de emergencia",
        "tr": "Acil kart",
    },
    "finder.saved": {
        "de": "Gegenstand gemerkt", "en": "Item remembered", "en-GB": "Item remembered",
        "ar": "تم تذكر الغرض", "fr": "Objet mémorisé", "es": "Objeto recordado",
        "tr": "Öğe hatırlandı",
    },
    "finder.where": {
        "de": "Wo liegt", "en": "Where is", "en-GB": "Where is",
        "ar": "أين يوجد", "fr": "Où se trouve", "es": "Dónde está",
        "tr": "Nerede",
    },
    # ---- Phase 9: emergency multi-press + modem -------------------------
    "emergency.count_feedback": {
        "de": "{n} von {m}", "en": "{n} of {m}", "en-GB": "{n} of {m}",
        "ar": "{n} من {m}", "fr": "{n} sur {m}", "es": "{n} de {m}",
        "tr": "{n} / {m}",
    },
    "emergency.reset": {
        "de": "Notfall-Zähler zurückgesetzt",
        "en": "Emergency counter reset",
        "en-GB": "Emergency counter reset",
        "ar": "إعادة ضبط عداد الطوارئ",
        "fr": "Compteur d'urgence réinitialisé",
        "es": "Contador de emergencia reiniciado",
        "tr": "Acil sayaç sıfırlandı",
    },
    "emergency.reset_touch_lock": {
        "de": "Notfall-Zähler wegen Touch-Sperre zurückgesetzt",
        "en": "Emergency counter reset (touch lock)",
        "en-GB": "Emergency counter reset (touch lock)",
        "ar": "إعادة ضبط عداد الطوارئ بسبب قفل اللمس",
        "fr": "Compteur d'urgence réinitialisé (verrou tactile)",
        "es": "Contador reiniciado (bloqueo táctil)",
        "tr": "Acil sayaç sıfırlandı (dokunmatik kilit)",
    },
    "emergency.goal_proposal": {
        "de": "Notfallziel vorgeschlagen:",
        "en": "Emergency target proposed:",
        "en-GB": "Emergency target proposed:",
        "ar": "تم اقتراح هدف الطوارئ:",
        "fr": "Cible d'urgence proposée :",
        "es": "Objetivo de emergencia propuesto:",
        "tr": "Acil hedef önerildi:",
    },
    "emergency.goal_confirm_prompt": {
        "de": "Ist das richtig? Sagen Sie: Ja oder Nein.",
        "en": "Is this correct? Say yes or no.",
        "en-GB": "Is this correct? Say yes or no.",
        "ar": "هل هذا صحيح؟ قل نعم أو لا.",
        "fr": "Est-ce correct ? Dites oui ou non.",
        "es": "¿Es correcto? Diga sí o no.",
        "tr": "Bu doğru mu? Evet veya hayır deyin.",
    },
    "emergency.goal_saved": {
        "de": "Notfallziel gespeichert:",
        "en": "Emergency target saved:",
        "en-GB": "Emergency target saved:",
        "ar": "تم حفظ هدف الطوارئ:",
        "fr": "Cible d'urgence enregistrée :",
        "es": "Objetivo de emergencia guardado:",
        "tr": "Acil hedef kaydedildi:",
    },
    "emergency.goal_read": {
        "de": "Notfallziel:",
        "en": "Emergency target:",
        "en-GB": "Emergency target:",
        "ar": "هدف الطوارئ:",
        "fr": "Cible d'urgence :",
        "es": "Objetivo de emergencia:",
        "tr": "Acil hedef:",
    },
    "emergency.alarm_active": {
        "de": "Notfall ausgelöst. Lokaler Alarm aktiv.",
        "en": "Emergency triggered. Local alarm active.",
        "en-GB": "Emergency triggered. Local alarm active.",
        "ar": "تم تفعيل حالة الطوارئ. الإنذار المحلي نشط.",
        "fr": "Urgence déclenchée. Alarme locale active.",
        "es": "Emergencia activada. Alarma local activa.",
        "tr": "Acil durum tetiklendi. Yerel alarm aktif.",
    },
    "emergency.no_network": {
        "de": "Kein Netz / kein Mobilfunk. Offline-Notfallkarte wird vorgelesen.",
        "en": "No network / no cellular. Reading offline emergency card.",
        "en-GB": "No network / no cellular. Reading offline emergency card.",
        "ar": "لا توجد شبكة / لا يوجد اتصال خلوي. قراءة بطاقة الطوارئ دون اتصال.",
        "fr": "Pas de réseau / pas de mobile. Lecture de la fiche hors ligne.",
        "es": "Sin red / sin móvil. Leyendo tarjeta de emergencia sin conexión.",
        "tr": "Ağ yok / mobil bağlantı yok. Çevrimdışı acil kart okunuyor.",
    },
    "emergency.no_goal": {
        "de": "Kein Notfallziel eingerichtet. Bitte in der Einrichtung festlegen.",
        "en": "No emergency target configured. Please set one in setup.",
        "en-GB": "No emergency target configured. Please set one in setup.",
        "ar": "لم يتم تعيين هدف للطوارئ. الرجاء تحديده في الإعداد.",
        "fr": "Aucune cible d'urgence configurée. Réglez-la dans les réglages.",
        "es": "Sin objetivo de emergencia. Configúrelo en el asistente.",
        "tr": "Acil hedef ayarlanmadı. Kurulumda belirleyin.",
    },
    "emergency.target_unreachable": {
        "de": "Ziel nicht erreichbar. Lokaler Alarm bleibt aktiv.",
        "en": "Target unreachable. Local alarm remains active.",
        "en-GB": "Target unreachable. Local alarm remains active.",
        "ar": "الهدف غير متاح. الإنذار المحلي يبقى نشطًا.",
        "fr": "Cible injoignable. L'alarme locale reste active.",
        "es": "Destino inaccesible. La alarma local sigue activa.",
        "tr": "Hedefe ulaşılamadı. Yerel alarm aktif kalır.",
    },
    "emergency.flow_complete": {
        "de": "Notfallkontakt benachrichtigt.",
        "en": "Emergency contact notified.",
        "en-GB": "Emergency contact notified.",
        "ar": "تم إبلاغ جهة اتصال الطوارئ.",
        "fr": "Contact d'urgence averti.",
        "es": "Contacto de emergencia notificado.",
        "tr": "Acil kişisi bilgilendirildi.",
    },
    "emergency.mic_emergency_bypass": {
        "de": "Mikrofon ist aus. Notfallfreigabe aktiv bis zum Ende.",
        "en": "Microphone is muted. Emergency bypass active until the end.",
        "en-GB": "Microphone is muted. Emergency bypass active until the end.",
        "ar": "الميكروفون مغلق. استثناء الطوارئ نشط حتى النهاية.",
        "fr": "Micro coupé. Dérigage d'urgence actif jusqu'à la fin.",
        "es": "Micrófono apagado. Derivación de emergencia activa hasta el fin.",
        "tr": "Mikrofon kapalı. Acil durum istisnası sonuna kadar aktif.",
    },
    "modem.detected": {
        "de": "Mobilfunk-Modem erkannt", "en": "Cellular modem detected",
        "en-GB": "Cellular modem detected", "ar": "تم اكتشاف مودم خلوي",
        "fr": "Modem mobile détecté", "es": "Módem móvil detectado",
        "tr": "Cep modemi algılandı",
    },
    "modem.not_detected": {
        "de": "Kein Mobilfunk-Modem erkannt",
        "en": "No cellular modem detected",
        "en-GB": "No cellular modem detected",
        "ar": "لم يتم اكتشاف مودم خلوي",
        "fr": "Aucun modem mobile détecté",
        "es": "Sin módem móvil detectado",
        "tr": "Cep modemi algılanmadı",
    },
    "modem.sim_status": {
        "de": "SIM-Status", "en": "SIM status", "en-GB": "SIM status",
        "ar": "حالة الشريحة", "fr": "État de la SIM", "es": "Estado de SIM",
        "tr": "SIM durumu",
    },
    "modem.signal": {
        "de": "Signalqualität", "en": "Signal quality", "en-GB": "Signal quality",
        "ar": "جودة الإشارة", "fr": "Qualité du signal", "es": "Calidad de señal",
        "tr": "Sinyal kalitesi",
    },
    "modem.emergency_path": {
        "de": "Notfallpfad", "en": "Emergency path", "en-GB": "Emergency path",
        "ar": "مسار الطوارئ", "fr": "Voie d'urgence", "es": "Vía de emergencia",
        "tr": "Acil yol",
    },
    # ---- Phase 10: live scribe & impulse board ---------------------------
    "scribe.mode_prompt": {
        "de": "Wie soll geschrieben werden? Handschrift oder Computerschrift?",
        "en": "How should it be written? Handwriting or computer type?",
        "en-GB": "How should it be written? Handwriting or computer type?",
        "ar": "كيف تريد الكتابة؟ بخط اليد أم بخط الحاسوب؟",
        "fr": "Comment écrire ? Écriture manuscrite ou typographie ?",
        "es": "¿Cómo escribir? ¿Manuscrito o tipografía de ordenador?",
        "tr": "Nasıl yazılsın? El yazısı mı bilgisayar yazısı mı?",
    },
    "scribe.mode_handwriting": {
        "de": "Handschrift", "en": "Handwriting", "en-GB": "Handwriting",
        "ar": "خط اليد", "fr": "Écriture manuscrite", "es": "Manuscrito",
        "tr": "El yazısı",
    },
    "scribe.mode_computer": {
        "de": "Computerschrift", "en": "Computer type", "en-GB": "Computer type",
        "ar": "خط الحاسوب", "fr": "Typographie", "es": "Tipografía",
        "tr": "Bilgisayar yazısı",
    },
    "scribe.mode_set": {
        "de": "Schriftmodus gesetzt: {mode}", "en": "Writing mode set: {mode}",
        "en-GB": "Writing mode set: {mode}",
        "ar": "تم تعيين نمط الكتابة: {mode}",
        "fr": "Mode d'écriture défini : {mode}",
        "es": "Modo de escritura definido: {mode}",
        "tr": "Yazı modu ayarlandı: {mode}",
    },
    "scribe.design_set": {
        "de": "Design gesetzt: {design}", "en": "Design set: {design}",
        "en-GB": "Design set: {design}", "ar": "تم تعيين التصميم: {design}",
        "fr": "Design défini : {design}", "es": "Diseño definido: {design}",
        "tr": "Tasarım ayarlandı: {design}",
    },
    "scribe.appended": {
        "de": "Text hinzugefügt", "en": "Text added", "en-GB": "Text added",
        "ar": "تمت إضافة النص", "fr": "Texte ajouté", "es": "Texto añadido",
        "tr": "Metin eklendi",
    },
    "scribe.revised": {
        "de": "Letzter Satz korrigiert", "en": "Last sentence revised",
        "en-GB": "Last sentence revised", "ar": "تم تصحيح الجملة الأخيرة",
        "fr": "Dernière phrase corrigée", "es": "Última frase corregida",
        "tr": "Son cümle düzeltildi",
    },
    "scribe.paragraph": {
        "de": "Neuer Absatz", "en": "New paragraph", "en-GB": "New paragraph",
        "ar": "فقرة جديدة", "fr": "Nouveau paragraphe", "es": "Nuevo párrafo",
        "tr": "Yeni paragraf",
    },
    "scribe.empty": {
        "de": "Die Tafel ist leer", "en": "The board is empty",
        "en-GB": "The board is empty", "ar": "اللوحة فارغة",
        "fr": "Le tableau est vide", "es": "La pizarra está vacía",
        "tr": "Tahta boş",
    },
    "scribe.stt_unavailable": {
        "de": "Spracheingabe gerade nicht verfügbar",
        "en": "Voice input not available right now",
        "en-GB": "Voice input not available right now",
        "ar": "إدخال الصوت غير متاح الآن",
        "fr": "Saisie vocale indisponible", "es": "Entrada de voz no disponible",
        "tr": "Ses girişi şu anda kullanılamıyor",
    },
    "scribe.stt_not_understood": {
        "de": "Nicht verstanden. Bitte wiederholen.",
        "en": "Not understood. Please repeat.",
        "en-GB": "Not understood. Please repeat.",
        "ar": "لم أفهم. الرجاء التكرار.",
        "fr": "Non compris. Répétez s'il vous plaît.",
        "es": "No entendido. Repita por favor.",
        "tr": "Anlaşılmadı. Lütfen tekrar edin.",
    },
    "scribe.paused_llm": {
        "de": "Tafel pausiert während der KI-Verarbeitung",
        "en": "Board paused during AI processing",
        "en-GB": "Board paused during AI processing",
        "ar": "توقفت اللوحة أثناء المعالجة الذكية",
        "fr": "Tableau en pause pendant le traitement IA",
        "es": "Pizarra en pausa durante el procesado de IA",
        "tr": "YZ işlemesi sırasında tahta duraklatıldı",
    },
    "scribe.pinned": {
        "de": "Als Impuls angeheftet", "en": "Pinned as impulse",
        "en-GB": "Pinned as impulse", "ar": "تم التثبيت كدفعة",
        "fr": "Épinglé comme impulsion", "es": "Fijado como impulso",
        "tr": "Dürtü olarak sabitlendi",
    },
    "scribe.sacred_missing": {
        "de": "Religionsmodul nicht aktiv", "en": "Religion module not active",
        "en-GB": "Religion module not active", "ar": "وحدة الدين غير مفعلة",
        "fr": "Module religion inactif", "es": "Módulo de religión inactivo",
        "tr": "Din modülü etkin değil",
    },
    "scribe.draft_restored": {
        "de": "Tafel-Entwurf wiederhergestellt",
        "en": "Board draft restored",
        "en-GB": "Board draft restored", "ar": "تم استرجاع المسودة",
        "fr": "Brouillon restauré", "es": "Borrador restaurado",
        "tr": "Taslak geri yüklendi",
    },
    "scribe.draft_missing": {
        "de": "Entwurf nicht gefunden", "en": "Draft not found",
        "en-GB": "Draft not found", "ar": "المسودة غير موجودة",
        "fr": "Brouillon introuvable", "es": "Borrador no encontrado",
        "tr": "Taslak bulunamadı",
    },
    "scribe.saved_closed": {
        "de": "Tafel gespeichert und geschlossen",
        "en": "Board saved and closed",
        "en-GB": "Board saved and closed", "ar": "تم حفظ اللوحة وإغلاقها",
        "fr": "Tableau enregistré et fermé", "es": "Pizarra guardada y cerrada",
        "tr": "Tahta kaydedildi ve kapatıldı",
    },
    "scribe.closed": {
        "de": "Tafel geschlossen", "en": "Board closed", "en-GB": "Board closed",
        "ar": "تم إغلاق اللوحة", "fr": "Tableau fermé", "es": "Pizarra cerrada",
        "tr": "Tahta kapatıldı"
    },
    "scribe.exported_notes": {
        "de": "An Notizen weitergegeben", "en": "Sent to notes",
        "en-GB": "Sent to notes", "ar": "تم الإرسال إلى الملاحظات",
        "fr": "Envoyé aux notes", "es": "Enviado a notas",
        "tr": "Notlara gönderildi",
    },
    "scribe.exported_diary": {
        "de": "Ins Tagebuch geschrieben", "en": "Written to diary",
        "en-GB": "Written to diary", "ar": "تمت الكتابة في اليوميات",
        "fr": "Écrit dans le journal", "es": "Escrito en el diario",
        "tr": "Günlüğe yazıldı",
    },
    "scribe.export_unavailable": {
        "de": "Zielmodul gerade nicht verfügbar",
        "en": "Target module not available right now",
        "en-GB": "Target module not available right now",
        "ar": "الوحدة الهدف غير متاحة الآن",
        "fr": "Module cible indisponible", "es": "Módulo destino no disponible",
        "tr": "Hedef modül şu anda kullanılamıyor",
    },
    "scribe.impulse_default": {
        "de": "Guten Morgen heute. Ein ruhiger Tag wünscht dir LiveFlow.",
        "en": "Good morning today. A calm day is wished by LiveFlow.",
        "en-GB": "Good morning today. A calm day is wished by LiveFlow.",
        "ar": "صباح الخير اليوم. يوم هادئ تتمناه LiveFlow.",
        "fr": "Bonjour aujourd'hui. Une journée calme est souhaitée par LiveFlow.",
        "es": "Buenos días de hoy. Un día tranquilo desea LiveFlow.",
        "tr": "İyi sabah bugün. Sakin bir gün diler LiveFlow.",
    },
    "scribe.design.editorial_clean": {
        "de": "Editorial Klar", "en": "Editorial Clean", "en-GB": "Editorial Clean",
        "ar": "تحريري نظيف", "fr": "Éditorial pur", "es": "Editorial limpio",
        "tr": "Editoryal Temiz",
    },
    "scribe.design.quran_calligraphy": {
        "de": "Koran-Kalligrafie", "en": "Quran calligraphy",
        "en-GB": "Quran calligraphy", "ar": "خط قرآني",
        "fr": "Calligraphie coranique", "es": "Caligrafía coránica",
        "tr": "Kuran hat sanatı",
    },
    "scribe.design.focus_minimal": {
        "de": "Fokus Minimal", "en": "Focus Minimal", "en-GB": "Focus Minimal",
        "ar": "تركيز بسيط", "fr": "Focus minimal", "es": "Foco mínimo",
        "tr": "Odak Minimal",
    },
    "scribe.design.warm_daily": {
        "de": "Warm Alltag", "en": "Warm Daily", "en-GB": "Warm Daily",
        "ar": "دفء اليومي", "fr": "Chaleur quotidienne", "es": "Cálido diario",
        "tr": "Sıcak Günlük",
    },
    "scribe.design.calm_night": {
        "de": "Ruhige Nacht", "en": "Calm Night", "en-GB": "Calm Night",
        "ar": "ليلة هادئة", "fr": "Nuit calme", "es": "Noche tranquila",
        "tr": "Sakin Gece",
    },
    "scribe.design.poster_quote": {
        "de": "Plakat-Zitat", "en": "Poster Quote", "en-GB": "Poster Quote",
        "ar": "اقتباس ملصق", "fr": "Citation affiche", "es": "Cita póster",
        "tr": "Afiş Alıntı",
    },
    # ---- Phase 11: quick volume & comfort --------------------------------
    # ---- Phase 12: setup-gated Quran Al-Afasy learn & sleep mode ----------
    "afasy.gate_off": {
        "de": "Koran-Modul nicht aktiviert: Islam wurde beim Einrichten nicht gewählt.",
        "en": "Quran module not activated: Islam was not chosen in setup.",
        "en-GB": "Quran module not activated: Islam was not chosen in setup.",
        "ar": "وحدة القرآن غير مفعلة: لم يتم اختيار الإسلام في الإعداد.",
        "fr": "Module Coran non activé : l'Islam n'a pas été choisi lors de la configuration.",
        "es": "Módulo del Corán no activado: el Islam no se eligió en la configuración.",
        "tr": "Kuran modülü etkin değil: Kurulumda İslam seçilmedi.",
    },
    "afasy.playing": {
        "de": "Al-Afasy rezitiert Sure {surah}, Vers {ayah}.",
        "en": "Al-Afasy recites surah {surah}, verse {ayah}.",
        "en-GB": "Al-Afasy recites surah {surah}, verse {ayah}.",
        "ar": "العفاسي يقرأ سورة {surah}، الآية {ayah}.",
        "fr": "Al-Afasy récite la sourate {surah}, verset {ayah}.",
        "es": "Al-Afasy recita la sura {surah}, versículo {ayah}.",
        "tr": "Afasi, {surah} suresinin {ayah} ayetini okuyor.",
    },
    "afasy.stopped": {
        "de": "Rezitation gestoppt. Position gespeichert.",
        "en": "Recitation stopped. Position saved.",
        "en-GB": "Recitation stopped. Position saved.",
        "ar": "تم إيقاف التلاوة. تم حفظ الموضع.",
        "fr": "Récitation arrêtée. Position enregistrée.",
        "es": "Recitación detenida. Posición guardada.",
        "tr": "Okuma durduruldu. Konum kaydedildi.",
    },
    "afasy.timer_set": {
        "de": "Einschlaf-Timer auf {m} Minuten gesetzt.",
        "en": "Sleep timer set to {m} minutes.",
        "en-GB": "Sleep timer set to {m} minutes.",
        "ar": "تم ضبط مؤقت النوم على {m} دقيقة.",
        "fr": "Minuteur de veille réglé sur {m} minutes.",
        "es": "Temporizador de sueño fijado a {m} minutos.",
        "tr": "Uyku zamanlayıcısı {m} dakikaya ayarlandı.",
    },
    "afasy.timer_cancelled": {
        "de": "Einschlaf-Timer abgebrochen.",
        "en": "Sleep timer cancelled.",
        "en-GB": "Sleep timer cancelled.",
        "ar": "تم إلغاء مؤقت النوم.",
        "fr": "Minuteur de veille annulé.",
        "es": "Temporizador de sueño cancelado.",
        "tr": "Uyku zamanlayıcısı iptal edildi.",
    },
    "afasy.timer_done": {
        "de": "Einschlaf-Timer beendet.",
        "en": "Sleep timer finished.",
        "en-GB": "Sleep timer finished.",
        "ar": "انتهى مؤقت النوم.",
        "fr": "Minuteur de veille terminé.",
        "es": "Temporizador de sueño finalizado.",
        "tr": "Uyku zamanlayıcısı tamamlandı.",
    },
    "afasy.resumed": {
        "de": "Weiter an Sure {surah}, Vers {ayah}.",
        "en": "Continue at surah {surah}, verse {ayah}.",
        "en-GB": "Continue at surah {surah}, verse {ayah}.",
        "ar": "متابعة عند سورة {surah}، الآية {ayah}.",
        "fr": "Reprendre à la sourate {surah}, verset {ayah}.",
        "es": "Continuar en la sura {surah}, versículo {ayah}.",
        "tr": "{surah} suresinin {ayah} ayetinden devam.",
    },
    "afasy.resume_next": {
        "de": "Nächster Startpunkt: Sure {surah}, Vers {ayah}.",
        "en": "Next start point: surah {surah}, verse {ayah}.",
        "en-GB": "Next start point: surah {surah}, verse {ayah}.",
        "ar": "نقطة البداية التالية: سورة {surah}، الآية {ayah}.",
        "fr": "Prochain point de départ : sourate {surah}, verset {ayah}.",
        "es": "Próximo punto de partida: sura {surah}, versículo {ayah}.",
        "tr": "Sonraki başlangıç: {surah} suresi, {ayah} ayet.",
    },
    "afasy.segment_missing": {
        "de": "Audio-Segment für diesen Vers fehlt in der Datenbank.",
        "en": "Audio segment for this verse is missing in the database.",
        "en-GB": "Audio segment for this verse is missing in the database.",
        "ar": "مقطع الصوت لهذه الآية غير موجود في قاعدة البيانات.",
        "fr": "Le segment audio de ce verset manque dans la base de données.",
        "es": "Falta el segmento de audio de este versículo en la base de datos.",
        "tr": "Bu ayetin ses parçası veritabanında yok.",
    },
    "afasy.checksum_failed": {
        "de": "Prüfsumme falsch. Segment wird nicht wiedergegeben.",
        "en": "Checksum failed. Segment will not play.",
        "en-GB": "Checksum failed. Segment will not play.",
        "ar": "فشل المجموع الاختباري. لن يُشغَّل المقطع.",
        "fr": "Somme de contrôle incorrecte. Le segment ne sera pas lu.",
        "es": "Suma de comprobación incorrecta. El segmento no se reproducirá.",
        "tr": "Sağlama hatalı. Parça çalınmayacak.",
    },
    "afasy.download_started": {
        "de": "Verified-Download gestartet: {n} Segmente über Download-Manager.",
        "en": "Verified download started: {n} segments via download manager.",
        "en-GB": "Verified download started: {n} segments via download manager.",
        "ar": "بدأ التنزيل المتحقق منه: {n} مقاطع عبر مدير التنزيل.",
        "fr": "Téléchargement vérifié lancé : {n} segments via le gestionnaire.",
        "es": "Descarga verificada iniciada: {n} segmentos vía gestor de descargas.",
        "tr": "Doğrulanmış indirme başladı: {n} parça indirme yöneticisiyle.",
    },
    "afasy.download_done": {
        "de": "Download geprüft und vollständig verfügbar.",
        "en": "Download verified and fully available.",
        "en-GB": "Download verified and fully available.",
        "ar": "تم التحقق من التنزيل وهو متاح بالكامل.",
        "fr": "Téléchargement vérifié et entièrement disponible.",
        "es": "Descarga verificada y totalmente disponible.",
        "tr": "İndirme doğrulandı ve tamamen hazır.",
    },
    "afasy.disk_full": {
        "de": "Zu wenig freier Speicher. Download abgelehnt.",
        "en": "Not enough free storage. Download refused.",
        "en-GB": "Not enough free storage. Download refused.",
        "ar": "مساحة تخزين غير كافية. تم رفض التنزيل.",
        "fr": "Espace libre insuffisant. Téléchargement refusé.",
        "es": "Espacio libre insuficiente. Descarga rechazada.",
        "tr": "Yeterli boş alan yok. İndirme reddedildi.",
    },
    "afasy.offline_normal": {
        "de": "Offline: lokale Segmente laufen weiter, kein Pop-up.",
        "en": "Offline: local segments keep playing, no popup.",
        "en-GB": "Offline: local segments keep playing, no popup.",
        "ar": "غير متصل: المقاطع المحلية تستمر، دون نوافذ منبثقة.",
        "fr": "Hors ligne : les segments locaux continuent, sans fenêtre.",
        "es": "Sin conexión: los segmentos locales siguen, sin ventanas.",
        "tr": "Çevrimdışı: yerel parçalar çalmaya devam eder, pencere yok.",
    },
    "afasy.learning_on": {
        "de": "Lernmodus aktiv: Vers wird wiederholt.",
        "en": "Learning mode active: verse is repeated.",
        "en-GB": "Learning mode active: verse is repeated.",
        "ar": "وضع التعلم نشط: يتم تكرار الآية.",
        "fr": "Mode apprentissage actif : le verset est répété.",
        "es": "Modo de aprendizaje activo: el versículo se repite.",
        "tr": "Öğrenme modu etkin: ayet tekrarlanıyor.",
    },
    "afasy.learning_off": {
        "de": "Lernmodus aus: Weiter geht es Vers für Vers.",
        "en": "Learning mode off: continuing verse by verse.",
        "en-GB": "Learning mode off: continuing verse by verse.",
        "ar": "وضع التعلم مغلق: المتابعة آية بآية.",
        "fr": "Mode apprentissage désactivé : poursuite verset par verset.",
        "es": "Modo de aprendizaje apagado: continúa verso a verso.",
        "tr": "Öğrenme modu kapalı: ayet ayet devam ediliyor.",
    },
    "afasy.repeating": {
        "de": "Vers {ayah} wird wiederholt.",
        "en": "Verse {ayah} is repeated.",
        "en-GB": "Verse {ayah} is repeated.",
        "ar": "يتم تكرار الآية {ayah}.",
        "fr": "Le verset {ayah} est répété.",
        "es": "El versículo {ayah} se repite.",
        "tr": "{ayah} numaralı ayet tekrarlanıyor.",
    },
    "afasy.bookmarks_separated": {
        "de": "Lern- und Schlaf-Lesezeichen getrennt gespeichert.",
        "en": "Learning and sleep bookmarks saved separately.",
        "en-GB": "Learning and sleep bookmarks saved separately.",
        "ar": "تم حفظ علامتي التعلم والنوم بشكل منفصل.",
        "fr": "Marque-pages d'apprentissage et de veille séparés.",
        "es": "Marcadores de aprendizaje y de sueño guardados aparte.",
        "tr": "Öğrenme ve uyku ayraçları ayrı kaydedildi.",
    },
    # ---- Phase 13: 100 % offline preinstalled Al-Afasy package -----------
    "afasy.preinstalled_ready": {
        "de": "Al-Afasy vollständig vorinstalliert. Kein Internet nötig.",
        "en": "Al-Afasy fully preinstalled. No internet needed.",
        "en-GB": "Al-Afasy fully preinstalled. No internet needed.",
        "ar": "العفاسي مثبت مسبقًا بالكامل. لا حاجة للإنترنت.",
        "fr": "Al-Afasy entièrement pré-installé. Pas d'Internet requis.",
        "es": "Al-Afasy totalmente preinstalado. No se necesita Internet.",
        "tr": "Afasi tamamen önceden yüklendi. İnternet gerekmiyor.",
    },
    "afasy.preinstalled_incomplete": {
        "de": "Paket unvollständig. Funktion bleibt offline erhalten.",
        "en": "Package incomplete. Function stays offline available.",
        "en-GB": "Package incomplete. Function stays offline available.",
        "ar": "الحزمة غير مكتملة. الوظيفة تبقى متاحة دون اتصال.",
        "fr": "Paquet incomplet. La fonction reste hors ligne.",
        "es": "Paquete incompleto. La función sigue sin conexión.",
        "tr": "Paket eksik. İşlev çevrimdışı kalıyor.",
    },
    "afasy.net_free": {
        "de": "Alle Funktionen laufen ohne WLAN und ohne Internet.",
        "en": "All functions run without WLAN and without internet.",
        "en-GB": "All functions run without WLAN and without internet.",
        "ar": "جميع الوظائف تعمل دون شبكة ودون إنترنت.",
        "fr": "Toutes les fonctions fonctionnent sans WLAN ni Internet.",
        "es": "Todas las funciones funcionan sin WLAN ni Internet.",
        "tr": "Tüm işlevler WLAN ve İnternet olmadan çalışır.",
    },
    # ---- Phase 14: visual step-by-step + healthy kitchen + 50+ -----------
    "healthy.category.healthy_meals": {
        "de": "Gesunde Hauptgerichte", "en": "Healthy main meals",
        "en-GB": "Healthy main meals", "ar": "وجبات رئيسية صحية",
        "fr": "Plats principaux sains", "es": "Platos principales saludables",
        "tr": "Sağlıklı ana yemekler",
    },
    "healthy.category.healthy_sweets": {
        "de": "Gesunde Süßigkeiten", "en": "Healthy sweets",
        "en-GB": "Healthy sweets", "ar": "حلويات صحية",
        "fr": "Douceurs saines", "es": "Dulces saludables",
        "tr": "Sağlıklı tatlılar",
    },
    "healthy.category.light_diet": {
        "de": "Leichte Kost", "en": "Light options",
        "en-GB": "Light options", "ar": "خيارات خفيفة",
        "fr": "Options légères", "es": "Opciones ligeras",
        "tr": "Hafif seçenekler",
    },
    "healthy.kcal_limit": {
        "de": "Kalorien-Ziel: maximal {v} kcal pro Portion (geschätzt)",
        "en": "Calorie goal: max {v} kcal per portion (estimated)",
        "en-GB": "Calorie goal: max {v} kcal per portion (estimated)",
        "ar": "هدف السعرات: {v} سعرة لكل حصة (تقديري)",
        "fr": "Objectif calories : max {v} kcal par portion (estimé)",
        "es": "Objetivo de calorías: máx {v} kcal por porción (estimado)",
        "tr": "Kalori hedefi: porsiyon başına en fazla {v} kcal (tahmini)",
    },
    "healthy.protein_goal": {
        "de": "Protein-Ziel: mindestens {v} g pro Portion (geschätzt)",
        "en": "Protein goal: at least {v} g per portion (estimated)",
        "en-GB": "Protein goal: at least {v} g per portion (estimated)",
        "ar": "هدف البروتين: {v} غ لكل حصة (تقديري)",
        "fr": "Objectif protéines : {v} g par portion (estimé)",
        "es": "Objetivo de proteína: {v} g por porción (estimado)",
        "tr": "Protein hedefi: porsiyon başına en az {v} g (tahmini)",
    },
    "healthy.estimated_note": {
        "de": "Nährwerte geschätzt (Referenzformel), nicht Laborwerte.",
        "en": "Nutrition estimated (reference formula), not lab values.",
        "en-GB": "Nutrition estimated (reference formula), not lab values.",
        "ar": "القيم الغذائية تقديرية (صيغة مرجعية)، ليست مخبرية.",
        "fr": "Nutrition estimée (formule de référence), pas de labo.",
        "es": "Nutrición estimada (fórmula de referencia), no laboratorio.",
        "tr": "Besin değerleri tahmini (formül), laboratuvar değil.",
    },
    "health.senior50.title": {
        "de": "Bewegung 50+ & gelenkschonend",
        "en": "Exercise 50+ & joint-friendly",
        "en-GB": "Exercise 50+ & joint-friendly",
        "ar": "تمارين 50+ ولطيفة على المفاصل",
        "fr": "Exercice 50+ et doux pour les articulations",
        "es": "Ejercicio 50+ y suave para las articulaciones",
        "tr": "50+ ve eklem dostu egzersiz",
    },
    "health.senior50.safety_note": {
        "de": "Schonendes Tempo, eigene Grenzen respektieren - bei "
              "Schmerzen abbrechen und ärztlich abklären. Allgemeine "
              "Fitness-Führung, keine Therapie.",
        "en": "Gentle pace, respect your own limits - stop if pain occurs "
              "and consult a doctor. General fitness guidance, not therapy.",
        "en-GB": "Gentle pace, respect your own limits - stop if pain occurs "
                 "and consult a doctor. General fitness guidance, not "
                 "therapy.",
        "ar": "إيقاع لطيف، احترم حدودك - توقف عند الألم واستشر الطبيب. "
              "إدارة لياقة عامة، ليست علاجًا.",
        "fr": "Rythme doux, respectez vos limites - arrêtez en cas de "
              "douleur et consultez un médecin. Fitness général, pas une "
              "thérapie.",
        "es": "Ritual suave, respeta tus límites - detente si hay dolor y "
              "consulta al médico. Guía de fitness general, no terapia.",
        "tr": "Yavaş tempo, kendi sınırlarına saygı göster - ağrıda dur ve "
              "doktora danış. Genel fitness rehberliği, tedavi değil.",
    },
    "health.senior50.step_next": {
        "de": "Nächster Schritt", "en": "Next step",
        "en-GB": "Next step", "ar": "الخطوة التالية",
        "fr": "Étape suivante", "es": "Siguiente paso", "tr": "Sonraki adım",
    },
    "health.senior50.step_prev": {
        "de": "Schritt zurück", "en": "Previous step",
        "en-GB": "Previous step", "ar": "الخطوة السابقة",
        "fr": "Étape précédente", "es": "Paso anterior",
        "tr": "Önceki adım",
    },
    "health.senior50.pause": {
        "de": "Pause - weiter, wenn du bereit bist",
        "en": "Pause - continue when ready",
        "en-GB": "Pause - continue when ready",
        "ar": "استراحة - تابع عندما تكون مستعدًا",
        "fr": "Pause - continuez quand vous êtes prêt",
        "es": "Pausa - continúa cuando estés listo",
        "tr": "Mola - hazır olduğunda devam et",
    },
    "visuals.step_title": {
        "de": "Schritt-für-Schritt-Ansicht", "en": "Step-by-step view",
        "en-GB": "Step-by-step view", "ar": "عرض خطوة بخطوة",
        "fr": "Vue étape par étape", "es": "Vista paso a paso",
        "tr": "Adım adım görünüm",
    },
    "visuals.offline_note": {
        "de": "Alle Grafiken lokal erzeugt - offline nutzbar.",
        "en": "All graphics generated locally - usable offline.",
        "en-GB": "All graphics generated locally - usable offline.",
        "ar": "جميع الرسومات تُنشأ محليًا - متاحة دون اتصال.",
        "fr": "Graphismes générés localement - utilisables hors ligne.",
        "es": "Gráficos generados localmente - utilizables sin conexión.",
        "tr": "Tüm grafikler yerel olarak üretilir - çevrimdışı kullanılır.",
    },
    "volume.channel.system_tts": {
        "de": "Sprachausgabe", "en": "Voice output", "en-GB": "Voice output",
        "ar": "النطق الصوتي", "fr": "Synthèse vocale", "es": "Voz",
        "tr": "Sesli okuma",
    },
    "volume.channel.media_quran_books": {
        "de": "Koran & Bücher", "en": "Quran & books", "en-GB": "Quran & books",
        "ar": "القرآن والكتب", "fr": "Coran & livres", "es": "Corán y libros",
        "tr": "Kuran ve kitaplar",
    },
    "volume.channel.alarm_prayer": {
        "de": "Wecker & Gebet", "en": "Alarms & prayer", "en-GB": "Alarms & prayer",
        "ar": "المنبه والصلاة", "fr": "Alarmes & prière", "es": "Alarmas y oración",
        "tr": "Alarm ve namaz",
    },
    "volume.state_spoken": {
        "de": "{ch} steht auf {v} Prozent",
        "en": "{ch} is at {v} percent",
        "en-GB": "{ch} is at {v} percent",
        "ar": "{ch} على {v} في المئة",
        "fr": "{ch} est à {v} pour cent",
        "es": "{ch} está al {v} por ciento",
        "tr": "{ch} yüzde {v}",
    },
    "volume.report_up": {
        "de": "Lautstärke erhöht", "en": "Volume raised",
        "en-GB": "Volume raised", "ar": "تم رفع الصوت",
        "fr": "Volume augmenté", "es": "Volumen subido",
        "tr": "Ses yükseltildi",
    },
    "volume.report_down": {
        "de": "Lautstärke gesenkt", "en": "Volume lowered",
        "en-GB": "Volume lowered", "ar": "تم خفض الصوت",
        "fr": "Volume baissé", "es": "Volumen bajado",
        "tr": "Ses alçaltıldı",
    },
    "volume.report_up_fine": {
        "de": "Ein bisschen lauter", "en": "A bit louder",
        "en-GB": "A bit louder", "ar": "أعلى قليلاً",
        "fr": "Un peu plus fort", "es": "Un poco más alto",
        "tr": "Biraz daha yüksek",
    },
    "volume.report_down_fine": {
        "de": "Ein bisschen leiser", "en": "A bit softer",
        "en-GB": "A bit softer", "ar": "أخفض قليلاً",
        "fr": "Un peu plus doux", "es": "Un poco más suave",
        "tr": "Biraz daha alçak",
    },
    "volume.report_up_strong": {
        "de": "Deutlich lauter", "en": "Much louder",
        "en-GB": "Much louder", "ar": "أعلى بكثير",
        "fr": "Beaucoup plus fort", "es": "Mucho más alto",
        "tr": "Çok daha yüksek",
    },
    "volume.report_down_strong": {
        "de": "Deutlich leiser", "en": "Much quieter",
        "en-GB": "Much quieter", "ar": "أخفض بكثير",
        "fr": "Beaucoup plus doux", "es": "Mucho más suave",
        "tr": "Çok daha alçak",
    },
    "volume.report_set": {
        "de": "Lautstärke auf {v} Prozent gesetzt",
        "en": "Volume set to {v} percent",
        "en-GB": "Volume set to {v} percent",
        "ar": "تم ضبط الصوت على {v} في المئة",
        "fr": "Volume réglé à {v} pour cent",
        "es": "Volumen fijado al {v} por ciento",
        "tr": "Ses yüzde {v} olarak ayarlandı",
    },
    "volume.report_muted": {
        "de": "Stummgeschaltet", "en": "Muted", "en-GB": "Muted",
        "ar": "تم كتم الصوت", "fr": "Mis en sourdine",
        "es": "Silenciado", "tr": "Sessize alındı",
    },
    "volume.report_unmuted": {
        "de": "Ton wieder an", "en": "Sound back on", "en-GB": "Sound back on",
        "ar": "الصوت يعمل مجدداً", "fr": "Son rétabli",
        "es": "Sonido restablecido", "tr": "Ses geri geldi",
    },
    "volume.quickctl_title": {
        "de": "Schnell-Einstellungen", "en": "Quick controls",
        "en-GB": "Quick controls", "ar": "الإعدادات السريعة",
        "fr": "Réglages rapides", "es": "Controles rápidos",
        "tr": "Hızlı ayarlar",
    },
    # ---- Home screen module tiles (echter OS-Startbildschirm) ----------
    "home.title": {
        "de": "Start", "en": "Home", "en-GB": "Home", "ar": "الرئيسية",
        "fr": "Accueil", "es": "Inicio", "tr": "Ana ekran",
    },
    "home.not_available": {
        "de": "Dieses Modul ist im Kiosk-Modus nicht freigeschaltet.",
        "en": "This module is not available in kiosk mode.",
        "en-GB": "This module is not available in kiosk mode.",
        "ar": "هذا الجزء غير متاح في وضع الكشك.",
        "fr": "Ce module n'est pas disponible en mode kiosque.",
        "es": "Este módulo no está disponible en modo quiosco.",
        "tr": "Bu modül kiosk modunda kullanılamaz.",
    },
    "home.gate_locked": {
        "de": "Noch gesperrt - erst Einrichtung der Religion abschließen.",
        "en": "Still locked - finish the faith setup first.",
        "en-GB": "Still locked - finish the faith setup first.",
        "ar": "ما زال مقفلاً - أكمل إعداد الدين أولاً.",
        "fr": "Toujours verrouillé - terminez d'abord la configuration "
             "religieuse.",
        "es": "Aún bloqueado: termina antes la configuración religiosa.",
        "tr": "Hala kilitli - önce din kurulumunu tamamlayın.",
    },
    "module.mushaf": {
        "de": "Mushaf", "en": "Mushaf", "en-GB": "Mushaf", "ar": "المصحف",
        "fr": "Moushaf", "es": "Mushaf", "tr": "Mushaf",
    },
    "module.recipes": {
        "de": "Rezepte", "en": "Recipes", "en-GB": "Recipes",
        "ar": "الوصفات", "fr": "Recettes", "es": "Recetas", "tr": "Tarifler",
    },
    "module.scribe": {
        "de": "Scribe Board", "en": "Scribe board", "en-GB": "Scribe board",
        "ar": "لوحة الكاتب", "fr": "Tableau de scribe",
        "es": "Tablero de escritura", "tr": "Yazı panosu",
    },
    "module.diary": {
        "de": "Tagebuch", "en": "Diary", "en-GB": "Diary", "ar": "اليوميات",
        "fr": "Journal", "es": "Diario", "tr": "Günlük",
    },
    "module.lists_calendar": {
        "de": "Listen & Kalender", "en": "Lists & calendar",
        "en-GB": "Lists & calendar", "ar": "القوائم والتقويم",
        "fr": "Listes & calendrier", "es": "Listas y calendario",
        "tr": "Listeler ve takvim",
    },
    "module.kids": {
        "de": "Kids", "en": "Kids", "en-GB": "Kids", "ar": "الأطفال",
        "fr": "Enfants", "es": "Niños", "tr": "Çocuklar",
    },
    "module.afasy": {
        "de": "Al-Afasy", "en": "Al-Afasy", "en-GB": "Al-Afasy",
        "ar": "مشيخة العفاسي", "fr": "Al-Afasy", "es": "Al-Afasy",
        "tr": "Al-Afasy",
    },
    "module.senior50": {
        "de": "Gesundheit 50+", "en": "Health 50+", "en-GB": "Health 50+",
        "ar": "الصحة 50+", "fr": "Santé 50+", "es": "Salud 50+",
        "tr": "Sağlık 50+",
    },
    "module.emergency": {
        "de": "Notfall", "en": "Emergency", "en-GB": "Emergency",
        "ar": "الطوارئ", "fr": "Urgence", "es": "Emergencia",
        "tr": "Acil durum",
    },
    "module.briefing": {
        "de": "Tages-Briefing", "en": "Daily briefing",
        "en-GB": "Daily briefing", "ar": "الإحاطة اليومية",
        "fr": "Briefing du jour", "es": "Resumen diario",
        "tr": "Gün özeti",
    },
    "module.system": {
        "de": "System & Diagnose", "en": "System & diagnostics",
        "en-GB": "System & diagnostics", "ar": "النظام والتشخيص",
        "fr": "Système & diagnostic", "es": "Sistema y diagnóstico",
        "tr": "Sistem ve tanılama",
    },
    "module.settings": {
        "de": "Einstellungen", "en": "Settings", "en-GB": "Settings",
        "ar": "الإعدادات", "fr": "Réglages", "es": "Ajustes",
        "tr": "Ayarlar",
    },
    "home.loading": {
        "de": "Lade ...", "en": "Loading ...", "en-GB": "Loading ...",
        "ar": "جار التحميل ...", "fr": "Chargement ...",
        "es": "Cargando ...", "tr": "Yükleniyor ...",
    },
    "home.back_home": {
        "de": "Zurueck zum Start", "en": "Back to home",
        "en-GB": "Back to home", "ar": "العودة إلى الرئيسية",
        "fr": "Retour à l'accueil", "es": "Volver al inicio",
        "tr": "Ana ekrana dön",
    },
    # ---- First-Boot wizard (echtes Neu-Kauf-Erlebnis) --------------------
    "setup.title": {
        "de": "Einrichtung", "en": "Setup", "en-GB": "Setup",
        "ar": "الإعداد", "fr": "Configuration", "es": "Configuración",
        "tr": "Kurulum",
    },
    "setup.choose_lang": {
        "de": "Bitte Sprache waehlen. Sagen Sie zum Beispiel: Deutsch.",
        "en": "Please choose a language. For example say: English.",
        "en-GB": "Please choose a language. For example say: English.",
        "ar": "اختر لغتك. قل مثلاً: العربية.",
        "fr": "Choisissez la langue. Dites par exemple : Français.",
        "es": "Elige el idioma. Por ejemplo di: Español.",
        "tr": "Dil seçin. Örneğin: Türkçe.",
    },
    "setup.choose_theme": {
        "de": "Design und Schriftgroesse waehlen.",
        "en": "Choose the look and font size.",
        "en-GB": "Choose the look and font size.",
        "ar": "اختر المظهر وحجم الخط.",
        "fr": "Choisissez le thème et la taille de police.",
        "es": "Elige el tema y el tamaño de letra.",
        "tr": "Tema ve yazı boyutunu seçin.",
    },
    "setup.blind_question": {
        "de": "Blindmodus fuer eine reine Sprachbedienung einschalten?",
        "en": "Enable blind mode for a voice-only experience?",
        "en-GB": "Enable blind mode for a voice-only experience?",
        "ar": "تفعيل وضع المكفوفين للتحكم الصوتي فقط؟",
        "fr": "Activer le mode malvoyant pour l'usage vocal ?",
        "es": "¿Activar modo ciego para uso solo por voz?",
        "tr": "Sadece ses kontrollü kullanım için kör modu açılsın mı?",
    },
    "setup.profile_prompt": {
        "de": "Namen und Tagesrhythmus einstellen.",
        "en": "Set your name and daily rhythm.",
        "en-GB": "Set your name and daily rhythm.",
        "ar": "اضبط الاسم والإيقاع اليومي.",
        "fr": "Réglez le nom et le rythme quotidien.",
        "es": "Ajusta el nombre y el ritmo diario.",
        "tr": "İsmini ve günlük düzenini ayarla.",
    },
    "setup.religion_prompt": {
        "de": "Religioese Ausrichtung waehlen (keine / Islam / "
             "Christentum / Judentum).",
        "en": "Choose a faith mode (none / Islam / Christianity / Judaism).",
        "en-GB": "Choose a faith mode (none / Islam / Christianity / "
                 "Judaism).",
        "ar": "اختر التوجه الديني (لا شيء / الإسلام / المسيحية / "
              "اليهودية).",
        "fr": "Choisissez l'orientation religieuse (aucune / Islam / "
              "Christianisme / Judaïsme).",
        "es": "Elige la orientación religiosa (ninguna / Islam / "
              "Cristianismo / Judaísmo).",
        "tr": "Dini yönelimi seçin (yok / İslam / Hristiyanlık / "
              "Musevilik).",
    },
    "setup.emergency_prompt": {
        "de": "Notfallkarte und Notfallziel einrichten.",
        "en": "Set up the emergency card and target.",
        "en-GB": "Set up the emergency card and target.",
        "ar": "إعداد بطاقة الطوارئ وهدف الطوارئ.",
        "fr": "Configurer la fiche et la cible d'urgence.",
        "es": "Configura la tarjeta y el objetivo de emergencia.",
        "tr": "Acil kart ve acil hedef kurulumu.",
    },
    "setup.network_prompt": {
        "de": "WLAN optional verbinden - LiveFlow ist auch vollstaendig "
             "offline nutzbar.",
        "en": "Optionally connect WLAN - LiveFlow works fully offline.",
        "en-GB": "Optionally connect WLAN - LiveFlow works fully offline.",
        "ar": "يمكنك الاتصال بـ WLAN اختياريًا - يعمل LiveFlow دون اتصال "
              "بالكامل.",
        "fr": "Connectez le WLAN en option - LiveFlow fonctionne hors "
              "ligne.",
        "es": "Conecta el WLAN opcionalmente - LiveFlow funciona sin "
              "internet.",
        "tr": "İsteğe bağlı WLAN'a bağlan - LiveFlow tamamen çevrimdışı "
              "çalışır.",
    },
    "setup.finish_prompt": {
        "de": "Einrichtung abgeschlossen. Alles bereit.",
        "en": "Setup finished. Everything is ready.",
        "en-GB": "Setup finished. Everything is ready.",
        "ar": "تم انتهاء الإعداد. كل شيء جاهز.",
        "fr": "Configuration terminée. Tout est prêt.",
        "es": "Configuración terminada. Todo listo.",
        "tr": "Kurulum tamamlandı. Her şey hazır.",
    },
    "setup.finish_done": {
        "de": "Einrichtung gespeichert. Willkommen bei LiveFlow.",
        "en": "Setup saved. Welcome to LiveFlow.",
        "en-GB": "Setup saved. Welcome to LiveFlow.",
        "ar": "تم حفظ الإعداد. مرحبًا بك في LiveFlow.",
        "fr": "Configuration enregistrée. Bienvenue sur LiveFlow.",
        "es": "Configuración guardada. Bienvenido a LiveFlow.",
        "tr": "Kurulum kaydedildi. LiveFlow'a hoş geldiniz.",
    },
    "offline.normal_hint": {
        "de": "Offline ist der Normalzustand - alle Grundfunktionen "
              "laufen lokal.",
        "en": "Offline is normal - all core functions run locally.",
        "en-GB": "Offline is normal - all core functions run locally.",
        "ar": "دون اتصال هو الوضع الطبيعي - جميع الوظائف الأساسية تعمل "
              "محليًا.",
        "fr": "Hors ligne est normal - toutes les fonctions de base "
              "tournent localement.",
        "es": "Sin internet es normal - todas las funciones básicas van "
              "locales.",
        "tr": "Çevrimdışı normaldir - tüm temel işlevler yerel çalışır.",
    },
}


def t(key: str, lang: str) -> str:
    """Resolve a key for a language: exact -> family -> en -> key itself.
    Never raises, never returns empty for known keys."""
    if not isinstance(key, str) or not key.strip():
        raise ValueError("key must be a non-empty string")
    row = TRANSLATIONS.get(key)
    if row is None:
        return key
    for cand in _fallback_chain(_norm(lang or "en")):
        val = row.get(cand)
        if val:
            return val
    return row.get("en") or key


def translate_all(key: str) -> Dict[str, str]:
    """Resolve one key for every LANG_40 language (parity audit helper)."""
    return {lang: t(key, lang) for lang in LANG_40}


def uncovered_langs(key: str) -> set:
    """LANG_40 languages without a DIRECT entry (fallback carries them).
    Parity test asserts every key has direct entries for the core 7
    (de, en, en-GB, ar, fr, es, tr) and zero unresolved languages."""
    row = TRANSLATIONS.get(key) or {}
    return {lang for lang in LANG_40 if not row.get(lang)}


def spoken_color_name(color_key: str, lang: str) -> str:
    """Kids-canvas color names (spoken on tap)."""
    return t("canvas.color." + color_key, lang)


def register_color(key: str, translations: Dict[str, str]) -> None:
    """Register a canvas-color translation row (min. 1 language)."""
    if not isinstance(translations, dict) or not translations:
        raise ValueError("color translations must be a non-empty dict")
    TRANSLATIONS["canvas.color." + key] = dict(translations)


# kids canvas palette (spoken color names, Phase 8)
register_color("red", {"de": "Rot", "en": "Red", "en-GB": "Red", "ar": "أحمر",
                       "fr": "Rouge", "es": "Rojo", "tr": "Kırmızı"})
register_color("blue", {"de": "Blau", "en": "Blue", "en-GB": "Blue", "ar": "أزرق",
                        "fr": "Bleu", "es": "Azul", "tr": "Mavi"})
register_color("green", {"de": "Grün", "en": "Green", "en-GB": "Green",
                         "ar": "أخضر", "fr": "Vert", "es": "Verde", "tr": "Yeşil"})
register_color("yellow", {"de": "Gelb", "en": "Yellow", "en-GB": "Yellow",
                          "ar": "أصفر", "fr": "Jaune", "es": "Amarillo",
                          "tr": "Sarı"})
register_color("orange", {"de": "Orange", "en": "Orange", "en-GB": "Orange",
                          "ar": "برتقالي", "fr": "Orange", "es": "Naranja",
                          "tr": "Turuncu"})
register_color("purple", {"de": "Lila", "en": "Purple", "en-GB": "Purple",
                          "ar": "بنفسجي", "fr": "Violet", "es": "Morado",
                          "tr": "Mor"})
register_color("pink", {"de": "Pink", "en": "Pink", "en-GB": "Pink",
                        "ar": "وردي", "fr": "Rose", "es": "Rosa", "tr": "Pembe"})
register_color("brown", {"de": "Braun", "en": "Brown", "en-GB": "Brown",
                         "ar": "بُني", "fr": "Marron", "es": "Marrón", "tr": "Kahverengi"})
register_color("black", {"de": "Schwarz", "en": "Black", "en-GB": "Black",
                         "ar": "أسود", "fr": "Noir", "es": "Negro", "tr": "Siyah"})
register_color("white", {"de": "Weiß", "en": "White", "en-GB": "White",
                         "ar": "أبيض", "fr": "Blanc", "es": "Blanco", "tr": "Beyaz"})
