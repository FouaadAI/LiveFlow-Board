"""Vision primitives (capture, detector, tracker, OCR, cache, VLM).

Every real engine sits behind an adapter in this package and imports
its third-party runtime lazily; the daemon core starts - and reports
honest unavailability - without any of them (Phase 2 dependency
discipline, plan K8). Deterministic fakes for tests live in fakes.py.
"""
