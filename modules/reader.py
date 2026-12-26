"""LiveFlow OS - modules/reader.py

Reader/e-book service (Phase 3b, item 4) over liveflow.db tables
books_library, book_sentences, reading_clips.

Lifecycle: add_book (status 'queued') -> import_sentences (naive sentence
split with minimal abbreviation protection, continuing sentence_index) ->
open_book ('reading', returns current position) -> next/prev_sentence
(position persisted on books_library) -> read_aloud (injected voice and
player hooks - no-ops without them) -> close_book ('finished'; the split
sentences stay in book_sentences as the persisted cache - 'free memory'
semantics apply to the runtime cache only).

reading_clips: pasted text snippets; clip_sentences splits on the fly and
never persists the split.

Parameterized SQL everywhere; text_dir/lang metadata flow through.
"""

from __future__ import annotations

import re
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple, Union

DEFAULT_SENTENCE_LIMIT = 1
MAX_SENTENCE_CHARS = 600
BOOK_FORMATS = ("txt", "epub", "pdf", "md")

# minimal abbreviation protection for the naive splitter
_ABBREVIATIONS = (
    "z.b", "z.t", "u.a", "u.s.w", "d.h", "vgl", "nr", "mr", "mrs", "ms", "dr",
    "st", "ca", "etc", "bzw", "inkl", "zzgl", "abs", "art", "ff",
)

_SENT_SPLIT_RE = re.compile(
    r"(?<=[.!?…])\s+(?=[^\s\])\"'»])"
)


def _utcnow_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _announce(voice: Any, text: str) -> None:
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


def split_sentences(text: str) -> List[str]:
    """Naive sentence splitter: split on [.!?…] + whitespace, protecting
    common abbreviations (z.B., etc., Dr., ...) and decimals.

    Protected patterns are masked with a placeholder before the split and
    restored afterwards - no NLP, deterministic and stdlib-only.
    """
    if not isinstance(text, str):
        raise ValueError("text must be a string")
    text = text.strip()
    if not text:
        return []
    # protect "3.5" decimal points first
    text = re.sub(r"(?<=\d)\.(?=\d)", "\x00DOT\x00", text)
    # protect abbreviations like "z.B." "etc." "Dr."
    tokens: List[str] = []

    def _mask(match: re.Match) -> str:
        tokens.append(match.group(0))
        return f"\x01{len(tokens) - 1}\x01"

    for abbr in _ABBREVIATIONS:
        text = re.sub(rf"(?<![A-Za-z\u00c0-\u024f]){re.escape(abbr)}\.(?=\s|$)",
                      _mask, text, flags=re.IGNORECASE)
    parts = [p.strip() for p in _SENT_SPLIT_RE.split(text)]
    out: List[str] = []
    for part in parts:
        if not part:
            continue
        part = part.replace("\x00DOT\x00", ".")
        for i, tok in enumerate(tokens):
            part = part.replace(f"\x01{i}\x01", tok)
        # trim overlong fragments at word boundary
        if len(part) > MAX_SENTENCE_CHARS:
            words = part.split(" ")
            buf: List[str] = []
            for w in words:
                buf.append(w)
                if len(" ".join(buf)) >= MAX_SENTENCE_CHARS:
                    out.append(" ".join(buf))
                    buf = []
            if buf:
                out.append(" ".join(buf))
        else:
            out.append(part)
    return out


class ReaderService:
    """E-book + clip reader over liveflow.db (voice parity via injection)."""

    def __init__(self, liveflow_db: Union[str, Path], voice: Any = None,
                 player: Any = None) -> None:
        self.db_path = Path(liveflow_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        self.voice = voice
        self.player = player

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    # library
    # ------------------------------------------------------------------
    def library(self) -> List[Dict[str, Any]]:
        conn = self._connect()
        try:
            rows = conn.execute(
                "SELECT id, title, author, lang_code, text_dir, file_format, file_path, "
                "status, total_chapters, total_sentences, current_chapter, "
                "current_sentence, last_read_at, added_at FROM books_library "
                "ORDER BY added_at DESC").fetchall()
            return [dict(zip(
                ("id", "title", "author", "lang_code", "text_dir", "file_format",
                 "file_path", "status", "total_chapters", "total_sentences",
                 "current_chapter", "current_sentence", "last_read_at", "added_at"),
                r)) for r in rows]
        finally:
            conn.close()

    def add_book(self, title: str, author: str, lang_code: str, text_dir: str,
                 file_format: str, file_path: str) -> Dict[str, Any]:
        """Insert books_library row with status 'queued'."""
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if not isinstance(author, str) or not author.strip():
            raise ValueError("author must be a non-empty string")
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        if text_dir not in ("ltr", "rtl"):
            raise ValueError("text_dir must be 'ltr' or 'rtl'")
        if not isinstance(file_format, str) or file_format.strip().lower() \
                not in BOOK_FORMATS:
            raise ValueError(f"file_format must be one of {BOOK_FORMATS}")
        if not isinstance(file_path, str) or not file_path.strip():
            raise ValueError("file_path must be a non-empty string")
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO books_library(title, author, lang_code, text_dir, "
                "file_format, file_path, status, added_at) VALUES(?,?,?,?,?,?, 'queued', ?)",
                (title.strip(), author.strip(), lang_code.strip().lower(), text_dir,
                 file_format.strip().lower(), file_path.strip(), _utcnow_iso()))
            book_id = cur.lastrowid
            conn.commit()
            return {"id": book_id, "title": title.strip(), "status": "queued",
                    "spoken_summary": f"Buch hinzugefügt: {title.strip()}"}
        finally:
            conn.close()

    # ------------------------------------------------------------------
    # sentences
    # ------------------------------------------------------------------
    def import_sentences(self, book_id: int, chapter_index: int,
                         text: str) -> Dict[str, Any]:
        """Split text into sentences and append with continuing indices."""
        if not isinstance(book_id, int) or isinstance(book_id, bool) or book_id < 1:
            raise ValueError("book_id must be int >= 1")
        if not isinstance(chapter_index, int) or isinstance(chapter_index, bool) \
                or chapter_index < 0:
            raise ValueError("chapter_index must be int >= 0")
        sentences = split_sentences(text)
        if not sentences:
            raise ValueError("text contains no sentences")
        conn = self._connect()
        try:
            book = conn.execute("SELECT id FROM books_library WHERE id=?",
                                (book_id,)).fetchone()
            if book is None:
                raise ValueError(f"unknown book id {book_id}")
            last = conn.execute(
                "SELECT sentence_index FROM book_sentences WHERE book_id=? AND "
                "chapter_index=? ORDER BY sentence_index DESC LIMIT 1",
                (book_id, chapter_index)).fetchone()
            start = (last[0] + 1) if last else 0
            for offset, sent in enumerate(sentences):
                conn.execute(
                    "INSERT INTO book_sentences(book_id, chapter_index, sentence_index, "
                    "text_content) VALUES(?,?,?,?)",
                    (book_id, chapter_index, start + offset, sent))
            totals = conn.execute(
                "SELECT COUNT(DISTINCT chapter_index), COUNT(*) FROM book_sentences "
                "WHERE book_id=?", (book_id,)).fetchone()
            conn.execute(
                "UPDATE books_library SET total_chapters=?, total_sentences=? "
                "WHERE id=?", (totals[0], totals[1], book_id))
            conn.commit()
            return {"book_id": book_id, "chapter_index": chapter_index,
                    "inserted": len(sentences), "start_index": start,
                    "total_sentences": totals[1],
                    "spoken_summary": (f"{len(sentences)} Sätze importiert")}
        finally:
            conn.close()

    def _book_position(self, conn: sqlite3.Connection, book_id: int) -> Tuple[int, int]:
        row = conn.execute(
            "SELECT current_chapter, current_sentence FROM books_library WHERE id=?",
            (book_id,)).fetchone()
        return (row[0], row[1]) if row else (0, 0)

    def open_book(self, book_id: int) -> Dict[str, Any]:
        """Mark 'reading', announce the position, return chapter/sentence."""
        if not isinstance(book_id, int) or isinstance(book_id, bool) or book_id < 1:
            raise ValueError("book_id must be int >= 1")
        conn = self._connect()
        try:
            book = conn.execute("SELECT id, title FROM books_library WHERE id=?",
                                (book_id,)).fetchone()
            if book is None:
                raise ValueError(f"unknown book id {book_id}")
            chapter, sentence = self._book_position(conn, book_id)
            if chapter == 0 and sentence == 0:
                first = conn.execute(
                    "SELECT chapter_index, sentence_index FROM book_sentences "
                    "WHERE book_id=? ORDER BY chapter_index, sentence_index LIMIT 1",
                    (book_id,)).fetchone()
                if first:
                    chapter, sentence = first
            now = _utcnow_iso()
            conn.execute(
                "UPDATE books_library SET status='reading', current_chapter=?, "
                "current_sentence=?, last_read_at=? WHERE id=?",
                (chapter, sentence, now, book_id))
            conn.commit()
            summary = (f"Buch geöffnet, Kapitel {chapter}, "
                       f"Satz {sentence + 1}")
            _announce(self.voice, summary)
            return {"book_id": book_id, "status": "reading",
                    "chapter": chapter, "sentence": sentence,
                    "spoken_summary": summary}
        finally:
            conn.close()

    def _get_book_row(self, conn: sqlite3.Connection, book_id: int) -> Tuple:
        return conn.execute(
            "SELECT id, title, current_chapter, current_sentence, status FROM "
            "books_library WHERE id=?", (book_id,)).fetchone()

    def _sentence_at(self, conn: sqlite3.Connection, book_id: int,
                     chapter: int, sentence: int) -> Optional[Dict[str, Any]]:
        row = conn.execute(
            "SELECT id, book_id, chapter_index, sentence_index, text_content FROM "
            "book_sentences WHERE book_id=? AND chapter_index=? AND sentence_index=?",
            (book_id, chapter, sentence)).fetchone()
        if row is None:
            return None
        return {"id": row[0], "book_id": row[1], "chapter_index": row[2],
                "sentence_index": row[3], "text": row[4]}

    def _next_position(self, conn: sqlite3.Connection, book_id: int,
                       chapter: int, sentence: int, forward: bool) -> Optional[Tuple[int, int]]:
        if forward:
            row = conn.execute(
                "SELECT chapter_index, sentence_index FROM book_sentences WHERE "
                "book_id=? AND (chapter_index > ? OR (chapter_index = ? AND "
                "sentence_index > ?)) ORDER BY chapter_index, sentence_index "
                "LIMIT 1", (book_id, chapter, chapter, sentence)).fetchone()
        else:
            row = conn.execute(
                "SELECT chapter_index, sentence_index FROM book_sentences WHERE "
                "book_id=? AND (chapter_index < ? OR (chapter_index = ? AND "
                "sentence_index < ?)) ORDER BY chapter_index DESC, sentence_index "
                "DESC LIMIT 1", (book_id, chapter, chapter, sentence)).fetchone()
        return (row[0], row[1]) if row else None

    def _navigate(self, book_id: int, forward: bool) -> Dict[str, Any]:
        if not isinstance(book_id, int) or isinstance(book_id, bool) or book_id < 1:
            raise ValueError("book_id must be int >= 1")
        conn = self._connect()
        try:
            book = self._get_book_row(conn, book_id)
            if book is None:
                raise ValueError(f"unknown book id {book_id}")
            chapter, sentence = book[2], book[3]
            pos = self._next_position(conn, book_id, chapter, sentence, forward)
            direction = "nächster" if forward else "voriger"
            if pos is None:
                return {"book_id": book_id, "at_boundary": True,
                        "chapter": chapter, "sentence": sentence,
                        "spoken_summary": f"Kein {direction} Satz"}
            new_chapter, new_sentence = pos
            cur_row = self._sentence_at(conn, book_id, new_chapter, new_sentence)
            conn.execute(
                "UPDATE books_library SET current_chapter=?, current_sentence=?, "
                "last_read_at=? WHERE id=?",
                (new_chapter, new_sentence, _utcnow_iso(), book_id))
            conn.commit()
            return {"book_id": book_id, "at_boundary": False,
                    "chapter": new_chapter, "sentence": new_sentence,
                    "sentence_id": cur_row["id"] if cur_row else None,
                    "text": cur_row["text"] if cur_row else "",
                    "spoken_summary": cur_row["text"] if cur_row
                                      else f"Satz {new_sentence + 1}"}
        finally:
            conn.close()

    def next_sentence(self, book_id: int) -> Dict[str, Any]:
        return self._navigate(book_id, forward=True)

    def prev_sentence(self, book_id: int) -> Dict[str, Any]:
        return self._navigate(book_id, forward=False)

    def read_aloud(self, sentence_id: int, voice: Any = None,
                   player: Any = None) -> Dict[str, Any]:
        """Hand a sentence's TTS text to the injected hooks (no-ops if None)."""
        if not isinstance(sentence_id, int) or isinstance(sentence_id, bool) \
                or sentence_id < 1:
            raise ValueError("sentence_id must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, book_id, text_content FROM book_sentences WHERE id=?",
                (sentence_id,)).fetchone()
        finally:
            conn.close()
        if row is None:
            raise ValueError(f"unknown sentence id {sentence_id}")
        voice = voice if voice is not None else self.voice
        _announce(voice, row[2])
        played = False
        player_obj = player if player is not None else self.player
        if player_obj is not None:
            try:
                play = getattr(player_obj, "play", None)
                if callable(play):
                    play(row[2])
                    played = True
            except Exception:
                played = False
        return {"sentence_id": row[0], "book_id": row[1], "text": row[2],
                "spoken": bool(voice), "played": played,
                "spoken_summary": row[2]}

    # ------------------------------------------------------------------
    # clips
    # ------------------------------------------------------------------
    def add_clip(self, title: str, lang_code: str, text_dir: str,
                 full_text: str, source_label: Optional[str] = None) -> Dict[str, Any]:
        """Store a reading clip (full text persisted; split happens on read)."""
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        if text_dir not in ("ltr", "rtl"):
            raise ValueError("text_dir must be 'ltr' or 'rtl'")
        if not isinstance(full_text, str) or not full_text.strip():
            raise ValueError("full_text must be a non-empty string")
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO reading_clips(title, source_label, lang_code, text_dir, "
                "full_text, created_at) VALUES(?,?,?,?,?,?)",
                (title.strip(), source_label, lang_code.strip().lower(), text_dir,
                 full_text, _utcnow_iso()))
            conn.commit()
            summary = f"Ausschnitt gespeichert: {title.strip()}"
            _announce(self.voice, summary)
            return {"id": cur.lastrowid, "title": title.strip(),
                    "spoken_summary": summary}
        finally:
            conn.close()

    def clip_sentences(self, clip_id: int,
                       start: int = 0, limit: int = DEFAULT_SENTENCE_LIMIT) -> List[Dict[str, Any]]:
        """Split full_text on the fly (never persisted); 0-based paging."""
        if not isinstance(clip_id, int) or isinstance(clip_id, bool) or clip_id < 1:
            raise ValueError("clip_id must be int >= 1")
        if not isinstance(start, int) or isinstance(start, bool) or start < 0:
            raise ValueError("start must be int >= 0")
        if not isinstance(limit, int) or isinstance(limit, bool) or limit < 1:
            raise ValueError("limit must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, title, full_text, current_sentence FROM reading_clips "
                "WHERE id=?", (clip_id,)).fetchone()
        finally:
            conn.close()
        if row is None:
            raise ValueError(f"unknown clip id {clip_id}")
        sentences = split_sentences(row[2])
        window = sentences[start:start + limit]
        return [{"clip_id": row[0], "title": row[1], "position": start + i,
                 "total": len(sentences), "text": s}
                for i, s in enumerate(window)]

    def advance_clip(self, clip_id: int) -> Dict[str, Any]:
        """Bump one reading clip position (persisted) and return the sentence."""
        conn = self._connect()
        try:
            row = conn.execute(
                "SELECT id, full_text, current_sentence FROM reading_clips WHERE id=?",
                (clip_id,)).fetchone()
            if row is None:
                raise ValueError(f"unknown clip id {clip_id}")
            sentences = split_sentences(row[1])
            pos = row[2]
            if pos >= len(sentences):
                return {"clip_id": clip_id, "at_boundary": True,
                        "spoken_summary": "Ende des Ausschnitts"}
            pos = min(pos + 1, len(sentences) - 1) if row[2] >= 0 else 0
            conn.execute("UPDATE reading_clips SET current_sentence=? WHERE id=?",
                         (pos, clip_id))
            conn.commit()
            return {"clip_id": clip_id, "position": pos, "total": len(sentences),
                    "text": sentences[pos],
                    "spoken_summary": sentences[pos]}
        finally:
            conn.close()

    def close_book(self, book_id: int) -> Dict[str, Any]:
        """Status 'finished'. Memory semantics: the runtime TTS cache for the
        book is released by the caller; rows stay as the persisted cache."""
        if not isinstance(book_id, int) or isinstance(book_id, bool) or book_id < 1:
            raise ValueError("book_id must be int >= 1")
        conn = self._connect()
        try:
            book = self._get_book_row(conn, book_id)
            if book is None:
                raise ValueError(f"unknown book id {book_id}")
            conn.execute(
                "UPDATE books_library SET status='finished', last_read_at=? WHERE id=?",
                (_utcnow_iso(), book_id))
            conn.commit()
            return {"book_id": book_id, "status": "finished",
                    "spoken_summary": "Buch abgeschlossen"}
        finally:
            conn.close()
