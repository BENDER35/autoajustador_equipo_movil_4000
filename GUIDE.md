# Guía didáctica / Didactic Guide / Guía didáutica

## Español

### 1. Objetivo
Aprender a usar una herramienta que detecta cambios de hardware y ajusta el sistema de forma segura.

### 2. Conceptos básicos
- **Baseline (estado base):** la primera ejecución guarda las especificaciones actuales en `state.json`.
- **Detección de cambios:** en la siguiente ejecución se compara la RAM, los discos y los núcleos de CPU con el estado anterior.
- **Perfil de rendimiento:** según RAM y tipo de disco (SSD/HDD) se generan recomendaciones y ajustes seguros.
- **Limpieza de temporales:** elimina archivos temporales del usuario para recuperar espacio.

### 3. Práctica guiada
1. Ejecuta la herramienta por primera vez:
   - Linux: `bash src/linux/autoajustador.sh`
   - Windows: `powershell -ExecutionPolicy Bypass -File .\src\windows\Autoajustador.ps1`
   - Python: `python3 src/python/autoajustador.py`
2. Observa el archivo `state.json` creado.
3. Vuelve a ejecutar: debería indicar "No hardware changes detected / sin cambios".
4. Simulación didáctica (sin tocar hardware): edita `state.json` y baja `ram_bytes` o cambia un disco; ejecuta de nuevo y verás la detección de cambios.
5. Aplica ajustes seguros (opcional):
   - Linux: `sudo bash src/linux/autoajustador.sh --apply`
   - Windows (Admin): `... -Apply`
6. Limpieza en modo prueba: `python3 src/python/autoajustador.py --clean-only --dry-run`

### 4. Buenas prácticas
- Haz copia de seguridad antes de aplicar cambios en equipos críticos.
- Usa `--dry-run` cuando quieras revisar.
- Revisa el log para entender qué se hizo.

---

## English

### 1. Goal
Learn how to use a tool that detects hardware changes and applies safe system tuning.

### 2. Basics
- **Baseline:** the first run saves current specs to `state.json`.
- **Change detection:** later runs compare RAM, disks, and CPU cores with the previous state.
- **Performance profile:** recommendations/safe tuning are based on RAM and disk type (SSD/HDD).
- **Temp cleanup:** removes user temporary files to free space.

### 3. Guided practice
1. Run once to create a baseline.
2. Run again to see "no changes".
3. For a classroom simulation, edit `state.json` (lower RAM or change a disk entry) and run again to see detected changes.
4. Apply safe tuning with admin/root using `--apply` / `-Apply`.
5. Try cleanup preview with `--clean-only --dry-run`.

### 4. Good practices
- Back up important systems.
- Use dry-run first.
- Check logs.

---

## Asturianu

### 1. Oxetivu
Aprender a usar una ferramienta que detecta cambeos de hardware y aplica axustes seguros.

### 2. Conceptos
- **Estáu base:** la primer execución guarda les especificaciones en `state.json`.
- **Detección de cambeos:** compara RAM, discos y nucleos de CPU.
- **Perfil:** encamientos según RAM y tipu de discu (SSD/HDD).
- **Llimpieza:** borra temporales del usuariu.

### 3. Práutica
1. Executa una vez pa crear l'estáu base.
2. Executa otra vez y verás que nun hai cambeos.
3. Simulación: edita `state.json` y vuelve executar.
4. Aplica axustes con `--apply` (root/almin).
5. Prueba llimpieza con `--clean-only --dry-run`.
