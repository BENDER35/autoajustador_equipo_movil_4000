#!/usr/bin/env bash
# Autoajustador de Equipo (Linux) - GUI simple
# Usa zenity/kdialog/yad si están disponibles; si no, usa whiptail o terminal.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="$SCRIPT_DIR/autoajustador.sh"
APP_NAME="Autoajustador de Equipo"

have() { command -v "$1" >/dev/null 2>&1; }

run_cli() {
  local args=("$@")
  bash "$CLI" "${args[@]}" 2>&1
}

show_text() {
  local title="$1" text="$2"
  if have zenity; then
    echo "$text" | zenity --text-info --title="$title" --width=900 --height=700
  elif have yad; then
    echo "$text" | yad --text-info --title="$title" --width=900 --height=700 --center
  elif have kdialog; then
    echo "$text" | kdialog --title "$title" --textbox - 900 700
  else
    echo "$text" | less
  fi
}

ask_yesno() {
  local title="$1" text="$2"
  if have zenity; then
    zenity --question --title="$title" --text="$text"
  elif have yad; then
    yad --question --title="$title" --text="$text"
  elif have kdialog; then
    kdialog --title "$title" --yesno "$text"
  elif have whiptail; then
    whiptail --title "$title" --yesno "$text" 15 70
  else
    read -r -p "$text [y/N]: " ans
    [[ "$ans" =~ ^[Yy]$ ]]
  fi
}

main() {
  if [[ ! -x "$CLI" ]]; then
    chmod +x "$CLI" || true
  fi

  local choice=""
  if have zenity; then
    choice=$(zenity --list --title="$APP_NAME" --column="Accion" \
      "Detectar y recomendar (sin aplicar)" \
      "Detectar y aplicar ajustes (requiere root)" \
      "Limpiar temporales" \
      "Detectar + aplicar + limpiar" \
      "Ver estado guardado" \
      "Salir" --width=500 --height=350) || exit 0
  elif have kdialog; then
    choice=$(kdialog --menu "Selecciona una accion" \
      1 "Detectar y recomendar (sin aplicar)" \
      2 "Detectar y aplicar ajustes (requiere root)" \
      3 "Limpiar temporales" \
      4 "Detectar + aplicar + limpiar" \
      5 "Ver estado guardado" \
      6 "Salir") || exit 0
    case "$choice" in
      1) choice="Detectar y recomendar (sin aplicar)";;
      2) choice="Detectar y aplicar ajustes (requiere root)";;
      3) choice="Limpiar temporales";;
      4) choice="Detectar + aplicar + limpiar";;
      5) choice="Ver estado guardado";;
      *) exit 0;;
    esac
  elif have whiptail; then
    choice=$(whiptail --title "$APP_NAME" --menu "Selecciona una accion" 20 78 8 \
      "1" "Detectar y recomendar (sin aplicar)" \
      "2" "Detectar y aplicar ajustes (requiere root)" \
      "3" "Limpiar temporales" \
      "4" "Detectar + aplicar + limpiar" \
      "5" "Ver estado guardado" \
      "6" "Salir" 3>&1 1>&2 2>&3) || exit 0
    case "$choice" in
      1) choice="Detectar y recomendar (sin aplicar)";;
      2) choice="Detectar y aplicar ajustes (requiere root)";;
      3) choice="Limpiar temporales";;
      4) choice="Detectar + aplicar + limpiar";;
      5) choice="Ver estado guardado";;
      *) exit 0;;
    esac
  else
    echo "$APP_NAME"
    echo "1) Detectar y recomendar (sin aplicar)"
    echo "2) Detectar y aplicar ajustes (requiere root)"
    echo "3) Limpiar temporales"
    echo "4) Detectar + aplicar + limpiar"
    echo "5) Ver estado guardado"
    echo "6) Salir"
    read -r -p "Opcion: " n
    case "$n" in
      1) choice="Detectar y recomendar (sin aplicar)";;
      2) choice="Detectar y aplicar ajustes (requiere root)";;
      3) choice="Limpiar temporales";;
      4) choice="Detectar + aplicar + limpiar";;
      5) choice="Ver estado guardado";;
      *) exit 0;;
    esac
  fi

  local out=""
  case "$choice" in
    "Detectar y recomendar (sin aplicar)")
      out=$(run_cli --no-clean)
      ;;
    "Detectar y aplicar ajustes (requiere root)")
      if ask_yesno "$APP_NAME" "Esto intentara aplicar ajustes seguros (sysctl/power). Continuar?"; then
        if [[ ${EUID:-$(id -u)} -ne 0 ]] && have pkexec; then
          out=$(pkexec bash "$CLI" --apply --no-clean 2>&1 || run_cli --apply --no-clean)
        else
          out=$(run_cli --apply --no-clean)
        fi
      else
        exit 0
      fi
      ;;
    "Limpiar temporales")
      if ask_yesno "$APP_NAME" "Se limpiaran archivos temporales del usuario. Continuar?"; then
        out=$(run_cli --clean-only)
      else
        exit 0
      fi
      ;;
    "Detectar + aplicar + limpiar")
      if ask_yesno "$APP_NAME" "Se aplicaran ajustes y se limpiaran temporales. Continuar?"; then
        if [[ ${EUID:-$(id -u)} -ne 0 ]] && have pkexec; then
          out=$(pkexec bash "$CLI" --apply --clean 2>&1 || run_cli --apply --clean)
        else
          out=$(run_cli --apply --clean)
        fi
      else
        exit 0
      fi
      ;;
    "Ver estado guardado")
      out=$(run_cli --show-state)
      ;;
    *) exit 0;;
  esac

  show_text "$APP_NAME - Resultado" "$out"
}

main "$@"
