#!/bin/bash
# user.sh - kelola user SSH VPN (add + masa aktif, list, hapus)
# Aman: tidak menyentuh Marzban. Hanya user SSH sistem.
set -euo pipefail

DIR=/etc/mayling
LIST=$DIR/users.list
GROUP=mayling

c_r() { printf '\e[32m%s\e[0m\n' "$*"; }
c_y() { printf '\e[33m%s\e[0m\n' "$*"; }
c_e() { printf '\e[31m%s\e[0m\n' "$*"; }
pause() { read -rp "Tekan Enter..." _; }

# useradd/del mengganti /etc/passwd & shadow via rename -> bind mount basi; restart sidecar
reload_sshd() { docker restart dnstt-sshd >/dev/null 2>&1 || true; }

prep() {
  [ "$(id -u)" = 0 ] || { c_e "root saja"; exit 1; }
  mkdir -p "$DIR"; touch "$LIST"
  getent group "$GROUP" >/dev/null || groupadd "$GROUP"
  command -v at >/dev/null || apt-get install -y at
  systemctl is-active --quiet atd || systemctl enable --now atd
}

mkpw() {
  if command -v openssl >/dev/null; then openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16
  else tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16; fi
}

# cetak data lengkap (mode SlowDNS)
info_block() {
  local u=$1 p=$2 ex=$3 c=/etc/dnstt/config
  local ip host base pub ns
  ip=$(grep -E '^IPV4=' "$c" 2>/dev/null | cut -d= -f2-)
  host=$(grep -E '^HOST=' "$c" 2>/dev/null | cut -d= -f2-)
  base=$(grep -E '^BASE=' "$c" 2>/dev/null | cut -d= -f2-)
  pub=$(cat /etc/dnstt/slowdns.pub 2>/dev/null)
  ns="${base}.${host}"
  echo
  c_r "===== DATA AKUN ====="
  echo "  Mode        : SlowDNS"
  echo "  DNS         : ${ip:-?}:53"
  echo "  NS          : ${ns}"
  echo "  Kunci publik: ${pub:-?}"
  echo "  SSH         : ${host:-?}:22"
  echo "  Username    : $u"
  echo "  Password    : ${p:-?}"
  echo "  Expired     : $ex"
}

add_user() {
  prep
  read -rp "Nama user: " name
  name=$(echo "$name" | tr -d ' ' | tr 'A-Z' 'a-z')
  [ -n "$name" ] || { c_e "nama kosong"; return; }
  if id "$name" >/dev/null 2>&1; then c_e "user $name sudah ada"; return; fi
  read -rp "Masa aktif hari (0=permanen): " days
  days=${days:-30}
  local pw exp
  pw=$(mkpw)
  useradd -m -s /bin/bash "$name"
  # hash SHA-512 ($6$) agar terbaca sshd musl/alpine; fallback chpasswd
  if command -v openssl >/dev/null; then
    local h; h=$(openssl passwd -6 "$pw")
    usermod -p "$h" "$name" 2>/dev/null || echo "$name:$pw" | chpasswd
  else
    echo "$name:$pw" | chpasswd
  fi
  reload_sshd
  if [ "$days" != 0 ]; then
    exp=$(date -d "+$days days" +%F)
    chage -E "$exp" "$name"
    echo "userdel -r $name >/dev/null 2>&1 ; sed -i '/^$name:/d' $LIST ; docker restart dnstt-sshd >/dev/null 2>&1" | at -M "$(date -d "+$days days" +%H:%M) $(date -d "+$days days" +%Y-%m-%d)" 2>/dev/null
  else
    exp="permanen"
  fi
  echo "$name:$exp:$days:$pw" >>"$LIST"
  c_r "OK user dibuat"
  info_block "$name" "$pw" "$exp"
}

list_users() {
  prep
  [ -s "$LIST" ] || { c_y "belum ada user"; return; }
  printf '%-18s %-12s %-10s %s\n' USER EXPIRED SISA UID
  while IFS=: read -r n e d _p; do
    [ -n "$n" ] || continue
    id "$n" >/dev/null 2>&1 || { printf '%-18s %-12s %-10s %s\n' "$n" "$e" "deleted" "-"; continue; }
    local sisa
    if [ "$d" = 0 ]; then sisa="permanen"; else
      sisa=$(( ($(date -d "$e" +%s) - $(date +%s)) / 86400 )); [ "$sisa" -lt 0 ] && sisa="expired"
    fi
    printf '%-18s %-12s %-10s %s\n' "$n" "$e" "$sisa" "$(id -u "$n")"
  done <"$LIST"
}

del_user() {
  prep
  read -rp "Nama user yang dihapus: " name
  id "$name" >/dev/null 2>&1 || { c_e "tidak ada"; return; }
  userdel -r "$name" 2>/dev/null || userdel "$name"
  sed -i "/^$name:/d" "$LIST"
  reload_sshd
  c_r "OK $name dihapus"
}

menu() {
  while :; do
    echo; echo "--- Kelola User SSH ---"
    echo "1) Tambah user"; echo "2) Daftar user"; echo "3) Hapus user"; echo "0) Kembali"
    read -rp "Pilih: " o
    case "$o" in 1) add_user; pause;; 2) list_users; pause;; 3) del_user; pause;; 0) break;; *) c_y "?";; esac
  done
}

prep
[ "${1:-}" = info ] && { shift; u=$1; line=$(grep -E "^$u:" "$LIST" 2>/dev/null); info_block "$u" "$(echo "$line" | cut -d: -f4)" "$(echo "$line" | cut -d: -f2)"; exit 0; }
menu
