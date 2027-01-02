"""Window backend for the window tools (window_list / window_focus).

The real backend speaks Win32 through ctypes (the Mark-XXXIX
window_manager PATTERN - enumerate, read titles, foreground -
re-written from scratch; no code taken). It exists only on Windows;
everywhere else the factory returns an honest unavailable backend
and the tools report `tool_unavailable` instead of pretending.
Tests inject a fake backend with the same shape.
"""

from __future__ import annotations

import sys
from typing import Protocol


class WindowBackendUnavailable(Exception):
    """Raised by the unavailable backend on any use."""


class WindowBackend(Protocol):
    available: bool
    unavailable_reason: str | None

    def list_windows(self) -> list[dict]:
        """[{hwnd: int, title: str}] for visible, titled windows."""
        ...

    def focus_window(self, hwnd: int) -> bool:
        """Bring the window to the foreground; False = OS refused."""
        ...


class UnavailableWindowBackend:
    def __init__(self, reason: str):
        self.available = False
        self.unavailable_reason = reason

    def list_windows(self) -> list[dict]:
        raise WindowBackendUnavailable(self.unavailable_reason)

    def focus_window(self, hwnd: int) -> bool:
        raise WindowBackendUnavailable(self.unavailable_reason)


class Win32WindowBackend:
    """ctypes user32 backend. Only constructed on win32."""

    available = True
    unavailable_reason = None

    def __init__(self) -> None:
        import ctypes
        self._ctypes = ctypes
        self._user32 = ctypes.windll.user32  # type: ignore[attr-defined]

    def list_windows(self) -> list[dict]:
        ctypes = self._ctypes
        user32 = self._user32
        results: list[dict] = []

        callback_type = ctypes.WINFUNCTYPE(
            ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

        def _collect(hwnd: int, _lparam: int) -> bool:
            if not user32.IsWindowVisible(hwnd):
                return True
            length = user32.GetWindowTextLengthW(hwnd)
            if length <= 0:
                return True
            buffer = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buffer, length + 1)
            title = buffer.value.strip()
            if title:
                results.append({"hwnd": int(hwnd), "title": title})
            return True

        user32.EnumWindows(callback_type(_collect), 0)
        return results

    def focus_window(self, hwnd: int) -> bool:
        user32 = self._user32
        SW_RESTORE = 9  # noqa: N806 - Win32 constant name
        user32.ShowWindow(hwnd, SW_RESTORE)
        return bool(user32.SetForegroundWindow(hwnd))


def create_window_backend() -> WindowBackend:
    if sys.platform != "win32":
        return UnavailableWindowBackend(
            "window tools need the Win32 API; this daemon is not "
            "running on Windows"
        )
    try:
        return Win32WindowBackend()
    except Exception as error:  # ctypes/user32 missing or blocked
        return UnavailableWindowBackend(
            f"Win32 window API unavailable: {error}"
        )
