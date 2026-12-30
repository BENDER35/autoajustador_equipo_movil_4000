#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Autoajustador de Equipo / System Auto-Tuner / Autoaxustador d'Equipu
Detects hardware changes (RAM, disk, CPU) and applies safe performance adjustments.
Also cleans temporary files.
Cross-platform: Linux, Windows, macOS, *BSD.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import getpass
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

APP_NAME = "autoajustador"
VERSION = "1.0.0"


def _is_windows() -> bool:
    return platform.system().lower() == "windows"


def _is_linux() -> bool:
    return platform.system().lower() == "linux"


def _is_macos() -> bool:
    return platform.system().lower() == "darwin"


def _is_bsd() -> bool:
    return "bsd" in platform.system().lower()


def _home() -> Path:
    return Path.home()


def config_dir() -> Path:
    if _is_windows():
        base = os.environ.get("APPDATA") or str(_home() / "AppData" / "Roaming")
        return Path(base) / APP_NAME
    if _is_macos():
        return _home() / "Library" / "Application Support" / APP_NAME
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else (_home() / ".config")
    return base / APP_NAME


def state_path() -> Path:
    return config_dir() / "state.json"


def log_path() -> Path:
    return config_dir() / "autoajustador.log"


def ensure_config() -> None:
    config_dir().mkdir(parents=True, exist_ok=True)


def log(msg: str) -> None:
    ensure_config()
    ts = _dt.datetime.now().isoformat(timespec="seconds")
    line = f"[{ts}] {msg}"
    print(line)
    try:
        with log_path().open("a", encoding="utf-8") as f:
            f.write(line + "\n")
    except Exception:
        pass


def run_cmd(cmd: List[str], timeout: int = 10) -> Tuple[int, str]:
    try:
        p = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            shell=False,
        )
        return p.returncode, (p.stdout or "").strip()
    except Exception as e:
        return 1, str(e)


def _read_file(path: str) -> str:
    try:
        return Path(path).read_text(encoding="utf-8", errors="ignore")
    except Exception:
        return ""


def detect_ram_bytes() -> int:
    # Linux /proc/meminfo
    meminfo = _read_file("/proc/meminfo")
    m = re.search(r"MemTotal:\s+(\d+)\s+kB", meminfo)
    if m:
        return int(m.group(1)) * 1024
    # Windows
    if _is_windows():
        code, out = run_cmd(["powershell", "-NoProfile", "-Command",
                             "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"])
        if code == 0:
            digits = re.sub(r"\D", "", out)
            if digits:
                return int(digits)
        code, out = run_cmd(["wmic", "ComputerSystem", "get", "TotalPhysicalMemory", "/value"])
        m = re.search(r"TotalPhysicalMemory=(\d+)", out)
        if m:
            return int(m.group(1))
    # macOS
    if _is_macos():
        code, out = run_cmd(["sysctl", "-n", "hw.memsize"])
        if code == 0 and out.strip().isdigit():
            return int(out.strip())
    # BSD
    for key in ("hw.physmem64", "hw.physmem", "hw.realmem"):
        code, out = run_cmd(["sysctl", "-n", key])
        if code == 0 and out.strip().isdigit():
            return int(out.strip())
    # Python fallback
    try:
        import struct
        # not reliable, but last resort
        return os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE")
    except Exception:
        return 0


def bytes_to_gib(b: int) -> float:
    return round(b / (1024 ** 3), 2) if b > 0 else 0.0


def detect_cpu() -> Dict[str, Any]:
    info: Dict[str, Any] = {
        "model": platform.processor() or "unknown",
        "logical_cores": os.cpu_count() or 0,
        "architecture": platform.machine() or "unknown",
    }
    if _is_linux():
        cpuinfo = _read_file("/proc/cpuinfo")
        m = re.search(r"model name\s*:\s*(.+)", cpuinfo)
        if m:
            info["model"] = m.group(1).strip()
    elif _is_windows():
        code, out = run_cmd(["powershell", "-NoProfile", "-Command",
                             "(Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)"])
        if code == 0 and out.strip():
            info["model"] = out.strip()
    elif _is_macos():
        code, out = run_cmd(["sysctl", "-n", "machdep.cpu.brand_string"])
        if code == 0 and out.strip():
            info["model"] = out.strip()
    return info


def detect_disks() -> List[Dict[str, Any]]:
    disks: List[Dict[str, Any]] = []
    if _is_linux():
        # lsblk
        code, out = run_cmd(["lsblk", "-d", "-b", "-J", "-o", "NAME,SIZE,ROTA,TYPE,MODEL"])
        if code == 0 and out:
            try:
                data = json.loads(out)
                for dev in data.get("blockdevices", []):
                    if dev.get("type") != "disk":
                        continue
                    rota = dev.get("rota")
                    # rota can be bool, "1"/"0", 1/0
                    if isinstance(rota, bool):
                        is_ssd = not rota
                    elif isinstance(rota, (int, float)):
                        is_ssd = int(rota) == 0
                    elif isinstance(rota, str) and rota.strip() != "":
                        is_ssd = rota.strip() in ("0", "false", "False")
                    else:
                        is_ssd = None
                    size = int(dev.get("size") or 0)
                    disks.append({
                        "name": dev.get("name"),
                        "model": (dev.get("model") or "").strip(),
                        "size_bytes": size,
                        "size_gib": bytes_to_gib(size),
                        "rota": rota,
                        "type": "ssd" if is_ssd is True else ("hdd" if is_ssd is False else "unknown"),
                    })
                return disks
            except Exception:
                pass
        # fallback /sys/block
        sys_block = Path("/sys/block")
        if sys_block.exists():
            for d in sorted(sys_block.iterdir()):
                name = d.name
                if name.startswith(("loop", "ram", "fd", "sr", "zram")):
                    continue
                size_s = _read_file(str(d / "size")).strip()
                rota_s = _read_file(str(d / "queue" / "rotational")).strip()
                model = _read_file(str(d / "device" / "model")).strip()
                try:
                    sectors = int(size_s)
                    size = sectors * 512
                except Exception:
                    size = 0
                if rota_s == "0":
                    dtype = "ssd"
                elif rota_s == "1":
                    dtype = "hdd"
                else:
                    dtype = "unknown"
                disks.append({
                    "name": name,
                    "model": model,
                    "size_bytes": size,
                    "size_gib": bytes_to_gib(size),
                    "rota": rota_s,
                    "type": dtype,
                })
    elif _is_windows():
        code, out = run_cmd(["powershell", "-NoProfile", "-Command",
                             "Get-PhysicalDisk | Select-Object FriendlyName,Size,MediaType,BusType | ConvertTo-Json -Compress"])
        if code == 0 and out.strip():
            try:
                data = json.loads(out)
                if isinstance(data, dict):
                    data = [data]
                for d in data:
                    size = int(d.get("Size") or 0)
                    media = str(d.get("MediaType") or "unknown").lower()
                    if "ssd" in media or "solid" in media:
                        dtype = "ssd"
                    elif "hdd" in media or "hard" in media:
                        dtype = "hdd"
                    else:
                        dtype = "unknown"
                    disks.append({
                        "name": d.get("FriendlyName"),
                        "model": d.get("FriendlyName"),
                        "size_bytes": size,
                        "size_gib": bytes_to_gib(size),
                        "rota": None,
                        "type": dtype,
                    })
                if disks:
                    return disks
            except Exception:
                pass
        # fallback wmic
        code, out = run_cmd(["wmic", "diskdrive", "get", "Model,Size,MediaType", "/format:csv"])
        for line in out.splitlines():
            line = line.strip()
            if not line or line.lower().startswith("node,"):
                continue
            parts = line.split(",")
            if len(parts) >= 4:
                # Node,MediaType,Model,Size
                media = parts[1].strip().lower()
                model = parts[2].strip()
                try:
                    size = int(parts[3].strip())
                except Exception:
                    size = 0
                dtype = "ssd" if "ssd" in media or "solid" in media else ("hdd" if "fixed" in media or "hard" in media else "unknown")
                disks.append({"name": model, "model": model, "size_bytes": size, "size_gib": bytes_to_gib(size), "rota": None, "type": dtype})
    elif _is_macos():
        code, out = run_cmd(["diskutil", "info", "-all"])
        # Simple parse: look for Device / Media Name and Solid State and Disk Size
        blocks = out.split("**********")
        for b in blocks:
            if "Device Location:" not in b and "Device Node:" not in b:
                continue
            name_m = re.search(r"Device Node:\s*(.+)", b)
            size_m = re.search(r"Disk Size:\s*.*\((\d+)\s+Bytes\)", b)
            ssd_m = re.search(r"Solid State:\s*(Yes|No)", b, re.IGNORECASE)
            model_m = re.search(r"Device / Media Name:\s*(.+)", b)
            if not size_m:
                continue
            size = int(size_m.group(1))
            if size < 1024 * 1024 * 1024:  # skip tiny
                continue
            dtype = "unknown"
            if ssd_m:
                dtype = "ssd" if ssd_m.group(1).lower() == "yes" else "hdd"
            disks.append({
                "name": (name_m.group(1).strip() if name_m else "disk"),
                "model": (model_m.group(1).strip() if model_m else ""),
                "size_bytes": size,
                "size_gib": bytes_to_gib(size),
                "rota": None,
                "type": dtype,
            })
    else:
        # BSD: try sysctl/geom
        code, out = run_cmd(["sysctl", "-n", "kern.disks"])
        if code == 0 and out:
            for name in out.split():
                disks.append({"name": name, "model": "", "size_bytes": 0, "size_gib": 0.0, "rota": None, "type": "unknown"})
    # dedupe by name
    seen = set()
    uniq = []
    for d in disks:
        n = d.get("name")
        if n in seen:
            continue
        seen.add(n)
        uniq.append(d)
    return uniq

def detect_os() -> Dict[str, Any]:
    return {
        "system": platform.system(),
        "release": platform.release(),
        "version": platform.version(),
        "machine": platform.machine(),
        "python": platform.python_version(),
    }


def gather_specs() -> Dict[str, Any]:
    ram = detect_ram_bytes()
    disks = detect_disks()
    cpu = detect_cpu()
    specs = {
        "timestamp": _dt.datetime.now().isoformat(timespec="seconds"),
        "hostname": platform.node(),
        "os": detect_os(),
        "cpu": cpu,
        "ram_bytes": ram,
        "ram_gib": bytes_to_gib(ram),
        "disks": disks,
        "disk_signature": [
            {
                "name": d.get("name"),
                "size_bytes": d.get("size_bytes"),
                "type": d.get("type"),
                "model": d.get("model"),
            }
            for d in disks
        ],
    }
    return specs


def load_state() -> Optional[Dict[str, Any]]:
    p = state_path()
    if not p.exists():
        return None
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except Exception as e:
        log(f"Warning: could not read state: {e}")
        return None


def save_state(specs: Dict[str, Any]) -> None:
    ensure_config()
    state_path().write_text(json.dumps(specs, indent=2, ensure_ascii=False), encoding="utf-8")
    log(f"State saved to {state_path()}")


def compare_specs(old: Dict[str, Any], new: Dict[str, Any]) -> Dict[str, Any]:
    changes: Dict[str, Any] = {"ram_changed": False, "disk_changed": False, "cpu_changed": False, "details": []}
    old_ram = int(old.get("ram_bytes") or 0)
    new_ram = int(new.get("ram_bytes") or 0)
    if old_ram != new_ram:
        changes["ram_changed"] = True
        changes["details"].append(f"RAM: {bytes_to_gib(old_ram)} GiB -> {bytes_to_gib(new_ram)} GiB")
    old_disks = old.get("disk_signature") or []
    new_disks = new.get("disk_signature") or []
    if old_disks != new_disks:
        changes["disk_changed"] = True
        changes["details"].append(f"Disks changed: {old_disks} -> {new_disks}")
    old_cpu = (old.get("cpu") or {}).get("logical_cores")
    new_cpu = (new.get("cpu") or {}).get("logical_cores")
    if old_cpu != new_cpu:
        changes["cpu_changed"] = True
        changes["details"].append(f"CPU cores: {old_cpu} -> {new_cpu}")
    changes["any"] = changes["ram_changed"] or changes["disk_changed"] or changes["cpu_changed"]
    return changes


def human_bytes(n: int) -> str:
    units = ["B", "KiB", "MiB", "GiB", "TiB"]
    f = float(n)
    for u in units:
        if f < 1024 or u == units[-1]:
            return f"{f:.2f} {u}"
        f /= 1024
    return f"{n} B"


def _safe_rmtree(path: Path, dry_run: bool = False) -> int:
    """Remove files inside path, not the path itself. Returns bytes freed (approx)."""
    freed = 0
    if not path.exists():
        return 0
    try:
        for child in path.iterdir():
            try:
                if child.is_symlink() or child.is_file():
                    size = child.stat().st_size
                    if not dry_run:
                        child.unlink(missing_ok=True)
                    freed += size
                elif child.is_dir():
                    size = _dir_size(child)
                    if not dry_run:
                        shutil.rmtree(child, ignore_errors=True)
                    freed += size
            except Exception:
                continue
    except Exception:
        pass
    return freed


def _dir_size(path: Path) -> int:
    total = 0
    try:
        for p in path.rglob("*"):
            try:
                if p.is_file():
                    total += p.stat().st_size
            except Exception:
                pass
    except Exception:
        pass
    return total


def clean_temp_files(dry_run: bool = False) -> Dict[str, Any]:
    """Clean temporary files safely. Returns report."""
    targets: List[Path] = []
    home = _home()
    # Generic
    tmp = Path(tempfile.gettempdir())
    targets.append(tmp)
    if _is_windows():
        local = os.environ.get("LOCALAPPDATA")
        if local:
            targets.append(Path(local) / "Temp")
        targets.append(Path(os.environ.get("WINDIR", "C:/Windows")) / "Temp")
        targets.append(home / "AppData" / "Local" / "Temp")
        targets.append(home / "AppData" / "Local" / "Microsoft" / "Windows" / "INetCache")
        targets.append(home / "AppData" / "Local" / "CrashDumps")
    else:
        targets.append(Path("/tmp"))
        targets.append(Path("/var/tmp"))
        targets.append(home / ".cache")
        targets.append(home / ".cache" / "thumbnails")
        # browser caches are under ~/.cache; avoid deleting user data
    # dedupe
    seen = set()
    uniq = []
    for t in targets:
        try:
            rt = str(t.resolve())
        except Exception:
            rt = str(t)
        if rt in seen:
            continue
        seen.add(rt)
        uniq.append(t)

    total_freed = 0
    cleaned = []
    for t in uniq:
        # Safety: don't clean root or home itself
        try:
            rt = t.resolve()
        except Exception:
            rt = t
        if str(rt) in ("/", str(home.resolve())):
            continue
        # For /tmp and /var/tmp only clean current user's files when not root
        if str(rt) in ("/tmp", "/var/tmp") and os.name != "nt" and hasattr(os, "getuid") and os.getuid() != 0:
            freed = _clean_tmp_user_only(rt, dry_run=dry_run)
        else:
            freed = _safe_rmtree(rt, dry_run=dry_run)
        if freed > 0:
            cleaned.append({"path": str(rt), "freed_bytes": freed, "freed_human": human_bytes(freed)})
            total_freed += freed
    # Also clean thumbnail cache carefully
    report = {
        "dry_run": dry_run,
        "total_freed_bytes": total_freed,
        "total_freed_human": human_bytes(total_freed),
        "targets": cleaned,
    }
    log(f"Temp cleanup ({'dry-run' if dry_run else 'real'}): freed {human_bytes(total_freed)} across {len(cleaned)} locations")
    return report


def _clean_tmp_user_only(path: Path, dry_run: bool = False) -> int:
    freed = 0
    uid = None
    try:
        uid = os.getuid()
    except Exception:
        return _safe_rmtree(path, dry_run=dry_run)
    try:
        for child in path.iterdir():
            try:
                st = child.stat()
                if hasattr(st, "st_uid") and st.st_uid != uid:
                    continue
                # skip sockets/pipes that may be in use by other user sessions? only ours
                if child.is_symlink() or child.is_file():
                    size = st.st_size
                    if not dry_run:
                        child.unlink(missing_ok=True)
                    freed += size
                elif child.is_dir():
                    size = _dir_size(child)
                    if not dry_run:
                        shutil.rmtree(child, ignore_errors=True)
                    freed += size
            except Exception:
                continue
    except Exception:
        pass
    return freed

def compute_profile(specs: Dict[str, Any], old: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    ram_gib = float(specs.get("ram_gib") or 0)
    disks = specs.get("disks") or []
    has_ssd = any(d.get("type") == "ssd" for d in disks)
    has_hdd = any(d.get("type") == "hdd" for d in disks)
    cores = int((specs.get("cpu") or {}).get("logical_cores") or 1)

    # Profile tiers
    if ram_gib < 4:
        tier = "low"
    elif ram_gib < 8:
        tier = "medium"
    else:
        tier = "high"

    profile: Dict[str, Any] = {
        "tier": tier,
        "ram_gib": ram_gib,
        "cores": cores,
        "has_ssd": has_ssd,
        "has_hdd": has_hdd,
        "recommendations": [],
        "linux": {},
        "windows": {},
        "macos": {},
    }

    # General recommendations
    if tier == "low":
        profile["recommendations"] += [
            "Minimize startup applications and background services.",
            "Use a lightweight desktop/browser; keep few tabs open.",
            "Prefer zram/zswap (Linux) or a modest pagefile (Windows).",
            "Clean temporary files regularly.",
        ]
        profile["linux"]["swappiness"] = 10
        profile["linux"]["vfs_cache_pressure"] = 50
        profile["windows"]["power_plan"] = "Balanced"
        profile["windows"]["visual_effects"] = "Adjust for best performance"
    elif tier == "medium":
        profile["recommendations"] += [
            "Keep startup apps moderate; clean temps periodically.",
            "Balance performance and responsiveness.",
        ]
        profile["linux"]["swappiness"] = 20
        profile["linux"]["vfs_cache_pressure"] = 50
        profile["windows"]["power_plan"] = "Balanced"
        profile["windows"]["visual_effects"] = "Let Windows choose"
    else:
        profile["recommendations"] += [
            "System has ample RAM; prioritize responsiveness.",
            "Keep temps clean and avoid unnecessary startup bloat.",
        ]
        profile["linux"]["swappiness"] = 10
        profile["linux"]["vfs_cache_pressure"] = 50
        profile["windows"]["power_plan"] = "High performance"
        profile["windows"]["visual_effects"] = "Let Windows choose"

    # Disk-specific
    if has_ssd:
        profile["recommendations"].append("SSD detected: prefer NOATIME (if configured) and avoid unnecessary defrag; use TRIM/discard.")
        profile["linux"]["io_scheduler_hint"] = "mq-deadline or none (for NVMe) / keep defaults"
        profile["windows"]["defrag"] = "Skip defrag; TRIM/Optimize only"
    if has_hdd:
        profile["recommendations"].append("HDD detected: keep disk defragmentation scheduled (Windows) or use mq-deadline; reduce swap pressure.")
        if not has_ssd:
            profile["linux"]["swappiness"] = max(10, profile["linux"].get("swappiness", 10) - 5)
            profile["windows"]["defrag"] = "Schedule defragmentation"

    # Change-based suggestions
    if old:
        old_ram = float(old.get("ram_gib") or 0)
        if ram_gib > old_ram:
            profile["recommendations"].append(f"RAM increased ({old_ram} -> {ram_gib} GiB): you can lower swappiness/pagefile pressure and allow more cache.")
        elif ram_gib < old_ram:
            profile["recommendations"].append(f"RAM decreased ({old_ram} -> {ram_gib} GiB): reduce background load and increase swap/zram readiness.")
        old_disks = old.get("disk_signature") or []
        new_disks = specs.get("disk_signature") or []
        if old_disks != new_disks:
            profile["recommendations"].append("Disk configuration changed: verify mount options, TRIM/defrag schedule, and pagefile/swap placement.")

    return profile

def apply_linux_tuning(profile: Dict[str, Any], dry_run: bool = False) -> List[str]:
    actions = []
    if not _is_linux():
        return ["Not Linux; skipping Linux kernel tuning."]
    swappiness = profile.get("linux", {}).get("swappiness")
    vfs = profile.get("linux", {}).get("vfs_cache_pressure")
    if swappiness is None:
        return actions

    # Apply sysctl runtime if possible
    if hasattr(os, "geteuid") and os.geteuid() == 0:
        for key, val in [("vm.swappiness", swappiness), ("vm.vfs_cache_pressure", vfs)]:
            if val is None:
                continue
            if dry_run:
                actions.append(f"[dry-run] would set {key}={val}")
            else:
                code, out = run_cmd(["sysctl", "-w", f"{key}={val}"])
                actions.append(f"sysctl {key}={val}: {'ok' if code == 0 else out}")
        # persist in /etc/sysctl.d
        conf_path = Path("/etc/sysctl.d/99-autoajustador.conf")
        content = f"# Managed by autoajustador\nvm.swappiness={swappiness}\nvm.vfs_cache_pressure={vfs}\n"
        if dry_run:
            actions.append(f"[dry-run] would write {conf_path}")
        else:
            try:
                conf_path.write_text(content, encoding="utf-8")
                actions.append(f"Wrote {conf_path}")
            except Exception as e:
                actions.append(f"Could not write {conf_path}: {e}")
    else:
        actions.append("Not running as root; skipping kernel sysctl changes (showing recommendations only).")
        actions.append(f"Recommended: vm.swappiness={swappiness}, vm.vfs_cache_pressure={vfs}")
        actions.append("To apply: sudo python3 autoajustador.py --apply")
    # SSD trim hint
    if profile.get("has_ssd"):
        actions.append("SSD present: ensure periodic TRIM is enabled (e.g., systemctl enable --now fstrim.timer) if appropriate.")
    return actions


def apply_windows_tuning(profile: Dict[str, Any], dry_run: bool = False) -> List[str]:
    actions = []
    if not _is_windows():
        return ["Not Windows; skipping Windows tuning."]
    is_admin = False
    try:
        import ctypes  # type: ignore
        is_admin = bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        is_admin = False

    power = profile.get("windows", {}).get("power_plan", "Balanced")
    visuals = profile.get("windows", {}).get("visual_effects")
    plan_guid = None
    if "high" in power.lower():
        plan_guid = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
    elif "balanced" in power.lower():
        plan_guid = "381b4222-f694-41f0-9685-ff5bb260df2e"

    if plan_guid:
        cmd = ["powercfg", "/S", plan_guid]
        if not is_admin:
            actions.append("Not running as Administrator; cannot change power plan automatically.")
            actions.append(f"Recommended power plan: {power} (powercfg /S {plan_guid})")
        elif dry_run:
            actions.append(f"[dry-run] would run: {' '.join(cmd)}")
        else:
            code, out = run_cmd(cmd)
            actions.append(f"Power plan set to {power}: {'ok' if code == 0 else out}")

    # Visual effects: set via registry (UserPreferenceMask) is complex; provide safe recommendation
    if visuals:
        actions.append(f"Visual effects recommendation: {visuals} (apply via System Properties > Performance Options).")

    # Temp cleanup recommendation on Windows
    actions.append("Use built-in Storage Sense or run this tool's --clean to remove temp files.")
    return actions


def apply_macos_tuning(profile: Dict[str, Any], dry_run: bool = False) -> List[str]:
    actions = []
    if not _is_macos():
        return ["Not macOS; skipping macOS tuning."]
    # macOS tuning is limited without sudo; provide safe actions
    actions.append("macOS: no low-risk automatic kernel tuning applied.")
    actions.append("Recommendations: disable unnecessary login items, keep free disk space, and use built-in storage optimization.")
    if profile.get("has_ssd"):
        actions.append("SSD detected: TRIM is managed by macOS automatically for Apple SSDs; third-party may need 'trimforce' (manual/admin decision).")
    return actions


def apply_tuning(profile: Dict[str, Any], dry_run: bool = False) -> List[str]:
    actions: List[str] = []
    actions.extend(apply_linux_tuning(profile, dry_run=dry_run))
    actions.extend(apply_windows_tuning(profile, dry_run=dry_run))
    actions.extend(apply_macos_tuning(profile, dry_run=dry_run))
    if _is_bsd():
        actions.append("BSD: automatic tuning not applied; review sysctl and rc.conf manually.")
        actions.append(f"Suggested: vm.swappiness equivalent not used on BSD; consider tuning vm.vfs_cache_pressure-like knobs not applicable; use tmpfs/zswap alternatives as appropriate.")
    return actions

def format_report(specs: Dict[str, Any], old: Optional[Dict[str, Any]], changes: Optional[Dict[str, Any]], profile: Dict[str, Any], actions: List[str], cleanup: Optional[Dict[str, Any]]) -> str:
    lines = []
    lines.append(f"{APP_NAME} v{VERSION}")
    lines.append(f"Host: {specs.get('hostname')}")
    osinfo = specs.get('os', {})
    lines.append(f"OS: {osinfo.get('system')} {osinfo.get('release')} ({osinfo.get('machine')})")
    cpu = specs.get('cpu', {})
    lines.append(f"CPU: {cpu.get('model')} ({cpu.get('logical_cores')} cores)")
    lines.append(f"RAM: {specs.get('ram_gib')} GiB")
    lines.append("Disks:")
    for d in specs.get('disks') or []:
        lines.append(f"  - {d.get('name')}: {d.get('size_gib')} GiB, type={d.get('type')}, model={d.get('model')}")
    if not specs.get('disks'):
        lines.append("  - (none detected)")
    lines.append("")
    if old is None:
        lines.append("Previous state: none (first run). Baseline saved.")
    else:
        lines.append("Changes since last run:")
        if changes and changes.get('any'):
            for d in changes.get('details', []):
                lines.append(f"  - {d}")
        else:
            lines.append("  - No hardware changes detected.")
    lines.append("")
    lines.append(f"Profile tier: {profile.get('tier')}")
    lines.append("Recommendations:")
    for r in profile.get('recommendations', []):
        lines.append(f"  - {r}")
    lines.append("")
    lines.append("Actions:")
    for a in actions:
        lines.append(f"  - {a}")
    if cleanup:
        lines.append("")
        lines.append(f"Temp cleanup: freed {cleanup.get('total_freed_human')} (dry_run={cleanup.get('dry_run')})")
        for t in cleanup.get('targets', [])[:20]:
            lines.append(f"  - {t.get('path')}: {t.get('freed_human')}")
    return "\n".join(lines)


def run_auto(apply: bool = False, clean: bool = True, dry_run: bool = False) -> str:
    ensure_config()
    specs = gather_specs()
    old = load_state()
    changes = compare_specs(old, specs) if old else None
    profile = compute_profile(specs, old)
    actions: List[str] = []

    if old is None:
        actions.append("Baseline created. Future runs will detect RAM/disk/CPU changes.")
    elif changes and changes.get("any"):
        actions.append("Hardware change detected; applying/updating recommendations.")
    else:
        actions.append("No hardware change detected; verifying recommendations.")

    # Always compute recommendations; apply only when requested or when changes detected and apply flag is true
    # We apply tuning when --apply is passed. If changes detected, we still only apply if --apply or if running as admin/root? 
    # Safer: apply only with --apply. But the user asked "haga los ajustes..." so default behavior in CLI will be to apply safe adjustments when possible.
    # We'll apply when apply=True.
    if apply:
        actions.extend(apply_tuning(profile, dry_run=dry_run))
    else:
        actions.append("Tuning not applied (run with --apply to apply safe system tuning).")

    cleanup_report = None
    if clean:
        cleanup_report = clean_temp_files(dry_run=dry_run)

    save_state(specs)
    report = format_report(specs, old, changes, profile, actions, cleanup_report)
    # also save report
    try:
        (config_dir() / "last_report.txt").write_text(report, encoding="utf-8")
    except Exception:
        pass
    return report


def run_gui() -> int:
    try:
        import tkinter as tk
        from tkinter import ttk, messagebox, scrolledtext
    except Exception as e:
        print(f"GUI not available (tkinter missing): {e}")
        print("Falling back to CLI output:\n")
        print(run_auto(apply=False, clean=False, dry_run=False))
        return 1

    root = tk.Tk()
    root.title(f"{APP_NAME} v{VERSION}")
    root.geometry("900x700")

    frm = ttk.Frame(root, padding=10)
    frm.pack(fill="both", expand=True)

    opts = ttk.Frame(frm)
    opts.pack(fill="x")
    apply_var = tk.BooleanVar(value=False)
    clean_var = tk.BooleanVar(value=True)
    dry_var = tk.BooleanVar(value=False)
    ttk.Checkbutton(opts, text="Apply system tuning (requires admin/root)", variable=apply_var).pack(side="left", padx=5)
    ttk.Checkbutton(opts, text="Clean temp files", variable=clean_var).pack(side="left", padx=5)
    ttk.Checkbutton(opts, text="Dry run", variable=dry_var).pack(side="left", padx=5)

    txt = scrolledtext.ScrolledText(frm, wrap="word", font=("Consolas", 10) if _is_windows() else ("Monospace", 10))
    txt.pack(fill="both", expand=True, pady=10)

    def set_text(s: str) -> None:
        txt.delete("1.0", "end")
        txt.insert("1.0", s)

    def on_run():
        try:
            set_text("Running... please wait.")
            root.update_idletasks()
            report = run_auto(apply=apply_var.get(), clean=clean_var.get(), dry_run=dry_var.get())
            set_text(report)
        except Exception as e:
            messagebox.showerror("Error", str(e))
            set_text(f"Error: {e}")

    def on_show_state():
        p = state_path()
        if not p.exists():
            messagebox.showinfo("State", "No state file yet.")
            return
        set_text(p.read_text(encoding="utf-8", errors="ignore"))

    def on_clean_only():
        try:
            rep = clean_temp_files(dry_run=dry_var.get())
            set_text(json.dumps(rep, indent=2, ensure_ascii=False))
        except Exception as e:
            messagebox.showerror("Error", str(e))

    btns = ttk.Frame(frm)
    btns.pack(fill="x")
    ttk.Button(btns, text="Detect & Adjust", command=on_run).pack(side="left", padx=5)
    ttk.Button(btns, text="Clean temp only", command=on_clean_only).pack(side="left", padx=5)
    ttk.Button(btns, text="Show saved state", command=on_show_state).pack(side="left", padx=5)
    ttk.Button(btns, text="Quit", command=root.destroy).pack(side="right", padx=5)

    # initial run
    set_text("Ready. Click 'Detect & Adjust' to scan hardware and generate recommendations.\n" +
             f"Config: {config_dir()}\n")
    root.mainloop()
    return 0


def parse_args(argv: List[str]) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Autoajustador de Equipo - detects hardware changes and applies safe performance adjustments.")
    p.add_argument("--apply", action="store_true", help="Apply safe system tuning (may require admin/root).")
    p.add_argument("--no-clean", action="store_true", help="Do not clean temporary files.")
    p.add_argument("--clean-only", action="store_true", help="Only clean temporary files.")
    p.add_argument("--dry-run", action="store_true", help="Show what would be done without making changes.")
    p.add_argument("--gui", action="store_true", help="Launch GUI (tkinter).")
    p.add_argument("--show-state", action="store_true", help="Show saved state and exit.")
    p.add_argument("--version", action="store_true", help="Show version.")
    return p.parse_args(argv)


def main(argv: List[str]) -> int:
    args = parse_args(argv)
    if args.version:
        print(VERSION)
        return 0
    if args.show_state:
        p = state_path()
        if p.exists():
            print(p.read_text(encoding="utf-8", errors="ignore"))
        else:
            print("No state file found.")
        return 0
    if args.gui:
        return run_gui()
    if args.clean_only:
        rep = clean_temp_files(dry_run=args.dry_run)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0
    report = run_auto(apply=args.apply, clean=not args.no_clean, dry_run=args.dry_run)
    print(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
