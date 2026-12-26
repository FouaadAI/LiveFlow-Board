"""LiveFlow OS - modules/diary.py

Diary service (Phase 3b, item 5) over liveflow.db diary_entries.

Rule-based auto-tagging (Tag-Erkenntnis, multilingual keywords):
  '#idee'      idee/idea/könnte man/what if/...
  '#gesundheit' gesundheit/health/sport/kopfweh/...
  '#aufgabe'   todo/aufgabe/task/must/muss/...
  '#rezept'    rezept/recipe/cook/kochen/...
  '#tagebuch'  fallback tag when nothing matched.

Features: add_entry (tags_json list of strings, deduped), summarize
(first + longest sentence, 240-char cap), LIKE search, Gedankenspiegel
(mirror of two entries + naive shared-tag/keyword-overlap ranking against
prior entries), recent/get/delete.

diary_embeddings is intentionally NOT touched here - vector search is a
later phase.

Parameterized SQL everywhere; input validation via ValueError.
"""

from __future__ import annotations

import json
import re
import sqlite3
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Union
from pathlib import Path

SUMMARY_CHAR_CAP = 240
MAX_CONTENT_CHARS = 20000

_TAG_RULES: List[tuple] = [
    # tag, keywords (casefolded substrings)
    ("#idee", ("idee", "idea", "i had an idea", "eine idee", "was wäre wenn",
               "what if", "konzept", "brainstorm")),
    ("#gesundheit", ("gesundheit", "health", "sport", "kopfweh", "kopfschmerzen",
                     "headache", "müde", "tired", "krank", "sick", "vitamin",
                     "arzt", "doctor", "rücken", "gelenk")),
    ("#aufgabe", ("todo", "to-do", "aufgabe", "task", "muss", "must",
                  "erledigen", "remember to", "don't forget", "nicht vergessen",
                  "deadline", "erinnere")),
    ("#rezept", ("rezept", "rezepte", "recipe", "cook", "kochen", "kochrezept",
                 "zubereiten", "zutaten", "ingredients")),
]
FALLBACK_TAG = "#tagebuch"

_WORD_SPLIT_RE = re.compile(r"[^\w\u0600-\u06ff\u0400-\u04ff]+")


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


def _split_words(text: str) -> List[str]:
    return [w for w in _WORD_SPLIT_RE.split((text or "").casefold()) if w]


def auto_tags(content: str) -> List[str]:
    """Rule-based tag detection; order-stable, deduped."""
    if not isinstance(content, str):
        raise ValueError("content must be a string")
    low = content.casefold()
    tags: List[str] = []
    for tag, keywords in _TAG_RULES:
        for kw in keywords:
            if kw in low:
                if tag not in tags:
                    tags.append(tag)
                break
    if not tags:
        tags.append(FALLBACK_TAG)
    return tags


def split_sentences(text: str) -> List[str]:
    """Tiny sentence helper for summarize (same protection as reader)."""
    if not text:
        return []
    text = re.sub(r"(?<=\d)\.(?=\d)", "\x00DOT\x00", text)
    parts = [p.strip() for p in re.split(r"(?<=[.!?…])\s+", text) if p.strip()]
    return [p.replace("\x00DOT\x00", ".") for p in parts]


class DiaryService:
    """Diary CRUD + naive semantic helpers over liveflow.db."""

    def __init__(self, liveflow_db: Union[str, Path], voice: Any = None) -> None:
        self.db_path = Path(liveflow_db)
        if not self.db_path.exists():
            raise FileNotFoundError(f"liveflow db not found: {self.db_path}")
        self.voice = voice

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path))
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    # ------------------------------------------------------------------
    @staticmethod
    def _entry_dict(row: Tuple) -> Dict[str, Any]:
        return {"id": row[0], "lang_code": row[1], "text_dir": row[2],
                "content": row[3], "summary": row[4], "mood_score": row[5],
                "tags": json.loads(row[6] or "[]"), "source_type": row[7],
                "audio_duration_sec": row[8], "created_at": row[9]}

    _COLS = ("id, lang_code, text_dir, content, summary, mood_score, tags_json, "
             "source_type, audio_duration_sec, created_at")

    # ------------------------------------------------------------------
    def add_entry(self, lang_code: str, text_dir: str, content: str,
                  mood_score: Optional[int] = None, source_type: str = "voice",
                  audio_duration_sec: Optional[float] = None) -> Dict[str, Any]:
        """Insert a diary entry with auto-tags; validates all inputs."""
        if not isinstance(lang_code, str) or not lang_code.strip():
            raise ValueError("lang_code must be a non-empty string")
        if text_dir not in ("ltr", "rtl"):
            raise ValueError("text_dir must be 'ltr' or 'rtl'")
        if not isinstance(content, str) or not content.strip():
            raise ValueError("content must be a non-empty string")
        if len(content) > MAX_CONTENT_CHARS:
            raise ValueError(f"content too long (max {MAX_CONTENT_CHARS} chars)")
        if source_type not in ("voice", "keyboard", "import", "demo"):
            raise ValueError("source_type must be one of voice/keyboard/import/demo")
        if mood_score is not None:
            if isinstance(mood_score, bool) or not isinstance(mood_score, int) \
                    or not 1 <= mood_score <= 5:
                raise ValueError("mood_score must be int 1..5 or None")
        if audio_duration_sec is not None:
            if isinstance(audio_duration_sec, bool) \
                    or not isinstance(audio_duration_sec, (int, float)) \
                    or audio_duration_sec < 0:
                raise ValueError("audio_duration_sec must be non-negative number or None")
        tags = auto_tags(content)
        conn = self._connect()
        try:
            cur = conn.execute(
                "INSERT INTO diary_entries(lang_code, text_dir, content, summary, "
                "mood_score, tags_json, source_type, audio_duration_sec, created_at) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (lang_code.strip().lower(), text_dir, content.strip(), None,
                 mood_score, json.dumps(tags, ensure_ascii=False), source_type,
                 audio_duration_sec, _utcnow_iso()))
            entry_id = cur.lastrowid
            conn.commit()
            summary = (f"Eintrag gespeichert mit Tags "
                       f"{', '.join(tags)}")
            _announce(self.voice, summary)
            return {"id": entry_id, "tags": tags,
                    "spoken_summary": summary}
        finally:
            conn.close()

    def get(self, entry_id: int) -> Dict[str, Any]:
        if not isinstance(entry_id, int) or isinstance(entry_id, bool) or entry_id < 1:
            raise ValueError("entry_id must be int >= 1")
        conn = self._connect()
        try:
            row = conn.execute(
                f"SELECT {self._COLS} FROM diary_entries WHERE id=?",
                (entry_id,)).fetchone()
        finally:
            conn.close()
        if row is None:
            raise ValueError(f"unknown entry id {entry_id}")
        return self._entry_dict(row)

    def recent(self, n: int = 10) -> List[Dict[str, Any]]:
        if not isinstance(n, int) or isinstance(n, bool) or n < 1:
            raise ValueError("n must be int >= 1")
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._COLS} FROM diary_entries ORDER BY id DESC LIMIT ?",
                (n,)).fetchall()
            return [self._entry_dict(r) for r in rows]
        finally:
            conn.close()

    def search(self, query: str) -> List[Dict[str, Any]]:
        """LIKE scan over content (and tags_json) - no embeddings touched."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("query must be a non-empty string")
        if len(query) > 200:
            raise ValueError("query too long (max 200 chars)")
        like = f"%{query.strip().casefold()}%"
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._COLS} FROM diary_entries "
                "WHERE lower(content) LIKE ? OR lower(tags_json) LIKE ? "
                "ORDER BY id DESC LIMIT 100", (like, like)).fetchall()
            return [self._entry_dict(r) for r in rows]
        finally:
            conn.close()

    def summarize(self, entry_id: int) -> Dict[str, Any]:
        """Naive summary: first sentence + longest sentence, <=2 sentences,
        capped at 240 chars. Persisted on the entry (summary column)."""
        entry = self.get(entry_id)
        sentences = split_sentences(entry["content"])
        if not sentences:
            raise ValueError("entry has no sentences to summarize")
        longest = max(sentences, key=len)
        picked = [sentences[0]]
        if longest is not sentences[0]:
            picked.append(longest)
        joined = " ".join(picked)
        if len(joined) > SUMMARY_CHAR_CAP:
            joined = joined[:SUMMARY_CHAR_CAP - 1].rstrip() + "…"
        conn = self._connect()
        try:
            conn.execute("UPDATE diary_entries SET summary=? WHERE id=?",
                         (joined, entry_id))
            conn.commit()
        finally:
            conn.close()
        out = {"entry_id": entry_id, "summary": joined,
               "sentence_count": len(picked),
               "spoken_summary": f"Zusammenfassung: {joined}"}
        _announce(self.voice, "Zusammenfassung erstellt")
        return out

    # ------------------------------------------------------------------
    def _word_set(self, content: str) -> set:
        return {w for w in _split_words(content) if len(w) > 3}

    def mirror(self, old_entry_id: int, new_entry_id: int) -> Dict[str, Any]:
        """Gedanken-Spiegel for two given entries: content, tags, overlap."""
        older = self.get(old_entry_id)
        newer = self.get(new_entry_id)
        shared_tags = sorted(set(older["tags"]) & set(newer["tags"]))
        shared_words = sorted(self._word_set(older["content"])
                              & self._word_set(newer["content"]))
        if older["id"] == newer["id"]:
            raise ValueError("mirror needs two distinct entries")
        older, newer = (older, newer) if older["id"] < newer["id"] else (newer, older)
        summary = (f"Spiegel: {len(shared_tags)} gemeinsame Tags, "
                   f"{len(shared_words)} gemeinsame Wörter")
        _announce(self.voice, summary)
        return {"older": older, "newer": newer,
                "shared_tags": shared_tags, "shared_words": shared_words[:20],
                "spoken_summary": summary}

    def find_prior_similar(self, entry_id: int, limit: int = 5) -> List[Dict[str, Any]]:
        """Naive similarity ranking: shared tags (weight 3) + shared content
        words (weight 1) against all other entries."""
        entry = self.get(entry_id)
        entry_words = self._word_set(entry["content"])
        conn = self._connect()
        try:
            rows = conn.execute(
                f"SELECT {self._COLS} FROM diary_entries WHERE id<>? ORDER BY id DESC",
                (entry_id,)).fetchall()
        finally:
            conn.close()
        scored: List[Dict[str, Any]] = []
        entry_tag_set = set(entry["tags"])
        for row in rows:
            other = self._entry_dict(row)
            other_tag_set = set(other["tags"])
            shared_tags = sorted(entry_tag_set & other_tag_set)
            other_words = self._word_set(other["content"])
            shared_words = entry_words & other_words
            score = 3 * len(shared_tags) + len(shared_words)
            if score > 0:
                scored.append({
                    "entry": other, "score": score,
                    "shared_tags": shared_tags,
                    "shared_word_count": len(shared_words),
                })
        scored.sort(key=lambda item: (-item["score"], -item["entry"]["id"]))
        return scored[:max(0, min(limit, 20))]

    # ------------------------------------------------------------------
    def _embed_local(self, text: str, dim: int = 128) -> List[float]:
        """Deterministic local embedding (no ONNX on dev host): hashed char
        n-grams into a normalized dim-vector. Device swaps in the multilingual
        ONNX model via embed_fn injection; schema/model name stays identical."""
        import hashlib
        import math as _m
        low = text.casefold()
        vec = [0.0] * dim
        for n in (1, 2, 3):
            for i in range(len(low) - n + 1):
                gram = low[i:i + n]
                h = int(hashlib.sha256(gram.encode("utf-8")).hexdigest(), 16)
                idx = h % dim
                sign = 1.0 if (h >> 8) & 1 else -1.0
                vec[idx] += sign / (n * n)
        norm = _m.sqrt(sum(v * v for v in vec)) or 1.0
        return [v / norm for v in vec]

    def vector_search(self, query: str, top_n: int = 5,
                      embed_fn: Optional[Any] = None, dim: int = 128,
                      model_name: str = "liveflow-ngram-v1") -> List[Dict[str, Any]]:
        """Semantic search over diary entries via cosine similarity on
        diary_embeddings (rows written on the fly for entries lacking vectors).

        embed_fn: optional injected multilingual ONNX embedder (device);
        default = deterministic local n-gram embedding (offline, no deps).
        Returns [{id, content, created_at, similarity}...] best-first.
        """
        if not isinstance(query, str) or not query.strip():
            raise ValueError("query must be a non-empty string")
        top_n = int(top_n)
        if not 1 <= top_n <= 50:
            raise ValueError("top_n must be 1..50")
        embed = embed_fn or (lambda t: self._embed_local(t, dim))
        qvec = embed(query)
        qnorm = sum(v * v for v in qvec) ** 0.5 or 1.0
        conn = self._connect()
        try:
            entries = conn.execute(
                "SELECT id, content, created_at, text_dir FROM diary_entries "
                "ORDER BY id DESC LIMIT 500").fetchall()
        finally:
            conn.close()
        scored = []
        for eid, content, created, tdir in entries:
            stored = conn2 = None
            conn2 = self._connect()
            try:
                row = conn2.execute(
                    "SELECT vector_blob FROM diary_embeddings WHERE entry_id=?",
                    (eid,)).fetchone()
            finally:
                conn2.close()
            if row is None:
                evec = embed(content)
                blob = __import__("struct").pack(f"{len(evec)}f", *evec)
                c2 = self._connect()
                try:
                    c2.execute(
                        "INSERT OR IGNORE INTO diary_embeddings(entry_id, model_name, dim, "
                        "vector_blob, norm) VALUES(?,?,?,?,?)",
                        (eid, model_name, len(evec),
                         __import__("sqlite3").Binary(blob),
                         __import__("math").sqrt(sum(v * v for v in evec))))
                    c2.commit()
                finally:
                    c2.close()
                evec_used = evec
            else:
                # verify dimension match with the requested embedder; mismatch ->
                # recompute (injected ONNX model may have a different dim)
                import struct as _s
                unpacked = list(_s.unpack(f"{len(row[0]) // 4}f", row[0]))
                if len(unpacked) != len(qvec):
                    evec_used = embed(content)
                else:
                    evec_used = unpacked
            d = sum(a * b for a, b in zip(qvec, evec_used)) / (qnorm or 1.0)
            scored.append({"id": eid, "content": content[:200], "text_dir": tdir,
                           "created_at": created, "similarity": round(d, 4)})
        scored.sort(key=lambda x: x["similarity"], reverse=True)
        result = scored[:top_n]
        _announce(self.voice, f"Semantische Suche: {len(result)} Treffer")
        return result

    def summarize_all(self, n: int = 20) -> str:
        """Spoken summary of the last n entries (Voice-Parität)."""
        recents = self.recent(n)
        lines = [f"{r['created_at'][:10]}: {r['summary'] or r['content'][:60]}"
                 for r in recents]
        text = " | ".join(lines) if lines else "Noch keine Einträge"
        _announce(self.voice, text[:280])
        return text

    def delete(self, entry_id: int) -> Dict[str, Any]:
        """Delete one entry (diary_embeddings cascades via FK)."""
        if not isinstance(entry_id, int) or isinstance(entry_id, bool) or entry_id < 1:
            raise ValueError("entry_id must be int >= 1")
        conn = self._connect()
        try:
            cur = conn.execute("DELETE FROM diary_entries WHERE id=?", (entry_id,))
            conn.commit()
            deleted = cur.rowcount > 0
            if not deleted:
                raise ValueError(f"unknown entry id {entry_id}")
            summary = "Eintrag gelöscht"
            _announce(self.voice, summary)
            return {"deleted": entry_id, "spoken_summary": summary}
        finally:
            conn.close()
