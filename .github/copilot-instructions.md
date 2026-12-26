# Copilot Instructions — LiveFlow Board

> 🧠 **Bei Arbeit am Repo:** Mein Projekt-Gehirn liegt in `brain/` — `brain/README.md` (Index) + `brain/PROJECT_STATE.md` (aktueller Stand) sind Pflichteinstieg; vertiefte Dateien (`LEARNINGS`, `DECISIONS`, `MISTAKES`, `HARDWARE_NOTES`, `PREFERENCES`) nach Bedarf über den Index. Jede Brain-Datei ≤ 200 Zeilen (verteilt statt monolithisch).

## Project Overview

**LiveFlow Board** is a voice-controlled smart display — **v6 slim-design (CM5-NANO-B + 8" Waveshare 8-DSI-TOUCH-A)**, 221×224×14,2 mm tablet form, Design-Freeze reached 2026-12-05 (see `brain/PROJECT_STATE.md`).

All project docs are written in **German** (`Projekt Plan.md`, `System Prompt & Einrichung.md`). Continue writing user-facing docs and plans in German; code and code comments in English.

## Planned Architecture (4 pillars — from `Projekt Plan.md`)

1. **Local voice pipeline (offline)** — Whisper.cpp for STT, Piper for TTS (`de_DE-thorsten-medium.onnx`), orchestrated by Python scripts. Must run entirely on-device (privacy constraint: voice data never leaves the device).
2. **Cloud brain (Pro mode)** — GLM 5.3 Flash via OpenRouter API (`z-ai/glm-5.3-flash:free` model).
3. **Free live services** — Open-Meteo for Berlin weather (no API key), ntv RSS feeds via ntv-mcp or Tagesschau API for news.
4. **Canvas & touch engine** — animated display of AI-generated content (planned: Kivy UI).

5 implementation phases: hardware/OS setup → voice pipeline → OpenRouter integration → weather/news modules → enclosure + touch UI + autostart. Check `Projekt Plan.md` for the authoritative roadmap before starting new features.

## Build / Test / Lint

Implemented so far: the Python voice pipeline (`liveflow/`, v0.2.0) with pytest — `pip install -e ".[dev]"`, `pytest` (75 tests, ≥80 % coverage gate via `pyproject.toml`), `python -m liveflow doctor`.

**CAD / enclosure state:** Design-Freeze v6 (`enclosure/liveflow-v6.FCStd`, print parts + `PARAMETER_UEBERSICHT_v6.md` + `DRUCKANLEITUNG_v6_SLIM.md`). 🟡 placeholder shapes (connectors, button, mic, speakers, DSI-FPC) must be re-verified against real part STEP files — check `brain/HARDWARE_NOTES.md` before ordering.

## `.github/` Agent Tooling (key convention)

### Instruction files are glob-scoped
`applyTo` frontmatter in `.github/instructions/*.instructions.md` restricts rules by file type. Critically:
- `coding-style`, `patterns`, `performance` apply **only to JS/TS/JSX/TSX** — they do **not** apply to the Python files this project will mostly contain.
- `security.instructions.md` covers both JS/TS **and Python** — its checklist (no hardcoded secrets, input validation, parameterized SQL) applies to all code here.
- `git-workflow`, `agents`, `hooks` apply to everything.

### Agent workflow (from `agents.instructions.md`)
- Use the agents in `.github/agents/`: **planner** (complex features) → **tdd-guide** (new features/bugfixes) → **code-reviewer** (after writing code) → **security-reviewer** (before commits) → **architect**, **build-error-resolver**, **e2e-runner**, **refactor-cleaner**, **doc-updater** as needed.
- Run independent agent/research tasks in parallel, not sequentially.
- Slash-command equivalents live in `.github/prompts/*.prompt.md`.

### `scripts/` — Skill Optimizer suite and custom MCP server
- `mcp_python_server.py`: a **local MCP server** (FastMCP, stdio) exposing `run_python` / `run_script`; executed via a specific interpreter (Anaconda python) and resolving repo root as two parents up from the file. If moved, update `mcp-config.json` accordingly.
- `skill_tracker.py`, `skill_ranker.py`, `skill_updater.py`, `watchdog.py`, `context_loader.py`, `auto_optimize.py`, `mcp_optimizer.py`, `sync_registry.py`: skill usage tracking/optimization. `watchdog.py` runs as a background daemon (PID/log files written to `.github/.skill_optimizer_watchdog.*`); stop it with `python .github/scripts/watchdog.py --stop`.
- `hooks/skill-optimize.json` defines the sessionStart/postToolUse/sessionEnd hook flow (hook event values MUST be JSON arrays; Copilot CLI loads and validates hook files and logs errors for malformed ones).

### `skills/` — 1400+ third-party skill folders
- **Do not grep/glob across `skills/` by accident** — it is a synced library (~1400 folders incl. `node_modules` under skill subfolders). Scope repository searches to the root files and `.github/{agents,prompts,instructions,scripts}`.
- The curated, context-relevant subset is `_MANIFEST_`: `.github/skills/.active-skills` (pruned set: `.prune-list`). Provenance: `.github/PLUGIN_SYNC_REPORT.md` (synced from `github/awesome-copilot`).
- Skills are documentation/prompt assets, never imported as code.

## Conventions to carry into future code

- **No hardcoded secrets anywhere** (API keys go in env vars / MCP secret store — see `security.instructions.md`; the OpenRouter key for the Pi device is handled in deployment config, not source).
- Validate all external input (API payloads, voice transcript parsing) before use.
- New code follows the agent workflow above; docs for the 3D-printed enclosure and print service belong in a German `Druckanleitung.md`, not in this repo.

## Brain update protocol (end of every milestone)

1. Append learnings to `brain/LEARNINGS.md`; new design decisions to `brain/DECISIONS.md` (D# sequential); failures to `brain/MISTAKES.md` (M# sequential, before/after).
2. Refresh `brain/PROJECT_STATE.md` (milestone table + next steps) and create a `SAVEPOINT_<date>_<context>.md` anchor.
3. Keep every `brain/` file **under 200 lines** — at the limit, split into a new topic file and add it to the `brain/README.md` index.

## MANDATORY: Context budget tracking (1M-token limit)

This session's model is configured with a usable context budget of **1,000,000 tokens (~4,000,000 characters)**.

- **Continuously track the estimated cumulative context consumption**: system prompt + tool definitions + conversation messages + file/tool outputs. Update this estimate internally on every turn and after every large tool output.
- **Hard rule at 80% (≥800,000 tokens / ~3,200,000 characters):** Begin your very next response with a prominent, unmissable warning banner that states:
  1. the current estimated consumption in tokens AND characters,
  2. the remaining budget (tokens/characters),
  3. a concrete proposal for a clean session handover: a summary checkpoint (state, open todos, changed files, next steps) so the session can be continued before the context fills up.
- Do not start or continue large file reads, bulk edits, or long-running subagent batches once the 80% threshold is reached or crossed — hand over first.
- Never exceed 90% of the budget; if consumption approaches it, stop active work immediately and emit the handover checkpoint.
