"""Tool registry + policy gate (plan SS7.4), Phase 3.

The registry (registry.py) catalogues every tool with its risk
classification; the executor (executor.py) is the single path a call
takes - schema + path policy first, then either direct execution
(read_only), a 60-second app-side confirmation (side_effect_confirm)
or a visible, audited refusal (blocked). Every transition lands in
the audit log (audit.py). The entry schema contract lives in
contracts/tool_registry_entry.schema.json and is contract-tested
from both sides.
"""
