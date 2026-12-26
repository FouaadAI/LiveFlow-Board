"""LiveFlow OS - modules/sacred_islam.py

Sacred Islam service (Phase 3b, item 1): Quran reading, prayer times, adhkar.

Data source: storage/sacred_islam.db (built by tools/build_sacred_dbs.py):
  surahs, quran_ayahs (604 gapless mushaf pages), quran_translations
  (kind 'translation' | 'transliteration'), reciters, quran_audio_segments
  (file_rel_path only - NO audio blobs in the DB), quran_bookmarks
  (upsert-able per label), adhkar_categories, adhkar_items, prayer_settings.

Voice parity: the service accepts an injected voice hook (e.g. the parent
phase's AccessibilityVoiceEngine). Every voice-facing method returns a
``spoken_summary`` string (German; English fallback is handled by the caller).
The hook itself is optional: ``None`` means visual-only operation, injected
objects are called defensively via ``announce`` so a voice failure can never
break a reading action.

prayer_times(): standalone astronomical calculation (stdlib only):
  solar declination + equation of time (PrayTimes-style formulas),
  standard angles MWL/ISNA/Egypt/Karachi, Asr shadow factor 1 (Standard)
  or 2 (Hanafi), sunrise/sunset with 0.833 deg refraction altitude and
  per-site elevation correction. Accuracy reference: +/-2 min.

No network, no secrets, parameterized SQL everywhere.
"""

from __future__ import annotations

import json
import math
import sqlite3
from dataclasses import dataclass
from datetime import date as _date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple, Union

VALID_TEXT_DIR = ("ltr", "rtl")

# ---------------------------------------------------------------------------
# prayer calculation constants (degrees)
# ---------------------------------------------------------------------------

METHOD_ANGLES: Dict[str, Tuple[float, float]] = {
    # method -> (fajr_angle_deg, isha_angle_deg) below-horizon sun depression
    "MWL": (18.0, 17.0),
    "ISNA": (15.0, 15.0),
    "Egypt": (19.5, 17.5),
    "Karachi": (18.0, 18.0),
}

# twilight offsets in hours (Maghrib = sunset + offset; only used for methods
# that define Isha by minutes - not needed for the four supported methods here)
ASR_FACTORS = {"Standard": 1.0, "Hanafi": 2.0}

RISE_SET_ANGLE = 0.833  # refraction (34') + solar radius (16') in degrees


def _fix_angle(a: float) -> float:
    return a % 360.0


def _fix_hour(h: float) -> float:
    return h % 24.0


def _julian(year: int, month: int, day: int) -> float:
    """Julian day at 0h UT for a Gregorian date."""
    if month <= 2:
        year -= 1
        month += 12
    a = year // 100
    b = 2 - a + a // 4
    return (int(365.25 * (year + 4716)) + int(30.6001 * (month + 1))
            + day + b - 1524.5)


def _sun_position(jd: float) -> Tuple[float, float]:
    """Return (declination_deg, equation_of_time_hours) for a Julian day."""
    d = jd - 2451545.0
    g = math.radians(_fix_angle(357.529 + 0.98560028 * d))
    q = _fix_angle(280.459 + 0.98564736 * d)
    l = math.radians(_fix_angle(q + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)))
    e = math.radians(23.439 - 0.00000036 * d)
    decl = math.degrees(math.asin(math.sin(e) * math.sin(l)))
    ra = math.degrees(math.atan2(math.cos(e) * math.sin(l), math.cos(l))) / 15.0
    eqt = q / 15.0 - _fix_hour(ra)
    # re-center eqt into (-12, +12] hours
    if eqt <= -12.0:
        eqt += 24.0
    elif eqt > 12.0:
        eqt -= 24.0
    return decl, eqt


def _mid_day(jd: float) -> float:
    return _fix_hour(12.0 - _sun_position(jd)[1])


def _sun_angle_time(jd: float, angle_deg: float, estimate_h: float, lat: float,
                    before: bool) -> float:
    """Hours (UTC-scale, local-solar) when sun reaches `angle_deg` depression."""
    decl, _ = _sun_position(jd + estimate_h / 24.0)
    noon = _fix_hour(12.0 - _sun_position(jd + estimate_h / 24.0)[1])
    cos_h = ((-math.sin(math.radians(angle_deg)) - math.sin(math.radians(decl))
              * math.sin(math.radians(lat)))
             / (math.cos(math.radians(decl)) * math.cos(math.radians(lat))))
    if not -1.0 <= cos_h <= 1.0:
        raise ValueError("sun_never_reaches_angle")
    v = math.degrees(math.acos(cos_h)) / 15.0
    return noon - v if before else noon + v


def _asr_time(jd: float, shadow_factor: float, estimate_h: float, lat: float) -> float:
    decl, _ = _sun_position(jd + estimate_h / 24.0)
    delta = math.radians(abs(lat - decl))
    # altitude of sun for asr: arctan(1 / (factor + tan(|lat-decl|)))
    angle = -math.degrees(math.atan(1.0 / (shadow_factor + math.tan(delta))))
    return _sun_angle_time(jd, angle, estimate_h, lat, before=False)


def _hours_to_clock(t: float) -> Tuple[int, int]:
    t = _fix_hour(t + 0.5 / 60.0)  # round to nearest minute
    hour = int(math.floor(t))
    minute = int(round((t - hour) * 60.0))
    if minute == 60:
        hour += 1
        minute = 0
    return (hour % 24, minute)


def local_tz_offset_hours(d: _date) -> float:
    """UTC offset of the host timezone for the given date (dev-host friendly)."""
    naive = datetime(d.year, d.month, d.day, 12, 0)
    off = naive.astimezone().utcoffset()
    return off.total_seconds() / 3600.0 if off is not None else 0.0


def iana_tz_offset_hours(d: _date, iana_name: str) -> float:
    """UTC offset for a named IANA zone on a given date (Berlin summer = +2,
    winter = +1 — DST-aware). Falls back to host offset when zone is unknown."""
    try:
        from zoneinfo import ZoneInfo
        naive = datetime(d.year, d.month, d.day, 12, 0)
        return naive.replace(tzinfo=ZoneInfo(iana_name)).utcoffset().total_seconds() / 3600.0
    except Exception:
        return local_tz_offset_hours(d)


# ---------------------------------------------------------------------------
# service
# ---------------------------------------------------------------------------

MAX_PAGES = 604
MAX_SURAHS = 114


class SacredIslamService:
    """Quran/adhkar/prayer service over sacred_islam.db (read-mostly).

    Only ``quran_bookmarks`` is written (per label upsert). The voice and
    player hooks are injected callables/objects; they are invoked defensively
    so pure-visual flows work without any audio stack present.
    """

    def __init__(self, sacred_db: Union[str, Path],
                 voice: Any = None, player: Any = None,
                 volume_provider: Any = None, panic: Any = None) -> None:
        self.db_path = Path(sacred_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"sacred db not found: {self.db_path}")
        self.voice = voice
        self.player = player
        self.volume_provider = volume_provider   # audio/volume_profiles.VolumeManager
        self.panic = panic                        # modules/panic_stop.PanicStop registry
        self.tasbih_target = 33                   # classic Dhikr round
        self._tasbih_session: Optional[Dict[str, Any]] = None

    def register_with_panic(self) -> None:
        """Bind 'Alles stoppen' + display-off/background-audio channels (Phase 2b)."""
        if self.panic is not None:
            try:
                self.panic.register("sacred_media", self.stop_audio)
            except Exception:
                pass

    def stop_audio(self) -> None:
        """Killswitch hook: stops recitation playback (display-off mode keeps audio)."""
        try:
            stop = getattr(self.player, "stop", None)
            if callable(stop):
                stop()
        except Exception:
            pass

    def set_display_off_audio(self, enabled: bool) -> Dict[str, Any]:
        """'Display aus / Audio läuft weiter': keep recitation playing while the
        screen is off; gain comes from the media_quran_books channel."""
        gain = 0.8
        if self.volume_provider is not None:
            try:
                gain = self.volume_provider.get_effective_gain("media_quran_books")
            except Exception:
                pass
        return {"display_off_audio": bool(enabled), "channel": "media_quran_books",
                "gain": gain}

    # ------------------------------------------------------------------
    # tasbih (Dhikr counter)
    # ------------------------------------------------------------------
    def tasbih_start(self, target: Optional[int] = None) -> Dict[str, Any]:
        t = int(target) if target else self.tasbih_target
        if not 1 <= t <= 10_000:
            raise ValueError("tasbih target must be 1..10000")
        self._tasbih_session = {"count": 0, "target": t, "completed": False}
        self._announce(self.voice, f"Tasbih gestartet, Ziel {t}")
        return dict(self._tasbih_session)

    def tasbih_count(self, n: int = 1) -> Dict[str, Any]:
        if self._tasbih_session is None:
            self.tasbih_start()
        s = self._tasbih_session
        if not isinstance(n, int) or not 1 <= n <= 100:
            raise ValueError("tasbih step must be 1..100")
        s["count"] = min(s["target"], s["count"] + n)
        if s["count"] >= s["target"] and not s["completed"]:
            s["completed"] = True
            self._announce(self.voice, "Tasbih-Ziel erreicht")
        return dict(s)

    def tasbih_reset(self) -> Dict[str, Any]:
        if self._tasbih_session is None:
            self._tasbih_session = {"count": 0, "target": self.tasbih_target,
                                    "completed": False}
        else:
            self._tasbih_session.update(count=0, completed=False)
        return dict(self._tasbih_session)

    # ------------------------------------------------------------------
    # plumbing
    # ------------------------------------------------------------------
    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    @staticmethod
    def _announce(voice: Any, text: str) -> None:
        """Voice hook must never break a reading action."""
        if not voice:
            return
        try:
            announce = getattr(voice, "announce", None)
            if callable(announce):
                announce(text)
            elif callable(voice):
                voice(text)
        except Exception:
            pass

    @staticmethod
    def _ayah_row(conn: sqlite3.Connection, row: Tuple) -> Dict[str, Any]:
        return {
            "surah_number": row[0], "ayah_number": row[1], "ayah_key": row[2],
            "text_uthmani": row[3], "text_simple": row[4],
            "page_number": row[5], "juz_number": row[6], "hizb_quarter": row[7],
            "sajda_type": row[8],
        }

    _AYAH_COLS = ("surah_number, ayah_number, ayah_key, text_uthmani, text_simple, "
                  "page_number, juz_number, hizb_quarter, sajda_type")

    # ------------------------------------------------------------------
    # mushaf navigation
    # ------------------------------------------------------------------
    @staticmethod
    def _validate_page(n: int) -> int:
        if not isinstance(n, int) or isinstance(n, bool):
            raise ValueError("page must be int")
        if not 1 <= n <= MAX_PAGES:
            raise ValueError(f"page must be 1..{MAX_PAGES}, got {n}")
        return n

    def page(self, n: int) -> List[Dict[str, Any]]:
        """List of ayahs shown on mushaf page ``n`` (1..604)."""
        n = self._validate_page(n)
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._AYAH_COLS} FROM quran_ayahs "
                "WHERE page_number=? ORDER BY surah_number, ayah_number", (n,)
            ).fetchall()
            return [self._ayah_row(conn, r) for r in rows]
        finally:
            conn.close()

    def page_bounds(self) -> Dict[int, Dict[str, Any]]:
        """{'1': first ayah of the mushaf, '604': last}."""
        conn = self._connect()
        try:
            first = conn.execute(
                f"SELECT {self._AYAH_COLS} FROM quran_ayahs ORDER BY page_number, "
                "surah_number, ayah_number LIMIT 1").fetchone()
            last = conn.execute(
                f"SELECT {self._AYAH_COLS} FROM quran_ayahs ORDER BY page_number DESC, "
                "surah_number DESC, ayah_number DESC LIMIT 1").fetchone()
            return {1: self._ayah_row(conn, first), 604: self._ayah_row(conn, last)}
        finally:
            conn.close()

    def surah(self, n: int) -> Dict[str, Any]:
        """Surah metadata + all its ayahs (voice-facing: includes spoken_summary)."""
        if not isinstance(n, int) or isinstance(n, bool):
            raise ValueError("surah must be int")
        if not 1 <= n <= MAX_SURAHS:
            raise ValueError(f"surah must be 1..{MAX_SURAHS}, got {n}")
        conn = self._connect()
        try:
            meta = conn.execute(
                "SELECT surah_number, name_ar, name_simple, names_json, revelation_place, "
                "ayah_count, start_page FROM surahs WHERE surah_number=?", (n,)).fetchone()
            if meta is None:
                raise ValueError(f"unknown surah {n}")
            rows = conn.execute(
                f"SELECT {self._AYAH_COLS} FROM quran_ayahs WHERE surah_number=? "
                "ORDER BY ayah_number", (n,)).fetchall()
            names = json.loads(meta[3] or "{}")
            summary = (f"Sure {n} {meta[2]}: {meta[5]} Verse, "
                       f"Beginn auf Seite {meta[6]}")
            return {
                "surah_number": meta[0], "name_ar": meta[1], "name_simple": meta[2],
                "names": names, "revelation_place": meta[4],
                "ayah_count": meta[5], "start_page": meta[6],
                "ayahs": [self._ayah_row(conn, r) for r in rows],
                "spoken_summary": summary,
            }
        finally:
            conn.close()

    def ayah(self, surah: int, num: int) -> Dict[str, Any]:
        """One ayah with surah context (voice-facing: includes spoken_summary)."""
        if not isinstance(surah, int) or isinstance(surah, bool) or \
                not isinstance(num, int) or isinstance(num, bool):
            raise ValueError("surah and ayah must be int")
        if not 1 <= surah <= MAX_SURAHS or num < 1:
            raise ValueError(f"surah must be 1..{MAX_SURAHS} and ayah >= 1")
        conn = self._connect()
        try:
            s = conn.execute(
                "SELECT name_simple, ayah_count FROM surahs WHERE surah_number=?",
                (surah,)).fetchone()
            if s is None:
                raise ValueError(f"unknown surah {surah}")
            if num > s[1]:
                raise ValueError(f"surah {surah} has {s[1]} ayat, got ayah {num}")
            row = conn.execute(
                f"SELECT {self._AYAH_COLS} FROM quran_ayahs WHERE surah_number=? "
                "AND ayah_number=?", (surah, num)).fetchone()
            data = self._ayah_row(conn, row)
            data["surah_name_simple"] = s[0]
            data["spoken_summary"] = (f"Sure {surah} ({s[0]}), Vers {num}, "
                                      f"Seite {data['page_number']}")
            return data
        finally:
            conn.close()

    def next_page(self, current: int) -> int:
        if not isinstance(current, int) or isinstance(current, bool):
            raise ValueError("current page must be int")
        if not 1 <= current < MAX_PAGES:
            raise ValueError(f"no next page for page {current}")
        return current + 1

    def prev_page(self, current: int) -> int:
        if not isinstance(current, int) or isinstance(current, bool):
            raise ValueError("current page must be int")
        if not 1 < current <= MAX_PAGES:
            raise ValueError(f"no previous page for page {current}")
        return current - 1

    # ------------------------------------------------------------------
    # translations
    # ------------------------------------------------------------------
    def ayat_with_translations(self, surah: int, lang_code: str) -> List[Dict[str, Any]]:
        """Ayahs of a surah joined with meaning translations (kind='translation')."""
        if not isinstance(surah, int) or isinstance(surah, bool):
            raise ValueError("surah must be int")
        if not 1 <= surah <= MAX_SURAHS:
            raise ValueError(f"surah must be 1..{MAX_SURAHS}, got {surah}")
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        lang_code = lang_code.strip().lower()
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT a.surah_number, a.ayah_number, a.ayah_key, a.text_uthmani, "
                "a.text_simple, a.page_number, a.juz_number, a.hizb_quarter, a.sajda_type, "
                "t.text_translated, t.translator_name "
                "FROM quran_ayahs a "
                "JOIN quran_translations t ON t.ayah_key = a.ayah_key AND t.kind='translation' "
                "WHERE a.surah_number=? AND t.lang_code=? ORDER BY a.ayah_number",
                (surah, lang_code)).fetchall()
            return [{
                "surah_number": r[0], "ayah_number": r[1], "ayah_key": r[2],
                "text_uthmani": r[3], "text_simple": r[4], "page_number": r[5],
                "juz_number": r[6], "hizb_quarter": r[7], "sajda_type": r[8],
                "translation": r[9], "translator_name": r[10],
            } for r in rows]
        finally:
            conn.close()

    def ayat_with_transliteration(self, surah: int) -> List[Dict[str, Any]]:
        """Ayahs joined with transliteration rows (kind='transliteration')."""
        if not isinstance(surah, int) or isinstance(surah, bool):
            raise ValueError("surah must be int")
        if not 1 <= surah <= MAX_SURAHS:
            raise ValueError(f"surah must be 1..{MAX_SURAHS}, got {surah}")
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT a.surah_number, a.ayah_number, a.ayah_key, a.text_uthmani, "
                "t.text_translated, t.lang_code, t.translator_name "
                "FROM quran_ayahs a "
                "JOIN quran_translations t ON t.ayah_key = a.ayah_key "
                "AND t.kind='transliteration' WHERE a.surah_number=? "
                "ORDER BY a.ayah_number", (surah,)).fetchall()
            return [{
                "surah_number": r[0], "ayah_number": r[1], "ayah_key": r[2],
                "text_uthmani": r[3], "transliteration": r[4],
                "lang_code": r[5], "translator_name": r[6],
            } for r in rows]
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # bookmarks (only writable table)
    # ------------------------------------------------------------------
    def set_bookmark(self, page: int, surah: int, ayah: int, label: str = "default",
                     reciter_id: Optional[str] = None) -> Dict[str, Any]:
        """Upsert the quran_bookmarks row for ``label``. Sacred DB only mutated
        on user-requested bookmark writes (never in tests on the real DB)."""
        if label is None:
            label = "default"
        if not isinstance(label, str) or not label.strip():
            raise ValueError("label must be a non-empty string")
        label = label.strip()
        if not isinstance(page, int) or isinstance(page, bool) or \
                not isinstance(surah, int) or isinstance(surah, bool) or \
                not isinstance(ayah, int) or isinstance(ayah, bool):
            raise ValueError("page, surah and ayah must be int")
        if not 1 <= page <= MAX_PAGES:
            raise ValueError(f"page must be 1..{MAX_PAGES}, got {page}")
        if not 1 <= surah <= MAX_SURAHS:
            raise ValueError(f"surah must be 1..{MAX_SURAHS}, got {surah}")
        now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        conn = self._connect()
        try:
            count = conn.execute(
                "SELECT ayah_count FROM surahs WHERE surah_number=?", (surah,)).fetchone()
            if count is None:
                raise ValueError(f"unknown surah {surah}")
            if not 1 <= ayah <= count[0]:
                raise ValueError(f"ayah must be 1..{count[0]} for surah {surah}")
            key = f"{surah}:{ayah}"
            row = conn.execute(
                "SELECT page_number FROM quran_ayahs WHERE ayah_key=?", (key,)).fetchone()
            if row is None or row[0] != page:
                raise ValueError(f"ayah {key} is not on page {page}")
            existing = conn.execute(
                "SELECT id FROM quran_bookmarks WHERE label=?", (label,)).fetchone()
            if existing:
                conn.execute(
                    "UPDATE quran_bookmarks SET surah_number=?, ayah_number=?, "
                    "page_number=?, reciter_id=?, updated_at=? WHERE label=?",
                    (surah, ayah, page, reciter_id, now, label))
                bid = existing[0]
            else:
                cur = conn.execute(
                    "INSERT INTO quran_bookmarks(label, surah_number, ayah_number, "
                    "page_number, reciter_id, updated_at) VALUES(?,?,?,?,?,?)",
                    (label, surah, ayah, page, reciter_id, now))
                bid = cur.lastrowid
            conn.commit()
            row = conn.execute(
                "SELECT id, label, surah_number, ayah_number, page_number, updated_at "
                "FROM quran_bookmarks WHERE id=?", (bid,)).fetchone()
            summary = (f"Lesezeichen gesetzt: Seite {row[4]}, "
                       f"Sure {row[2]}, Vers {row[3]}")
            self._announce(self.voice, summary)
            return {"id": row[0], "label": row[1], "surah_number": row[2],
                    "ayah_number": row[3], "page_number": row[4],
                    "updated_at": row[5],
                    "spoken_summary": summary}
        finally:
            conn.close()

    def get_bookmark(self, label: str = "default") -> Optional[Dict[str, Any]]:
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, label, surah_number, ayah_number, page_number, reciter_id, "
                "updated_at FROM quran_bookmarks WHERE label=?", (label or "default",)
            ).fetchone()
            if row is None:
                return None
            return {"id": row[0], "label": row[1], "surah_number": row[2],
                    "ayah_number": row[3], "page_number": row[4],
                    "reciter_id": row[5], "updated_at": row[6]}
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # voice announce
    # ------------------------------------------------------------------
    def announce_page(self, page: int, voice: Any = None) -> Dict[str, Any]:
        """Compose 'Seite X: Sure Y, Verse Z bis N' and push it through the
        voice hook. ``voice`` parameter takes precedence over the injected
        hook; caller handles any English fallback."""
        view = self.page(page)
        if not view:
            raise ValueError(f"page {page} has no ayat")
        first, last = view[0], view[-1]
        summary = (f"Seite {page}: Sure {first['surah_number']}, "
                   f"Verse {first['ayah_number']} bis {last['ayah_number']}")
        voice = voice if voice is not None else self.voice
        self._announce(voice, summary)
        return {"page": page, "ayah_count": len(view), "spoken_summary": summary}

    # ------------------------------------------------------------------
    # adhkar
    # ------------------------------------------------------------------
    def adhkar_list(self, category_slug: str) -> List[Dict[str, Any]]:
        """Items of one adhkar category, ordered by sort_order (1-based)."""
        if not isinstance(category_slug, str) or not category_slug.strip():
            raise ValueError("category_slug must be a non-empty string")
        category_slug = category_slug.strip()
        conn = self._connect()
        try:
            cat = conn.execute(
                "SELECT id, slug, title_ar, titles_json FROM adhkar_categories "
                "WHERE slug=?", (category_slug,)).fetchone()
            if cat is None:
                raise ValueError(f"unknown adhkar category '{category_slug}'")
            rows = conn.execute(
                "SELECT id, category_id, sort_order, text_ar, transliteration, "
                "translations_json, reference_source, repeat_count, audio_rel_path "
                "FROM adhkar_items WHERE category_id=? ORDER BY sort_order",
                (cat[0],)).fetchall()
            out = []
            for r in rows:
                out.append({
                    "id": r[0], "category_id": r[1], "index": r[2], "text_ar": r[3],
                    "transliteration": r[4],
                    "translations": json.loads(r[5] or "{}"),
                    "reference_source": r[6], "repeat_count": r[7],
                    "audio_rel_path": r[8],
                })
            return out
        finally:
            conn.close()

    def adhkar_item(self, category_slug: str, index: int) -> Dict[str, Any]:
        """1-based item lookup inside a category (voice-facing)."""
        if not isinstance(index, int) or isinstance(index, bool) or index < 1:
            raise ValueError("index must be int >= 1 (1-based)")
        items = self.adhkar_list(category_slug)
        if index > len(items):
            raise ValueError(f"category '{category_slug}' has {len(items)} items, "
                             f"got index {index}")
        item = items[index - 1]
        item["category_slug"] = category_slug
        item["spoken_summary"] = (
            f"Adhkar {category_slug}, Item {index}: {item['repeat_count']}x wiederholen")
        return item

    # ------------------------------------------------------------------
    # audio (segments carry paths only; playback via injected player)
    # ------------------------------------------------------------------
    def list_reciters(self) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT reciter_id, name_ar, name_en, style, bitrate_kbps, is_downloaded "
                "FROM reciters ORDER BY reciter_id").fetchall()
            return [{"reciter_id": r[0], "name_ar": r[1], "name_en": r[2],
                     "style": r[3], "bitrate_kbps": r[4], "is_downloaded": bool(r[5])}
                    for r in rows]
        finally:
            conn.close()

    def play_ayah(self, surah: int, ayah: int, reciter_id: Optional[str] = None) -> Dict[str, Any]:
        """Resolve the segment path and hand it to the injected player.

        Records nothing: audio caching is the device package manager's job;
        missing players degrade to returning the resolved path only.
        """
        if reciter_id is None:
            reciter_id = "ar.alafasy"
        if not isinstance(reciter_id, str) or not reciter_id.strip():
            raise ValueError("reciter_id must be a non-empty string")
        ayah_row = self.ayah(surah, ayah)  # validates + raises ValueError
        key = ayah_row["ayah_key"]
        conn = self._connect()
        try:
            seg = conn.execute(
                "SELECT file_rel_path FROM quran_audio_segments WHERE reciter_id=? "
                "AND ayah_key=?", (reciter_id, key)).fetchone()
        finally:
            conn.close()
        if seg is None:
            raise ValueError(f"no audio segment for reciter '{reciter_id}', ayah {key}")
        rel_path = seg[0]
        played = False
        player = self.player
        if player is not None:
            try:
                play = getattr(player, "play", None)
                if callable(play):
                    play(rel_path)
                    played = True
                elif callable(player):
                    player(rel_path)
                    played = True
            except Exception:
                played = False
        return {
            "ayah_key": key, "reciter_id": reciter_id,
            "file_rel_path": rel_path, "played": played,
            "spoken_summary": (f"Sure {surah}, Vers {ayah} "
                               f"mit {reciter_id} abspielen"),
        }

    # ------------------------------------------------------------------
    # prayer times (pure astronomy, no DB, no network)
    # ------------------------------------------------------------------
    def prayer_times(self, when: Union[_date, datetime, str, Tuple[int, int, int]],
                     latitude: float, longitude: float, method: str = "MWL",
                     asr: str = "Standard",
                     tz_offset_hours: Optional[float] = None,
                     elevation_m: float = 0.0) -> Dict[str, str]:
        """Astronomical prayer times (solar declination + equation of time).

        when:   datetime.date / datetime / 'YYYY-MM-DD' / (y, m, d).
        method: MWL | ISNA | Egypt | Karachi (fajr/isha angles).
        asr:    'Standard' (shadow factor 1) or 'Hanafi' (factor 2).
        tz_offset_hours: UTC offset for the result clock; None = host local
                offset for that date (Berlin winter = +1).
        elevation_m: site elevation (rise/set angle correction).

        Returns ISO strings with numeric UTC offset, e.g.
        '2026-12-06T05:29:00+01:00'. Accuracy reference +/-2 min.
        """
        if method not in METHOD_ANGLES:
            raise ValueError(f"unknown method '{method}', "
                             f"expected one of {sorted(METHOD_ANGLES)}")
        if asr not in ASR_FACTORS:
            raise ValueError(f"unknown asr juristic '{asr}', "
                             f"expected one of {sorted(ASR_FACTORS)}")
        if isinstance(latitude, bool) or not isinstance(latitude, (int, float)) or \
                not -90.0 <= latitude <= 90.0:
            raise ValueError("latitude must be number in -90..90")
        if isinstance(longitude, bool) or not isinstance(longitude, (int, float)) or \
                not -180.0 <= longitude <= 180.0:
            raise ValueError("longitude must be number in -180..180")
        if tz_offset_hours is not None and (isinstance(tz_offset_hours, bool)
                                            or not isinstance(tz_offset_hours, (int, float))):
            raise ValueError("tz_offset_hours must be number or None")
        if isinstance(elevation_m, bool) or not isinstance(elevation_m, (int, float)) \
                or elevation_m < 0:
            raise ValueError("elevation_m must be non-negative number")

        if isinstance(when, str):
            parts = when.strip().split("-")
            if len(parts) != 3:
                raise ValueError("date string must be 'YYYY-MM-DD'")
            y, m, d = (int(p) for p in parts)
            dt_date = _date(y, m, d)
        elif isinstance(when, datetime):
            dt_date = when.date()
        elif isinstance(when, _date):
            dt_date = when
        elif isinstance(when, (tuple, list)) and len(when) == 3:
            y, m, d = (int(v) for v in when)
            dt_date = _date(y, m, d)
        else:
            raise ValueError("unsupported date type")

        if tz_offset_hours is None:
            tz = local_tz_offset_hours(dt_date)
        else:
            tz = float(tz_offset_hours)

        fajr_angle, isha_angle = METHOD_ANGLES[method]
        shadow = ASR_FACTORS[asr]
        jd = _julian(dt_date.year, dt_date.month, dt_date.day) - longitude / (15.0 * 24.0)
        elevation_correction = (0.0347 * math.sqrt(max(0.0, elevation_m))
                                if elevation_m > 0 else 0.0)
        rise_angle = RISE_SET_ANGLE + elevation_correction

        # sunrise/sunset first - they anchor the high-latitude fallback
        try:
            sunrise = _sun_angle_time(jd, rise_angle, 6.0, latitude, before=True)
            sunset = _sun_angle_time(jd, rise_angle, 18.0, latitude, before=False)
        except ValueError as exc:
            raise ValueError(f"prayer times not computable: {exc}") from exc

        def _night_duration() -> float:
            try:
                sunrise_next = _sun_angle_time(jd + 1.0, rise_angle, 6.0, latitude,
                                               before=True)
            except ValueError:
                sunrise_next = sunrise + 24.0
            night = _fix_hour(sunrise_next - sunset)
            return night if night > 0 else night + 24.0

        def _night_portion_angle_time(angle: float, before: bool) -> float:
            """Night-portion fallback (PrayTimes AngleBased): portion of the
            night = angle/60 of the sunset->sunrise span."""
            portion_h = _night_duration() * (angle / 60.0)
            if before:
                return _fix_hour(sunrise - portion_h)
            return _fix_hour(sunset + portion_h)

        def _safe_angle_time(angle: float, est: float, before: bool) -> float:
            try:
                return _sun_angle_time(jd, angle, est, latitude, before=before)
            except ValueError:
                return _night_portion_angle_time(angle, before)

        fajr = _safe_angle_time(fajr_angle, 5.0, before=True)
        dhuhr = _mid_day(jd)
        asr_t = _asr_time(jd, shadow, 13.0, latitude)
        isha = _safe_angle_time(isha_angle, 18.0, before=False)

        # adjust to local clock (timezone - longitude correction, PrayTimes rule)
        adj = tz - longitude / 15.0
        values = {"fajr": fajr, "sunrise": sunrise, "dhuhr": dhuhr + 1.0 / 60.0,
                  "asr": asr_t, "maghrib": sunset, "isha": isha}
        offset_tz = timezone(timedelta(hours=tz))
        out: Dict[str, str] = {}
        for name, t in values.items():
            h, m = _hours_to_clock(t + adj)
            iso_dt = datetime(dt_date.year, dt_date.month, dt_date.day, h, m,
                              tzinfo=offset_tz)
            out[name] = iso_dt.isoformat(timespec="seconds")
        return out

    def adhan_schedule(self, when: Union[_date, datetime, str, Tuple[int, int, int]],
                       latitude: float, longitude: float,
                       settings: Optional[Dict[str, Any]] = None) -> List[Tuple[str, str, str]]:
        """(prayer, time_iso, alert_type) tuples for one day.

        settings: dict mirroring prayer_settings columns (fajr_alert..isha_alert,
        selected_adhan, method, asr_juristic). Missing keys fall back to
        'adhan' / MWL / Standard.
        """
        settings = settings or {}
        method = settings.get("method") or "MWL"
        asr = settings.get("asr_juristic") or "Standard"
        tz = settings.get("tz_offset_hours")
        times = self.prayer_times(when, latitude, longitude, method=method, asr=asr,
                                  tz_offset_hours=tz)
        schedule = []
        for prayer in ("fajr", "dhuhr", "asr", "maghrib", "isha"):
            alert = settings.get(f"{prayer}_alert") or "adhan"
            schedule.append((prayer, times[prayer], alert))
        return schedule

    def prayer_times_dst(self, when, latitude: float, longitude: float,
                         iana_name: str, method: str = "MWL",
                         asr: str = "Standard") -> Dict[str, str]:
        """Offline-safe DST-aware prayer times: offset resolved from the IANA
        zone for the date (Berlin: summer +2 / winter +1). No network needed
        once tzdata exists on the device."""
        if isinstance(when, str):
            parts = when.strip().split("-")
            y, m, d = (int(p) for p in parts)
            dt_date = _date(y, m, d)
        elif isinstance(when, datetime):
            dt_date = when.date()
        elif isinstance(when, _date):
            dt_date = when
        else:
            raise ValueError("unsupported date type")
        tz = iana_tz_offset_hours(dt_date, iana_name)
        return self.prayer_times(dt_date, latitude, longitude, method=method,
                                 asr=asr, tz_offset_hours=tz)

    def tasbih_announce(self) -> str:
        """Spoken tasbih state for the AccessibilityVoiceEngine."""
        s = self._tasbih_session or {"count": 0, "target": self.tasbih_target,
                                     "completed": False}
        status = "Ziel erreicht" if s["completed"] else f"{s['target'] - s['count']} übrig"
        return f"Tasbih: {s['count']} von {s['target']}, {status}"


# ---------------------------------------------------------------------------
# convenience module-level prayer computation (no DB needed)
# ---------------------------------------------------------------------------

def compute_prayer_times(when: Union[_date, datetime, str, Tuple[int, int, int]],
                         latitude: float, longitude: float, method: str = "MWL",
                         asr: str = "Standard",
                         tz_offset_hours: Optional[float] = None,
                         elevation_m: float = 0.0) -> Dict[str, str]:
    """Standalone prayer-time calculation; identical to
    SacredIslamService.prayer_times (kept for callers without a sacred DB)."""
    service = SacredIslamService.__new__(SacredIslamService)  # skip DB init
    return SacredIslamService.prayer_times(service, when, latitude, longitude,
                                           method, asr, tz_offset_hours, elevation_m)
