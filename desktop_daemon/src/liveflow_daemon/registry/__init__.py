"""Tool registry + policy gate (plan SS7.4). Phase 3 scope.

Phase 1 registers NO tools: /v1/status honestly reports an empty tool
capability list. The registry, executor, policy gate and audit log are
built in Phase 3; the entry schema contract already lives in
contracts/tool_registry_entry.schema.json and is contract-tested from
Phase 1 on so the shape cannot drift before the code arrives.
"""
