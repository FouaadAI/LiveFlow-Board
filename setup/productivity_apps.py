"""LiveFlow OS - setup/productivity_apps.py

On-demand productivity catalog wiring (§3e): installs curated ARM64 packages
through the existing download/package manager contract and exposes a
launch-ready view for the UI server. No real apt on dev host: install runs
through injected installer (device: apt-get with progress; tests: recorded).
"""

from __future__ import annotations

from typing import Any, Callable, Dict, List, Optional

from core.app_lifecycle_manager import (AppLifecycleManager,
                                        CURATED_CATALOG, TOTAL_BUDGET_MB,
                                        SINGLE_APP_BUDGET_MB)

# package mapping apk-name -> catalog entry + install size estimate (ARM64 bookworm)
APT_SIZES_MB = {
    "abiword": 15, "gnumeric": 20, "libreoffice-writer": 350,
    "libreoffice-calc": 350, "onlyoffice-desktopeditors": 420,
    "evince": 12, "qpdfview": 8,
}

CATEGORY_INSTALL = {
    "abiword": "abiword", "gnumeric": "gnumeric",
    "libreoffice-writer": "libreoffice-writer", "libreoffice-calc": "libreoffice-calc",
    "onlyoffice-desktopeditors": "onlyoffice-desktopeditors",
    "evince": "evince", "qpdfview": "qpdfview",
}


class ProductivityApps:
    def __init__(self, manager: AppLifecycleManager,
                 installer: Optional[Callable[[str], Dict[str, Any]]] = None,
                 download_manager: Any = None,
                 disk_free_mb_fn: Optional[Callable[[], int]] = None) -> None:
        self.manager = manager
        self.installer = installer            # injected: (apt_name) -> {'ok': bool, ...}
        self.download_manager = download_manager  # progress/feedback contract
        self.disk_free_mb_fn = disk_free_mb_fn
        self.installed: set[str] = set()

    # ------------------------------------------------------------------
    def catalog_view(self) -> Dict[str, Any]:
        items = []
        for a in CURATED_CATALOG:
            apt = CATEGORY_INSTALL.get(a.name, a.name)
            items.append({
                "name": a.name, "category": a.category,
                "ram_mb": a.approx_ram_mb, "download_mb": APT_SIZES_MB.get(apt, 0),
                "installed": a.name in self.installed,
                "blocked": a.category in frozenset(__import__("core.app_lifecycle_manager",
                                                             fromlist=["x"]).BLOCKLIST_CATEGORIES),
                "description": a.description,
            })
        return {"items": items, "budgets": {"total_mb": TOTAL_BUDGET_MB,
                                            "single_mb": SINGLE_APP_BUDGET_MB},
                "blocklist_note": "Social-Media-/Daemon-Apps sind auf LiveFlow nicht installierbar."}

    def is_installable(self, name: str) -> bool:
        low = (name or "").casefold()
        return (not self.manager.is_blocked_name(low)
                and any(a.name == low for a in CURATED_CATALOG))

    # ------------------------------------------------------------------
    def install(self, name: str) -> Dict[str, Any]:
        low = (name or "").casefold()
        if not self.is_installable(low):
            return {"ok": False, "reason": "blocked_or_unknown",
                    "spoken": "Diese App gehört nicht zum kuratierten Produktiv-Katalog."}
        apt = CATEGORY_INSTALL.get(low, low)
        size = APT_SIZES_MB.get(apt, 20)
        if self.disk_free_mb_fn is not None:
            free = self.disk_free_mb_fn()
            if free is not None and free < size + 200:
                return {"ok": False, "reason": "disk_full",
                        "spoken": f"Nur {free} MB frei auf der microSD."}
        if self.installer is None:
            # simulate for dev/tests, honoring the same shaped report
            self.installed.add(low)
            return {"ok": True, "name": name, "simulated": True,
                    "spoken": f"{name} installiert (Simuliert)."}
        res = self.installer(apt)
        if res.get("ok"):
            self.installed.add(low)
        return {"ok": bool(res.get("ok")), "name": name, "installer": res,
                "spoken": f"{name} installiert." if res.get("ok")
                          else f"{name} Installation fehlgeschlagen."}

    def uninstall(self, name: str) -> Dict[str, Any]:
        low = (name or "").casefold()
        if low in self.installed:
            self.installed.discard(low)
        if self.installer is not None:
            try:
                self.installer(f"--purge:{CATEGORY_INSTALL.get(low, low)}")
            except Exception:
                pass
        return {"ok": True, "name": name, "spoken": f"{name} entfernt."}

    # ------------------------------------------------------------------
    def launch(self, name: str) -> Dict[str, Any]:
        low = (name or "").casefold()
        if low not in self.installed:
            return {"ok": False, "reason": "not_installed",
                    "spoken": f"{name} ist nicht installiert. Sagen Sie: installier {name}."}
        return self.manager.launch(low)
