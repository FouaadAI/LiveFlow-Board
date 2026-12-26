#!/usr/bin/env python3
"""Wrapper to launch the mcp-printable MCP server (ships as top-level `server` module).

Requires the .venv-printable venv (mcp<2, since mcp 2.x removed FastMCP).
"""

import server

server.main()
