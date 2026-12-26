#!/usr/bin/env python3
"""Simple MCP server for Python code execution in this repo.

Uses the callback-style low-level server API of the `mcp` package (v2),
which is what ships in the local Anaconda environment (mcp 2.3.0).
"""

import asyncio
import subprocess
import sys
from pathlib import Path

import mcp.server.stdio
from mcp import types
from mcp.server.lowlevel import Server

# Determine repo root (this file is in .github/scripts/)
REPO_ROOT = Path(__file__).resolve().parent.parent.parent

server = Server("mark-xxxix-python-runner")


async def _run_subprocess(cmd: list[str], cwd: str, timeout: int) -> str:
    try:
        proc = await asyncio.wait_for(
            asyncio.to_thread(
                subprocess.run,
                cmd,
                capture_output=True,
                text=True,
                cwd=cwd,
                stdin=subprocess.DEVNULL,
                timeout=timeout,
            ),
            timeout=timeout + 5,
        )
        return f"[EXIT CODE: {proc.returncode}]\n\n[STDOUT]\n{proc.stdout}\n\n[STDERR]\n{proc.stderr}"
    except subprocess.TimeoutExpired:
        return f"[TIMEOUT after {timeout}s]"
    except Exception as e:
        return f"[ERROR] {e}"


async def _call_tool(ctx, params: types.CallToolRequestParams) -> types.CallToolResult:
    name = params.name
    args = params.arguments or {}

    def result(text: str) -> types.CallToolResult:
        return types.CallToolResult(
            content=[types.TextContent(type="text", text=text)],
            isError=text.startswith("[ERROR]") or text.startswith("[TIMEOUT") or text.startswith("Unknown tool"),
        )

    if name == "run_python":
        code = str(args.get("code", ""))
        cwd = str(args.get("cwd", str(REPO_ROOT)))
        timeout = int(args.get("timeout", 60))
        return result(await _run_subprocess([sys.executable, "-c", code], cwd, timeout))

    if name == "run_script":
        path = str(args.get("path", ""))
        extra = list(args.get("args") or [])
        cwd = str(args.get("cwd", str(REPO_ROOT)))
        timeout = int(args.get("timeout", 120))
        target = Path(path)
        if not target.is_absolute():
            target = Path(cwd) / path
        if not target.exists():
            return result(f"[ERROR] Script not found: {target}")
        return result(await _run_subprocess([sys.executable, str(target), *extra], cwd, timeout))

    return result(f"Unknown tool: {name}")


async def _list_tools(ctx, params) -> types.ListToolsResult:
    return types.ListToolsResult(
        tools=[
            types.Tool(
                name="run_python",
                description="Execute Python code in the repository context. Returns stdout/stderr. Use for running scripts, tools, or quick calculations.",
                inputSchema={
                    "type": "object",
                    "properties": {
                        "code": {
                            "type": "string",
                            "description": "Python code to execute. Can be a single expression or multi-line script.",
                        },
                        "cwd": {
                            "type": "string",
                            "description": f"Working directory for execution. Defaults to repo root: {REPO_ROOT}",
                        },
                        "timeout": {
                            "type": "integer",
                            "description": "Timeout in seconds. Default: 60",
                            "default": 60,
                        },
                    },
                    "required": ["code"],
                },
            ),
            types.Tool(
                name="run_script",
                description="Run an existing Python script file within the repo.",
                inputSchema={
                    "type": "object",
                    "properties": {
                        "path": {
                            "type": "string",
                            "description": "Relative or absolute path to the Python script.",
                        },
                        "args": {
                            "type": "array",
                            "items": {"type": "string"},
                            "description": "Command-line arguments to pass to the script.",
                            "default": [],
                        },
                        "cwd": {
                            "type": "string",
                            "description": f"Working directory. Defaults to repo root: {REPO_ROOT}",
                        },
                        "timeout": {
                            "type": "integer",
                            "description": "Timeout in seconds. Default: 120",
                        },
                    },
                    "required": ["path"],
                },
            ),
        ]
    )


server = Server(
    "mark-xxxix-python-runner",
    on_list_tools=_list_tools,
    on_call_tool=_call_tool,
)


async def main():
    async with mcp.server.stdio.stdio_server() as (read_stream, write_stream):
        await server.run(
            read_stream,
            write_stream,
            server.create_initialization_options(),
        )


if __name__ == "__main__":
    asyncio.run(main())
