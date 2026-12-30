#!/usr/bin/env bash
# Autoajustador de Equipo (macOS)
# Detecta cambios de RAM/disco/CPU, recomienda ajustes y limpia temporales.
set -euo pipefail
APP_NAME="autoajustador"
VERSION="1.0.0"
CONFIG_DIR="$HOME/Library/Application Support/$APP_NAME"
STATE_FILE="$CONFIG_DIR/state.json"
LOG_FILE="$CONFIG_DIR/autoajustador.log"
mkdir -p "$CONFIG_DIR"

log(){ echo "[$(date '+%Y-%m-%dT%H:%M:%S')] $1" | tee -a "$LOG_FILE"; }
bytes_to_gib(){ awk -v b="${1:-0}" 'BEGIN{printf "%.2f", b/1024/1024/1024}'; }
human_bytes(){ awk -v b="${1:-0}" 'BEGIN{split("B KiB MiB GiB TiB",u);i=1;v=b;while(v>=1024&&i<5){v/=1024;i++}printf "%.2f %s",v,u[i]}'; }

detect_ram(){ sysctl -n hw.memsize 2>/dev/null || echo 0; }
detect_cpu_model(){ sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "unknown"; }
detect_cores(){ sysctl -n hw.logicalcpu 2>/dev/null || echo 1; }

detect_disks(){
  diskutil info -all 2>/dev/null | python3 - <<'PY'
import sys,re,json
txt=sys.stdin.read()
blocks=txt.split('**********')
out=[]
for b in blocks:
    if 'Device Node:' not in b and 'Device Location:' not in b: 
        continue
    node=re.search(r'Device Node:\s*(.+)',b)
    size=re.search(r'Disk Size:\s*.*\((\d+)\s+Bytes\)',b)
    ssd=re.search(r'Solid State:\s*(Yes|No)',b,re.I)
    model=re.search(r'Device / Media Name:\s*(.+)',b)
    if not size: continue
    sz=int(size.group(1))
    if sz < 1024*1024*1024: continue
    dtype='unknown'
    if ssd: dtype='ssd' if ssd.group(1).lower()=='yes' else 'hdd'
    out.append({'name':(node.group(1).strip() if node else 'disk'),'size_bytes':sz,'type':dtype,'model':(model.group(1).strip() if model else '')})
# dedupe
seen=set(); uniq=[]
for d in out:
    if d['name'] in seen: continue
    seen.add(d['name']); uniq.append(d)
print(json.dumps(uniq))
PY
}

json_escape(){ python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }

gather_specs(){
  local ram cpu cores host osver arch ts disks
  ram=$(detect_ram); cpu=$(detect_cpu_model); cores=$(detect_cores)
  host=$(scutil --get ComputerName 2>/dev/null || hostname)
  osver=$(sw_vers -productVersion 2>/dev/null || uname -r)
  arch=$(uname -m); ts=$(date '+%Y-%m-%dT%H:%M:%S')
  disks=$(detect_disks)
  cat <<JSON
{"timestamp":$(json_escape "$ts"),"hostname":$(json_escape "$host"),"os":{"system":"Darwin","release":$(json_escape "$osver"),"machine":$(json_escape "$arch")},"cpu":{"model":$(json_escape "$cpu"),"logical_cores":$cores,"architecture":$(json_escape "$arch")},"ram_bytes":$ram,"ram_gib":$(bytes_to_gib "$ram"),"disk_signature":$disks}
JSON
}

clean_temps(){
  local dry="${1:-0}" freed=0 count=0
  for d in "$HOME/Library/Caches" "$TMPDIR"; do
    [[ -d "$d" ]] || continue
    while IFS= read -r -d '' f; do
      local sz; sz=$(stat -f%z "$f" 2>/dev/null || echo 0)
      if [[ "$dry" == "1" ]]; then freed=$((freed+sz)); count=$((count+1)); else
        rm -rf -- "$f" 2>/dev/null && { freed=$((freed+sz)); count=$((count+1)); } || true
      fi
    done < <(find "$d" -mindepth 1 -maxdepth 2 -user "$(id -u)" -print0 2>/dev/null)
  done
  log "Temp cleanup: $count items, freed approx $(human_bytes $freed) (dry_run=$dry)"
}

apply_recommendations(){
  local specs="$1"
  python3 - <<'PY' "$specs"
import json,sys
s=json.loads(sys.argv[1])
ram=float(s.get('ram_gib') or 0)
disks=s.get('disk_signature') or []
has_ssd=any(d.get('type')=='ssd' for d in disks)
print('Recommendations:')
if ram < 4:
    print('- Low RAM: reduce login items, use lightweight apps, keep few browser tabs.')
elif ram < 8:
    print('- Medium RAM: keep login items moderate and clean caches periodically.')
else:
    print('- Ample RAM: focus on keeping startup lean and disk space free.')
if has_ssd:
    print('- SSD detected: macOS manages TRIM for Apple SSDs; keep free space available.')
print('- macOS: no automatic kernel tuning applied (limited/safe by design).')
PY
}

main(){
  local do_apply=0 do_clean=1 clean_only=0 dry_run=0 show_state=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --apply) do_apply=1; shift;;
      --no-clean) do_clean=0; shift;;
      --clean-only) clean_only=1; shift;;
      --dry-run) dry_run=1; shift;;
      --show-state) show_state=1; shift;;
      --help|-h) echo "Usage: $0 [--apply] [--no-clean] [--clean-only] [--dry-run] [--show-state]"; exit 0;;
      *) echo "Unknown arg: $1"; exit 2;;
    esac
  done
  if [[ $show_state -eq 1 ]]; then [[ -f "$STATE_FILE" ]] && cat "$STATE_FILE" || echo "No state"; exit 0; fi
  if [[ $clean_only -eq 1 ]]; then clean_temps "$dry_run"; exit 0; fi
  log "=== $APP_NAME v$VERSION (macOS) ==="
  specs=$(gather_specs)
  old=""; [[ -f "$STATE_FILE" ]] && old=$(cat "$STATE_FILE")
  python3 - <<'PY' "$old" "$specs"
import json,sys
old_s,new_s=sys.argv[1],sys.argv[2]
new=json.loads(new_s)
print(f"Host: {new['hostname']}")
print(f"OS: macOS {new['os']['release']} ({new['os']['machine']})")
print(f"CPU: {new['cpu']['model']} ({new['cpu']['logical_cores']} cores)")
print(f"RAM: {new['ram_gib']} GiB")
for d in new.get('disk_signature',[]):
    print(f"Disk: {d['name']} {round(d['size_bytes']/1024/1024/1024,2)} GiB type={d['type']} model={d.get('model','')}")
if not old_s.strip():
    print('Changes: baseline saved')
else:
    old=json.loads(old_s)
    ch=[]
    if old.get('ram_bytes')!=new.get('ram_bytes'): ch.append('RAM changed')
    if old.get('disk_signature')!=new.get('disk_signature'): ch.append('Disks changed')
    if (old.get('cpu') or {}).get('logical_cores')!=(new.get('cpu') or {}).get('logical_cores'): ch.append('CPU cores changed')
    print('Changes: ' + (', '.join(ch) if ch else 'none'))
PY
  apply_recommendations "$specs"
  if [[ $do_apply -eq 1 ]]; then log "macOS automatic tuning is limited; recommendations shown (no risky system changes applied)."; fi
  if [[ $do_clean -eq 1 ]]; then clean_temps "$dry_run"; fi
  echo "$specs" > "$STATE_FILE"
  log "State saved to $STATE_FILE"
}
main "$@"
