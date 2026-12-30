#!/usr/bin/env bash
# Autoajustador de Equipo (Linux) - CLI
# Detecta cambios de RAM/disco/CPU, aplica ajustes seguros y limpia temporales.
set -euo pipefail

APP_NAME="autoajustador"
VERSION="1.0.0"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/$APP_NAME"
STATE_FILE="$CONFIG_DIR/state.json"
LOG_FILE="$CONFIG_DIR/autoajustador.log"
REPORT_FILE="$CONFIG_DIR/last_report.txt"

mkdir -p "$CONFIG_DIR"

log() {
  local msg="$1"
  local ts
  ts="$(date -Iseconds)"
  echo "[$ts] $msg" | tee -a "$LOG_FILE" >/dev/null
  echo "$msg"
}

have() { command -v "$1" >/dev/null 2>&1; }

bytes_to_gib() {
  local b="${1:-0}"
  awk -v b="$b" 'BEGIN { printf "%.2f", b/1024/1024/1024 }'
}

human_bytes() {
  local b="${1:-0}"
  awk -v b="$b" 'BEGIN {
    split("B KiB MiB GiB TiB", u);
    i=1; v=b;
    while (v>=1024 && i<5) { v/=1024; i++ }
    printf "%.2f %s", v, u[i]
  }'
}

detect_ram_bytes() {
  local kb
  kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  echo $((kb * 1024))
}

detect_cpu_model() {
  if [[ -r /proc/cpuinfo ]]; then
    awk -F: '/model name/ {gsub(/^[ \t]+/,"",$2); print $2; exit}' /proc/cpuinfo
  else
    uname -p
  fi
}

detect_cpu_cores() {
  getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || echo 1
}

detect_disks_json() {
  # emits lines: name|size_bytes|rota|model
  if have lsblk; then
    lsblk -d -b -n -o NAME,SIZE,ROTA,TYPE,MODEL 2>/dev/null | awk '$4=="disk" { 
      name=$1; size=$2; rota=$3; model=""; 
      for(i=5;i<=NF;i++){ model=model (i==5?"":" ") $i } 
      print name "|" size "|" rota "|" model 
    }'
    return
  fi
  for d in /sys/block/*; do
    local name
    name=$(basename "$d")
    [[ "$name" =~ ^(loop|ram|fd|sr|zram) ]] && continue
    local size sectors rota model
    sectors=$(cat "$d/size" 2>/dev/null || echo 0)
    size=$((sectors * 512))
    rota=$(cat "$d/queue/rotational" 2>/dev/null || echo "")
    model=$(cat "$d/device/model" 2>/dev/null || echo "")
    echo "$name|$size|$rota|$model"
  done
}

disk_signature() {
  detect_disks_json | awk -F'|' '{ printf "{\"name\":\"%s\",\"size_bytes\":%s,\"type\":\"%s\",\"model\":\"%s\"}\n", $1, ($2==""?0:$2), ($3=="0"?"ssd":($3=="1"?"hdd":"unknown")), $4 }' | jq -s '.' 2>/dev/null || \
  detect_disks_json | awk -F'|' 'BEGIN{print "["} { 
    gsub(/"/,"\\\"",$4);
    t = ($3=="0"?"ssd":($3=="1"?"hdd":"unknown"));
    printf "%s{\"name\":\"%s\",\"size_bytes\":%s,\"type\":\"%s\",\"model\":\"%s\"}", (NR>1?",":""), $1, ($2==""?0:$2), t, $4
  } END{print "]"}'
}

json_escape() {
  python3 - <<'PY' "$1"
import json,sys
print(json.dumps(sys.argv[1]))
PY
}

gather_specs() {
  local ram cpu_model cores host os_name os_ver arch ts disks
  ram=$(detect_ram_bytes)
  cpu_model=$(detect_cpu_model)
  cores=$(detect_cpu_cores)
  host=$(hostname 2>/dev/null || echo unknown)
  os_name=$(uname -s)
  os_ver=$(uname -r)
  arch=$(uname -m)
  ts=$(date -Iseconds)
  disks=$(disk_signature)

  cat <<JSON
{
  "timestamp": $(json_escape "$ts"),
  "hostname": $(json_escape "$host"),
  "os": {"system": $(json_escape "$os_name"), "release": $(json_escape "$os_ver"), "machine": $(json_escape "$arch")},
  "cpu": {"model": $(json_escape "$cpu_model"), "logical_cores": $cores, "architecture": $(json_escape "$arch")},
  "ram_bytes": $ram,
  "ram_gib": $(bytes_to_gib "$ram"),
  "disk_signature": $disks
}
JSON
}

load_old_state() {
  if [[ -f "$STATE_FILE" ]]; then
    cat "$STATE_FILE"
  else
    echo ""
  fi
}

compare_and_report() {
  local old="$1" new="$2"
  python3 - <<'PY' "$old" "$new"
import json,sys
old_s, new_s = sys.argv[1], sys.argv[2]
if not old_s.strip():
    print("NO_OLD")
    sys.exit(0)
old = json.loads(old_s)
new = json.loads(new_s)
changes = []
if int(old.get('ram_bytes',0)) != int(new.get('ram_bytes',0)):
    def gib(b): return round(int(b)/1024/1024/1024,2)
    changes.append(f"RAM: {gib(old.get('ram_bytes',0))} GiB -> {gib(new.get('ram_bytes',0))} GiB")
if old.get('disk_signature') != new.get('disk_signature'):
    changes.append("Disks changed")
oldc = (old.get('cpu') or {}).get('logical_cores')
newc = (new.get('cpu') or {}).get('logical_cores')
if oldc != newc:
    changes.append(f"CPU cores: {oldc} -> {newc}")
if changes:
    print("CHANGED")
    for c in changes: print(c)
else:
    print("NO_CHANGE")
PY
}

compute_profile() {
  local specs="$1"
  python3 - <<'PY' "$specs"
import json,sys
s=json.loads(sys.argv[1])
ram=float(s.get('ram_gib') or 0)
disks=s.get('disk_signature') or []
has_ssd=any(d.get('type')=='ssd' for d in disks)
has_hdd=any(d.get('type')=='hdd' for d in disks)
if ram < 4: tier='low'; swappiness=10
elif ram < 8: tier='medium'; swappiness=20
else: tier='high'; swappiness=10
if has_hdd and not has_ssd:
    swappiness=max(5, swappiness-5)
recs=[]
if tier=='low':
    recs+=['Minimize startup apps/services.','Use lightweight apps; keep few tabs.','Enable zram/zswap if available.','Clean temporary files regularly.']
elif tier=='medium':
    recs+=['Keep startup apps moderate.','Clean temps periodically.']
else:
    recs+=['Ample RAM: prioritize responsiveness.','Avoid unnecessary startup bloat.']
if has_ssd: recs.append('SSD detected: keep TRIM enabled (fstrim.timer); avoid defrag.')
if has_hdd: recs.append('HDD detected: reduce swap pressure; consider scheduler mq-deadline.')
print(json.dumps({'tier':tier,'swappiness':swappiness,'vfs_cache_pressure':50,'has_ssd':has_ssd,'has_hdd':has_hdd,'recommendations':recs}, ensure_ascii=False))
PY
}

apply_linux_tuning() {
  local profile="$1" dry_run="$2"
  local swappiness vfs has_ssd
  swappiness=$(python3 - <<'PY' "$profile"
import json,sys; print(json.loads(sys.argv[1])['swappiness'])
PY
)
  vfs=$(python3 - <<'PY' "$profile"
import json,sys; print(json.loads(sys.argv[1])['vfs_cache_pressure'])
PY
)
  has_ssd=$(python3 - <<'PY' "$profile"
import json,sys; print('1' if json.loads(sys.argv[1]).get('has_ssd') else '0')
PY
)

  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    log "Not root: skipping kernel sysctl changes."
    log "Recommended: vm.swappiness=$swappiness vm.vfs_cache_pressure=$vfs"
    log "Run as root to apply: sudo $0 --apply"
    return 0
  fi

  if [[ "$dry_run" == "1" ]]; then
    log "[dry-run] would set vm.swappiness=$swappiness vm.vfs_cache_pressure=$vfs"
    log "[dry-run] would write /etc/sysctl.d/99-autoajustador.conf"
  else
    sysctl -w "vm.swappiness=$swappiness" >/dev/null 2>&1 && log "Applied vm.swappiness=$swappiness" || log "Failed to apply vm.swappiness"
    sysctl -w "vm.vfs_cache_pressure=$vfs" >/dev/null 2>&1 && log "Applied vm.vfs_cache_pressure=$vfs" || log "Failed to apply vm.vfs_cache_pressure"
    cat > /etc/sysctl.d/99-autoajustador.conf <<CONF
# Managed by autoajustador
vm.swappiness=$swappiness
vm.vfs_cache_pressure=$vfs
CONF
    log "Wrote /etc/sysctl.d/99-autoajustador.conf"
  fi

  if [[ "$has_ssd" == "1" ]]; then
    if have systemctl; then
      if [[ "$dry_run" == "1" ]]; then
        log "[dry-run] would enable fstrim.timer if present"
      else
        if systemctl list-unit-files 2>/dev/null | grep -q fstrim.timer; then
          systemctl enable --now fstrim.timer >/dev/null 2>&1 && log "Enabled fstrim.timer" || log "Could not enable fstrim.timer (may not be needed)"
        else
          log "fstrim.timer not found; skipping."
        fi
      fi
    fi
  fi
}

clean_temps() {
  local dry_run="$1"
  local freed=0
  local count=0
  local targets=()

  # User caches
  targets+=("$HOME/.cache/thumbnails" "$HOME/.cache" "${TMPDIR:-/tmp}")

  # /tmp and /var/tmp: only own files unless root
  local uid
  uid=$(id -u)
  for base in /tmp /var/tmp; do
    [[ -d "$base" ]] || continue
    if [[ $uid -ne 0 ]]; then
      # clean only owned files
      while IFS= read -r -d '' f; do
        local sz=0
        sz=$(stat -c%s "$f" 2>/dev/null || echo 0)
        if [[ "$dry_run" == "1" ]]; then
          freed=$((freed + sz))
          count=$((count + 1))
        else
          if rm -rf -- "$f" 2>/dev/null; then
            freed=$((freed + sz))
            count=$((count + 1))
          fi
        fi
      done < <(find "$base" -mindepth 1 -user "$uid" -print0 2>/dev/null)
    else
      while IFS= read -r -d '' f; do
        local sz=0
        sz=$(stat -c%s "$f" 2>/dev/null || echo 0)
        if [[ "$dry_run" == "1" ]]; then
          freed=$((freed + sz)); count=$((count + 1))
        else
          if rm -rf -- "$f" 2>/dev/null; then freed=$((freed + sz)); count=$((count + 1)); fi
        fi
      done < <(find "$base" -mindepth 1 -print0 2>/dev/null)
    fi
  done

  # Clean user cache contents but not the cache dir itself (safe-ish)
  for cdir in "$HOME/.cache/thumbnails"; do
    [[ -d "$cdir" ]] || continue
    while IFS= read -r -d '' f; do
      local sz=0
      sz=$(stat -c%s "$f" 2>/dev/null || echo 0)
      if [[ "$dry_run" == "1" ]]; then
        freed=$((freed + sz)); count=$((count + 1))
      else
        if rm -rf -- "$f" 2>/dev/null; then freed=$((freed + sz)); count=$((count + 1)); fi
      fi
    done < <(find "$cdir" -mindepth 1 -print0 2>/dev/null)
  done

  log "Temp cleanup: $count items, freed approx $(human_bytes "$freed") (dry_run=$dry_run)"
}

show_help() {
  cat <<EOF
$APP_NAME v$VERSION (Linux CLI)
Usage: $0 [--apply] [--clean|--no-clean] [--clean-only] [--dry-run] [--show-state] [--help]

  --apply        Apply safe system tuning (requires root for sysctl/persistence)
  --clean        Clean temporary files (default)
  --no-clean     Do not clean temporary files
  --clean-only   Only clean temporary files
  --dry-run      Show actions without making changes
  --show-state   Print saved hardware state
  --help         Show this help

State: $STATE_FILE
Log:   $LOG_FILE
EOF
}

main() {
  local do_apply=0 do_clean=1 clean_only=0 dry_run=0 show_state=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --apply) do_apply=1; shift ;;
      --clean) do_clean=1; shift ;;
      --no-clean) do_clean=0; shift ;;
      --clean-only) clean_only=1; shift ;;
      --dry-run) dry_run=1; shift ;;
      --show-state) show_state=1; shift ;;
      --help|-h) show_help; exit 0 ;;
      *) echo "Unknown arg: $1"; show_help; exit 2 ;;
    esac
  done

  if [[ $show_state -eq 1 ]]; then
    if [[ -f "$STATE_FILE" ]]; then cat "$STATE_FILE"; else echo "No state file found."; fi
    exit 0
  fi

  if [[ $clean_only -eq 1 ]]; then
    clean_temps "$dry_run"
    exit 0
  fi

  log "=== $APP_NAME v$VERSION ==="
  local specs old cmp profile
  specs=$(gather_specs)
  old=$(load_old_state)
  cmp=$(compare_and_report "$old" "$specs")

  echo "Hardware report:" > "$REPORT_FILE"
  python3 - <<'PY' "$specs" >> "$REPORT_FILE"
import json,sys
s=json.loads(sys.argv[1])
print(f"Host: {s.get('hostname')}")
print(f"OS: {s['os']['system']} {s['os']['release']} ({s['os']['machine']})")
print(f"CPU: {s['cpu']['model']} ({s['cpu']['logical_cores']} cores)")
print(f"RAM: {s.get('ram_gib')} GiB")
print("Disks:")
for d in s.get('disk_signature',[]):
    print(f"  - {d.get('name')}: {round((d.get('size_bytes') or 0)/1024/1024/1024,2)} GiB type={d.get('type')} model={d.get('model')}")
PY

  if [[ "$cmp" == "NO_OLD" ]]; then
    log "No previous state. Saving baseline."
    echo "Changes: none (baseline)" >> "$REPORT_FILE"
  elif [[ "$(echo "$cmp" | head -n1)" == "NO_CHANGE" ]]; then
    log "No hardware changes detected."
    echo "Changes: none" >> "$REPORT_FILE"
  else
    log "Hardware change detected:"
    echo "$cmp" | tail -n +2 | while read -r line; do [[ -n "$line" ]] && log " - $line"; done
    echo "Changes:" >> "$REPORT_FILE"
    echo "$cmp" | tail -n +2 >> "$REPORT_FILE"
  fi

  profile=$(compute_profile "$specs")
  log "Profile: $(python3 - <<'PY' "$profile"
import json,sys; p=json.loads(sys.argv[1]); print(p['tier'])
PY
)"
  python3 - <<'PY' "$profile" | while read -r line; do log "Rec: $line"; done
import json,sys
p=json.loads(sys.argv[1])
for r in p['recommendations']:
    print(r)
PY

  if [[ $do_apply -eq 1 ]]; then
    apply_linux_tuning "$profile" "$dry_run"
  else
    log "Tuning not applied. Use --apply to apply safe tuning."
  fi

  if [[ $do_clean -eq 1 ]]; then
    clean_temps "$dry_run"
  fi

  # save state
  echo "$specs" > "$STATE_FILE"
  log "State saved to $STATE_FILE"
  log "Report saved to $REPORT_FILE"
  echo ""
  echo "=== Summary ==="
  cat "$REPORT_FILE"
  echo ""
  echo "Recommendations/tuning logged to: $LOG_FILE"
}

main "$@"
