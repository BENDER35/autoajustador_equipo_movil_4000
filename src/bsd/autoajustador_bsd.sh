#!/bin/sh
# Autoajustador de Equipo (BSD) - POSIX sh
# Detecta cambios de RAM/disco/CPU, recomienda ajustes y limpia temporales.
set -eu

APP_NAME="autoajustador"
VERSION="1.0.0"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/$APP_NAME"
STATE_FILE="$CONFIG_DIR/state.json"
LOG_FILE="$CONFIG_DIR/autoajustador.log"
mkdir -p "$CONFIG_DIR"

log() { ts=$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date); echo "[$ts] $1" | tee -a "$LOG_FILE"; }
have() { command -v "$1" >/dev/null 2>&1; }

bytes_to_gib() { awk -v b="${1:-0}" 'BEGIN{printf "%.2f", b/1024/1024/1024}'; }
human_bytes() { awk -v b="${1:-0}" 'BEGIN{split("B KiB MiB GiB TiB",u);i=1;v=b;while(v>=1024&&i<5){v/=1024;i++}printf "%.2f %s",v,u[i]}'; }

detect_ram() {
  for k in hw.physmem64 hw.physmem hw.realmem; do
    v=$(sysctl -n "$k" 2>/dev/null || true)
    case "$v" in ''|*[!0-9]*) ;; *) echo "$v"; return;; esac
  done
  echo 0
}

detect_cpu_model() {
  sysctl -n hw.model 2>/dev/null || echo "unknown"
}
detect_cores() {
  sysctl -n hw.ncpu 2>/dev/null || echo 1
}

detect_disks() {
  disks=$(sysctl -n kern.disks 2>/dev/null || echo "")
  # best-effort JSON
  printf '['
  first=1
  for d in $disks; do
    size=0
    if have diskinfo; then
      # diskinfo -v ada0 -> mediasize in bytes line
      size=$(diskinfo -v "$d" 2>/dev/null | awk '/mediasize in bytes/ {gsub(/[^0-9]/,"",$NF); print $NF; exit}' || echo 0)
    fi
    case "$size" in ''|*[!0-9]*) size=0;; esac
    if [ "$first" -eq 0 ]; then printf ','; fi
    printf '{"name":"%s","size_bytes":%s,"type":"unknown","model":""}' "$d" "$size"
    first=0
  done
  printf ']'
}

json_escape() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1" 2>/dev/null || printf '"%s"' "$1"; }

gather_specs() {
  ram=$(detect_ram)
  cpu=$(detect_cpu_model)
  cores=$(detect_cores)
  host=$(hostname 2>/dev/null || echo unknown)
  os=$(uname -s)
  rel=$(uname -r)
  arch=$(uname -m)
  ts=$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date)
  disks=$(detect_disks)
  cat <<JSON
{"timestamp":$(json_escape "$ts"),"hostname":$(json_escape "$host"),"os":{"system":$(json_escape "$os"),"release":$(json_escape "$rel"),"machine":$(json_escape "$arch")},"cpu":{"model":$(json_escape "$cpu"),"logical_cores":$cores,"architecture":$(json_escape "$arch")},"ram_bytes":$ram,"ram_gib":$(bytes_to_gib "$ram"),"disk_signature":$disks}
JSON
}

clean_temps() {
  dry="${1:-0}"
  freed=0
  count=0
  uid=$(id -u)
  for base in /tmp /var/tmp "$HOME/.cache"; do
    [ -d "$base" ] || continue
    # only own files
    # find may differ; use -user
    find "$base" -mindepth 1 -user "$uid" 2>/dev/null | while IFS= read -r f; do
      sz=$(stat -f%z "$f" 2>/dev/null || stat -c%s "$f" 2>/dev/null || echo 0)
      case "$sz" in ''|*[!0-9]*) sz=0;; esac
      if [ "$dry" = "1" ]; then
        echo "$sz" >> "$CONFIG_DIR/.tmpcount"
      else
        rm -rf -- "$f" 2>/dev/null && echo "$sz" >> "$CONFIG_DIR/.tmpcount" || true
      fi
    done
  done
  if [ -f "$CONFIG_DIR/.tmpcount" ]; then
    freed=$(awk '{s+=$1; c++} END{print s+0}' "$CONFIG_DIR/.tmpcount")
    count=$(wc -l < "$CONFIG_DIR/.tmpcount" | awk '{print $1}')
    rm -f "$CONFIG_DIR/.tmpcount"
  fi
  log "Temp cleanup: $count items, freed approx $(human_bytes "$freed") (dry_run=$dry)"
}

recommendations() {
  specs="$1"
  python3 - <<'PY' "$specs" 2>/dev/null || echo "Recommendations: keep system updated, clean temps, review rc.conf/sysctl manually."
import json,sys
s=json.loads(sys.argv[1])
ram=float(s.get('ram_gib') or 0)
print('Recommendations:')
if ram < 4:
    print('- Low RAM: use lightweight desktop, limit services, consider zram/tmpfs tuning carefully.')
elif ram < 8:
    print('- Medium RAM: moderate startup services and clean temp files periodically.')
else:
    print('- Ample RAM: focus on responsiveness and keeping services lean.')
print('- BSD: automatic kernel tuning not applied; review /etc/sysctl.conf and /etc/rc.conf manually.')
PY
}

main() {
  do_apply=0; do_clean=1; clean_only=0; dry_run=0; show_state=0
  for arg in "$@"; do
    case "$arg" in
      --apply) do_apply=1 ;;
      --no-clean) do_clean=0 ;;
      --clean-only) clean_only=1 ;;
      --dry-run) dry_run=1 ;;
      --show-state) show_state=1 ;;
      --help|-h) echo "Usage: $0 [--apply] [--no-clean] [--clean-only] [--dry-run] [--show-state]"; exit 0 ;;
      *) echo "Unknown arg: $arg"; exit 2 ;;
    esac
  done
  if [ "$show_state" = "1" ]; then [ -f "$STATE_FILE" ] && cat "$STATE_FILE" || echo "No state"; exit 0; fi
  if [ "$clean_only" = "1" ]; then clean_temps "$dry_run"; exit 0; fi
  log "=== $APP_NAME v$VERSION (BSD) ==="
  specs=$(gather_specs)
  old=""
  [ -f "$STATE_FILE" ] && old=$(cat "$STATE_FILE")
  python3 - <<'PY' "$old" "$specs" 2>/dev/null || echo "$specs"
import json,sys
old_s,new_s=sys.argv[1],sys.argv[2]
new=json.loads(new_s)
print(f"Host: {new['hostname']}")
print(f"OS: {new['os']['system']} {new['os']['release']} ({new['os']['machine']})")
print(f"CPU: {new['cpu']['model']} ({new['cpu']['logical_cores']} cores)")
print(f"RAM: {new['ram_gib']} GiB")
for d in new.get('disk_signature',[]):
    print(f"Disk: {d['name']} {round((d.get('size_bytes') or 0)/1024/1024/1024,2)} GiB type={d.get('type')}")
if not old_s.strip():
    print('Changes: baseline saved')
else:
    old=json.loads(old_s)
    ch=[]
    if old.get('ram_bytes')!=new.get('ram_bytes'): ch.append('RAM changed')
    if old.get('disk_signature')!=new.get('disk_signature'): ch.append('Disks changed')
    print('Changes: ' + (', '.join(ch) if ch else 'none'))
PY
  recommendations "$specs"
  if [ "$do_apply" = "1" ]; then log "BSD automatic tuning not applied (safe mode). Recommendations shown."; fi
  if [ "$do_clean" = "1" ]; then clean_temps "$dry_run"; fi
  printf '%s\n' "$specs" > "$STATE_FILE"
  log "State saved to $STATE_FILE"
}

main "$@"
