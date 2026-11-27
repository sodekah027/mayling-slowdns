#!/bin/bash
# install.sh - pasang SlowDNS + menu kelola user di VPS Marzban
# Sumber: https://github.com/sodekah027/mayling-slowdns
set -euo pipefail
BASE_URL="https://cdn.jsdelivr.net/gh/sodekah027/mayling-slowdns@main"
ETC=/etc/dnstt
SCRIPTS=/usr/local/bin

c_r() { printf '\e[32m%s\e[0m\n' "$*"; }
c_y() { printf '\e[33m%s\e[0m\n' "$*"; }
c_e() { printf '\e[31m%s\e[0m\n' "$*"; }
pause() { read -rp "Tekan Enter..." _; }
root_only() { [ "$(id -u)" = 0 ] || { c_e "root saja"; exit 1; }; }

ensure_tools() {
  local t
  for t in at curl openssl python3; do
    command -v "$t" >/dev/null 2>&1 || apt-get install -y "$t" >/dev/null
  done
  systemctl is-active --quiet atd || systemctl enable --now atd
}

fetch_scripts() {
  for f in slowdns.sh user.sh; do
    curl -fsSL "$BASE_URL/$f" -o "$SCRIPTS/$f"
    chmod 755 "$SCRIPTS/$f"
  done
}

cf_api() {
  local m=$1 p=$2 d=${3:-}
  if [ -n "$d" ]; then
    curl -s -m 20 -X "$m" -H "X-Auth-Email: $CF_EMAIL" -H "X-Auth-Key: $CF_KEY" \
      -H 'Content-Type: application/json' --data "$d" "https://api.cloudflare.com/client/v4$p"
  else
    curl -s -m 20 -X "$m" -H "X-Auth-Email: $CF_EMAIL" -H "X-Auth-Key: $CF_KEY" \
      "https://api.cloudflare.com/client/v4$p"
  fi
}
jq1() { python3 -c "import sys,json;d=json.load(sys.stdin);r=d.get('result') or [];print($1)" 2>/dev/null || true; }

resolve_zone() {
  local d=$1 zid
  while [ -n "$d" ]; do
    zid=$(cf_api GET "/zones?name=$d" | jq1 "r[0]['id'] if r else ''")
    [ -n "$zid" ] && { echo "$zid"; return 0; }
    d=${d#*.}
  done
  return 1
}

cf_upsert() {
  local zid=$1 type=$2 name=$3 content=$4 proxied=${5:-false}
  local body rid
  rid=$(cf_api GET "/zones/$zid/dns_records?name=$name" | jq1 "next((x['id'] for x in r if x['type']=='$type'),'')")
  body=$(python3 -c 'import json,sys;print(json.dumps({"type":sys.argv[1],"name":sys.argv[2],"content":sys.argv[3],"ttl":1,"proxied":sys.argv[4]=="true"}))' "$type" "$name" "$content" "$proxied")
  if [ -n "$rid" ]; then cf_api PUT "/zones/$zid/dns_records/$rid" "$body" >/dev/null
  else cf_api POST "/zones/$zid/dns_records" "$body" >/dev/null; fi
}

ensure_sshd() {
  grep -qE '^PasswordAuthentication yes' /etc/ssh/sshd_config || echo 'PasswordAuthentication yes' >>/etc/ssh/sshd_config
  if sshd -t; then systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null; c_r "sshd ok"
  else c_e "sshd test gagal"; fi
}

do_sshkey() {
  mkdir -p /root/.ssh && chmod 700 /root/.ssh
  local f=/root/.ssh/authorized_keys
  touch "$f"; chmod 600 "$f"
  grep -qxF "$1" "$f" || echo "$1" >>"$f"
  c_r "key ditambahkan"
}

install_flow() {
  root_only; ensure_tools; fetch_scripts
  [ -s "$ETC/config" ] && { c_y "sudah terpasang; lihat menu 2/6 atau hapus dulu (7)."; return; }
  local host base ip usr port mtu
  host=$(hostname -f 2>/dev/null)
  read -rp "Host utama VPS [${host:-dewa.domain.tld}]: " h; host=${h:-$host}
  [ -n "$host" ] || { c_e "host wajib"; return; }
  read -rp "Subdomain base NS [slowdns]: " base; base=${base:-slowdns}
  ip=$(curl -fsSL -m 10 https://api.ipify.org || true)
  echo "IP publik: ${ip:-tidak terdeteksi}"
  read -rp "IP publik utk DNS [${ip}]: " x; ip=${x:-$ip}
  [ -n "$ip" ] || { c_e "IP wajib"; return; }
  read -rp "SSH user tunnel (buat lewat menu 2) [vpn]: " usr; usr=${usr:-vpn}
  read -rp "SSH port [22]: " port; port=${port:-22}
  read -rp "MTU [1232]: " mtu; mtu=${mtu:-1232}

  echo "== Delegasi DNS (Cloudflare) =="
  CF_EMAIL=''; CF_KEY=''
  read -rp "Email Cloudflare: " CF_EMAIL
  read -rp "Global API Key: " CF_KEY
  local zid; zid=$(resolve_zone "$host") || { c_e "zone tak ditemukan"; return; }
  cf_upsert "$zid" A "$host" "$ip"
  cf_upsert "$zid" NS "$base.$host" "dewa.$host"
  c_r "DNS A + NS dibuat"

  mkdir -p "$ETC"; chmod 700 "$ETC"
  cat >"$ETC/config" <<EOF
# RAHASIA
IPV4=$ip
HOST=$host
BASE=$base
SSH_USER=$usr
SSH_PORT=$port
MTU=$mtu
EOF
  chmod 600 "$ETC/config"

  ensure_sshd
  c_r "== Menyalakan dnstt =="
  "$SCRIPTS/slowdns.sh" install_server
}

open_tunnel() {
  root_only
  local host e k acc tname out tid token cname zid
  read -rp "Host: " host
  read -rp "Email CF: " e; read -rp "Key CF: " k
  CF_EMAIL=$e; CF_KEY=$k
  acc=$(cf_api GET /accounts | jq1 "r[0]['id'] if r else ''"); [ -n "$acc" ] || { c_e "akun gagal"; return; }
  tname="slowdns-$host-$(date +%s)"
  out=$(cf_api POST "/accounts/$acc/cfd_tunnel" "{\"name\":\"$tname\",\"config_src\":\"cloudflare\"}" | jq1 "str(r['token'])+' '+str(r['id'])")
  token=$(echo "$out" | awk '{print $1}'); tid=$(echo "$out" | awk '{print $2}')
  [ -n "$tid" ] && [ "$tid" != "None" ] || { c_e "tunnel gagal"; return; }
  cf_api PUT "/accounts/$acc/cfd_tunnel/$tid/configurations" \
    "{\"config\":{\"ingress\":[{\"hostname\":\"$host\",\"service\":\"tcp://localhost:22\"},{\"service\":\"http_status:404\"}]}}" >/dev/null 2>&1 || true
  cname=$(cf_api GET "/accounts/$acc/cfd_tunnel/$tid" | jq1 "str(r.get('cname') or r.get('cfd_tunnel',{}).get('cname') or '$tid.cfargotunnel.com')")
  [ "$cname" = "None" ] && cname="$tid.cfargotunnel.com"
  zid=$(resolve_zone "$host") || { c_e "zone tak ditemukan"; return; }
  cf_upsert "$zid" CNAME "$host" "$cname" true
  if command -v cloudflared >/dev/null; then
    cloudflared service install "$token" >/dev/null 2>&1 || true
    mkdir -p /etc/cloudflared && printf '%s\n' "$token" >/etc/cloudflared/token && chmod 600 /etc/cloudflared/token
  fi
  systemctl enable --now cloudflared 2>/dev/null || true
  c_r "tunnel dibuat & cloudflared dijalankan"
}

restore_flow() {
  local b
  b=$(ls -d /root/mayling-backup-* 2>/dev/null | tail -1) || { c_e "tak ada backup"; return; }
  read -rp "Restore dasar dari $b ? [y/N] " a; [ "$a" = y ] || return
  cp -a "$b/sshd_config" /etc/ssh/sshd_config 2>/dev/null && sshd -t && systemctl reload ssh 2>/dev/null || true
  [ -f "$b/db.sqlite3" ] && cp -a "$b/db.sqlite3" /var/lib/marzban/db.sqlite3
  iptables-restore <"$b/iptables.v4" 2>/dev/null || true
  c_r "restore dasar selesai (restart Marzban manual bila perlu)"
}

menu() {
  while :; do
    echo; echo "===== SlowDNS Menu ====="
    echo "1) Install SlowDNS"; echo "2) Kelola user SSH"; echo "3) SSH key login"
    echo "4) Cloudflare Tunnel"; echo "5) Status"; echo "6) Hapus SlowDNS"
    echo "7) Restore backup"; echo "0) Keluar"
    read -rp "Pilih: " o
    case "$o" in
      1) install_flow; pause;;
      2) "$SCRIPTS/user.sh";;
      3) read -rp "Public key: " pk; do_sshkey "$pk"; pause;;
      4) open_tunnel; pause;;
      5) "$SCRIPTS/slowdns.sh" status_server; pause;;
      6) "$SCRIPTS/slowdns.sh" remove_server; pause;;
      7) restore_flow; pause;;
      0) break;;
      *) c_y "?";;
    esac
  done
}

root_only; menu
