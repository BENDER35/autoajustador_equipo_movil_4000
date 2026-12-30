# Autoajustador de Equipo / System Auto-Tuner / Autoaxustador d'Equipu

**ES | EN | AST**

---

## Español

### ¿Qué es?
`Autoajustador de Equipo` es un conjunto de scripts/herramientas multiplataforma que:
- Detecta las especificaciones del equipo (RAM, discos/SSD/HDD, CPU, SO).
- Guarda un estado base (baseline) local.
- En ejecuciones posteriores detecta cambios de hardware (por ejemplo, ampliación de RAM o cambio de disco).
- Recomienda y (opcionalmente) aplica ajustes seguros de rendimiento según el perfil detectado.
- Limpia archivos temporales del usuario/sistema de forma prudente.

### Sistemas soportados
- **Linux** (CLI + GUI): `src/linux/autoajustador.sh` y `src/linux/autoajustador_gui.sh`
- **Windows** (.NET + PowerShell):
  - .NET multiplataforma: `src/windows-dotnet/Autoajustador` (genera ejecutable Windows)
  - Script PowerShell: `src/windows/Autoajustador.ps1`
- **macOS**: `src/macos/autoajustador_macos.sh`
- **BSD** (FreeBSD/OpenBSD/NetBSD): `src/bsd/autoajustador_bsd.sh`
- **Multiplataforma (Python, CLI + GUI opcional)**: `src/python/autoajustador.py`

### Uso rápido

#### Linux (CLI)
```bash
bash src/linux/autoajustador.sh --help
bash src/linux/autoajustador.sh            # detecta + recomienda + limpia temporales
sudo bash src/linux/autoajustador.sh --apply  # aplica ajustes seguros (sysctl) + limpia
bash src/linux/autoajustador.sh --clean-only # solo limpia temporales
```

#### Linux (GUI)
```bash
bash src/linux/autoajustador_gui.sh
```
Usa `zenity`, `kdialog`, `yad` o `whiptail` si están disponibles.

#### Windows (PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File .\src\windows\Autoajustador.ps1
powershell -ExecutionPolicy Bypass -File .\src\windows\Autoajustador.ps1 -Apply
powershell -ExecutionPolicy Bypass -File .\src\windows\Autoajustador.ps1 -CleanOnly
```

#### Windows / Multiplataforma (.NET)
```bash
dotnet run --project src/windows-dotnet/Autoajustador/Autoajustador.csproj -- --help
dotnet run --project src/windows-dotnet/Autoajustador/Autoajustador.csproj -- --apply
```

#### Python (todos los SO)
```bash
python3 src/python/autoajustador.py --help
python3 src/python/autoajustador.py           # detecta + recomienda + limpia
python3 src/python/autoajustador.py --apply   # aplica ajustes seguros cuando sea posible
python3 src/python/autoajustador.py --gui     # GUI (requiere tkinter)
python3 src/python/autoajustador.py --clean-only --dry-run
```

#### macOS
```bash
bash src/macos/autoajustador_macos.sh
bash src/macos/autoajustador_macos.sh --clean-only
```

#### BSD
```bash
sh src/bsd/autoajustador_bsd.sh
```

### ¿Qué ajustes aplica?
- **Linux (con root y `--apply`)**: ajusta `vm.swappiness` y `vm.vfs_cache_pressure` según RAM/disco y persiste en `/etc/sysctl.d/99-autoajustador.conf`. Habilita `fstrim.timer` si hay SSD y está disponible.
- **Windows (admin y `-Apply`/`--apply`)**: ajusta el plan de energía (Equilibrado/Alto rendimiento) según el perfil.
- **macOS/BSD**: por seguridad aplica principalmente recomendaciones (no cambios de kernel arriesgados).

### Limpieza de temporales
Limpia ubicaciones seguras (cachés/temporales del usuario y temporales del sistema según permisos). No borra documentos personales.
Usa `--dry-run` para ver qué haría sin borrar.

### Estado y logs
Se guarda en el directorio de configuración del usuario:
- Linux/BSD: `~/.config/autoajustador/`
- macOS: `~/Library/Application Support/autoajustador/`
- Windows: `%APPDATA%\autoajustador\`

Archivos: `state.json`, `autoajustador.log`, `last_report.txt`.

### Seguridad
- No hace overclock ni cambios peligrosos de firmware.
- Los cambios de sistema solo se aplican con permisos de administrador/root y cuando se solicita explícitamente (`--apply` / `-Apply`).
- Revisa las recomendaciones antes de aplicarlas en equipos críticos.

---

## English

### What is it?
`Autoajustador de Equipo` (System Auto-Tuner) is a cross-platform toolset that:
- Detects system specs (RAM, disks/SSD/HDD, CPU, OS).
- Saves a local baseline state.
- Detects hardware changes on later runs (e.g., RAM upgrade or disk replacement).
- Recommends and (optionally) applies safe performance tuning based on the detected profile.
- Cleans temporary files safely.

### Supported systems
- **Linux** (CLI + GUI): `src/linux/autoajustador.sh`, `src/linux/autoajustador_gui.sh`
- **Windows** (.NET + PowerShell): `src/windows-dotnet/Autoajustador`, `src/windows/Autoajustador.ps1`
- **macOS**: `src/macos/autoajustador_macos.sh`
- **BSD**: `src/bsd/autoajustador_bsd.sh`
- **Cross-platform Python (CLI + optional GUI)**: `src/python/autoajustador.py`

### Quick usage
```bash
# Python (any OS)
python3 src/python/autoajustador.py
python3 src/python/autoajustador.py --apply
python3 src/python/autoajustador.py --clean-only --dry-run

# Linux
bash src/linux/autoajustador.sh --apply
bash src/linux/autoajustador_gui.sh

# macOS
bash src/macos/autoajustador_macos.sh

# BSD
sh src/bsd/autoajustador_bsd.sh
```

```powershell
# Windows PowerShell
powershell -ExecutionPolicy Bypass -File .\src\windows\Autoajustador.ps1 -Apply
```

### What it adjusts
- **Linux (root + `--apply`)**: sets `vm.swappiness` and `vm.vfs_cache_pressure` and persists to `/etc/sysctl.d/99-autoajustador.conf`; enables `fstrim.timer` when an SSD is present.
- **Windows (admin + `-Apply`/`--apply`)**: sets Balanced/High performance power plan based on profile.
- **macOS/BSD**: safe recommendations by default (no risky kernel tweaks).

### Safety
No overclocking or firmware changes. System changes require explicit opt-in and admin/root privileges.

---

## Asturianu / Bable

### ¿Qué ye?
`Autoaxustador d'Equipu` ye una ferramienta multiplataforma que:
- Detecta les especificaciones del equipu (RAM, discos/SSD/HDD, CPU, SO).
- Guarda un estáu base llocal.
- Detecta cambeos de hardware n'execuciones posteriores (por exemplu, más RAM o cambéu de discu).
- Encamienta y (opcionalmente) aplica axustes seguros de rendimientu.
- Llimpia ficheros temporales con procuru.

### Sistemes soportaos
- **Linux** (CLI + GUI): `src/linux/autoajustador.sh`, `src/linux/autoajustador_gui.sh`
- **Windows** (.NET + PowerShell): `src/windows-dotnet/Autoajustador`, `src/windows/Autoajustador.ps1`
- **macOS**: `src/macos/autoajustador_macos.sh`
- **BSD**: `src/bsd/autoajustador_bsd.sh`
- **Python multiplataforma**: `src/python/autoajustador.py`

### Usu rápidu
```bash
python3 src/python/autoajustador.py
python3 src/python/autoajustador.py --apply
bash src/linux/autoajustador.sh --apply
```

### Seguridá
Nun fai overclock nin cambeos peligrosos. Los cambeos del sistema namái s'apliquen con permisos d'alministrador/root y cuando se piden explícitamente.
