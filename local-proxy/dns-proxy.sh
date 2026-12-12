#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CADDYFILE="${SCRIPT_DIR}/Caddyfile"
PID_FILE="${SCRIPT_DIR}/caddy.pid"
LOG_FILE="${SCRIPT_DIR}/caddy.log"

HOSTS_FILE="/etc/hosts"
BACKUP_FILE="/etc/hosts.local-proxy.bak"
MARKER_BEGIN="# BEGIN local-dns-override"
MARKER_END="# END local-dns-override"

DOMAIN="myscheme.test"
WWW_DOMAIN="www.myscheme.test"

require_sudo() {
  if [[ "${EUID}" -ne 0 ]]; then
    exec sudo "$0" "$@"
  fi
}

flush_dns() {
  dscacheutil -flushcache
  killall -HUP mDNSResponder || true
}

backup_hosts() {
  if [[ ! -f "${BACKUP_FILE}" ]]; then
    cp "${HOSTS_FILE}" "${BACKUP_FILE}"
    echo "Backed up ${HOSTS_FILE} to ${BACKUP_FILE}"
  fi
}

remove_hosts_block() {
  if grep -qF "${MARKER_BEGIN}" "${HOSTS_FILE}"; then
    local tmp_file
    tmp_file="$(mktemp)"
    awk -v begin="${MARKER_BEGIN}" -v end="${MARKER_END}" '
      $0 == begin { skip=1; next }
      $0 == end { skip=0; next }
      !skip { print }
    ' "${HOSTS_FILE}" > "${tmp_file}"
    cp "${tmp_file}" "${HOSTS_FILE}"
    rm -f "${tmp_file}"
  fi
}

add_hosts_block() {
  remove_hosts_block
  {
    echo "${MARKER_BEGIN}"
    echo "127.0.0.1 ${DOMAIN} ${WWW_DOMAIN}"
    echo "${MARKER_END}"
  } >> "${HOSTS_FILE}"
}

start_caddy() {
  stop_caddy
  caddy validate --config "${CADDYFILE}" >/dev/null
  nohup caddy run --config "${CADDYFILE}" >"${LOG_FILE}" 2>&1 &
  echo $! > "${PID_FILE}"
  sleep 1
  if kill -0 "$(cat "${PID_FILE}")" 2>/dev/null; then
    echo "Caddy reverse proxy started (PID $(cat "${PID_FILE}"))."
  else
    echo "Failed to start Caddy. Check ${LOG_FILE}." >&2
    exit 1
  fi
}

stop_caddy() {
  if [[ -f /Library/LaunchDaemons/local.myscheme.proxy.plist ]]; then
    launchctl bootout system /Library/LaunchDaemons/local.myscheme.proxy.plist 2>/dev/null || \
      launchctl unload -w /Library/LaunchDaemons/local.myscheme.proxy.plist 2>/dev/null || true
  fi
  if [[ -f "${PID_FILE}" ]]; then
    local pid
    pid="$(cat "${PID_FILE}")"
    if kill -0 "${pid}" 2>/dev/null; then
      kill "${pid}" || true
      sleep 1
    fi
    rm -f "${PID_FILE}"
  fi
  pkill -f "caddy run --config ${CADDYFILE}" 2>/dev/null || true
  pkill -x caddy 2>/dev/null || true
}

cmd_enable() {
  require_sudo enable
  backup_hosts
  add_hosts_block
  flush_dns
  start_caddy
  echo "Enabled local DNS override for ${DOMAIN} and ${WWW_DOMAIN} -> 127.0.0.1:8000"
}

cmd_disable() {
  require_sudo disable
  remove_hosts_block
  flush_dns
  stop_caddy
  echo "Disabled local DNS override and stopped Caddy."
}

cmd_restore() {
  require_sudo restore
  stop_caddy
  if [[ -f "${BACKUP_FILE}" ]]; then
    cp "${BACKUP_FILE}" "${HOSTS_FILE}"
    echo "Restored ${HOSTS_FILE} from ${BACKUP_FILE}"
  else
    remove_hosts_block
    echo "Removed override block from ${HOSTS_FILE} (no backup file found)."
  fi
  flush_dns
  echo "Restoration complete."
}

cmd_status() {
  echo "=== /etc/hosts override ==="
  if grep -qF "${MARKER_BEGIN}" "${HOSTS_FILE}"; then
    awk -v begin="${MARKER_BEGIN}" -v end="${MARKER_END}" '
      $0 == begin { show=1 }
      show { print }
      $0 == end { show=0 }
    ' "${HOSTS_FILE}"
  else
    echo "Not configured"
  fi

  echo "=== Caddy proxy (port 80) ==="
  if pgrep -f "caddy run --config ${CADDYFILE}" >/dev/null 2>&1; then
    echo "Running (PID $(pgrep -f "caddy run --config ${CADDYFILE}" | tr '\n' ' '))"
  elif pgrep -x caddy >/dev/null 2>&1; then
    echo "Warning: another Caddy instance is running (PID $(pgrep -x caddy | tr '\n' ' '))"
  else
    echo "Not running"
  fi

  echo "=== Local app (port 8000) ==="
  if lsof -i :8000 -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Listening on port 8000"
  else
    echo "Not listening on port 8000"
  fi
}

case "${1:-}" in
  enable)  cmd_enable ;;
  disable) cmd_disable ;;
  restore) cmd_restore ;;
  status)  cmd_status ;;
  *)
    echo "Usage: $0 {enable|disable|restore|status}" >&2
    exit 1
    ;;
esac
