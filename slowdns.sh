#!/bin/bash
# slowdns.sh - SlowDNS (dnstt) di CONTAINER Docker, terhubung ke sshd sidecar.
# Host tetap bersih: tanpa binary/user/systemd di host. Hanya: dir kunci+config,
# dua container, satu bridge network, dan satu aturan iptables utk sshd.
# Prasyarat: NS <BASE_NS> -> ns.<host> (dibuat install.sh).
set -euo pipefail

ETC=/etc/dnstt
IMG=alpine:3.20
NET=mayling-slowdns
CNAME_CT=dnstt
SSHD_CT=dnstt-sshd
PUB_URL="https://dnstt.network/dnstt-server-linux-amd64"
UFW_TUNNEL_COMMENT="slowdns-tunnel"

c_r() { printf '\e[32m%s\e[0m\n' "$*"; }
c_y() { printf '\e[33m%s\e[0m\n' "$*"; }
c_e() { printf '\e[31m%s\e[0m\n' "$*"; }
pause() { read -rp "Tekan Enter..." _; }
root_only() { [ "$(id -u)" = 0 ] || { c_e "root saja"; exit 1; }; }

conf_get() { grep -E "^$1=" "$ETC/config" 2>/dev/null | tail -1 | cut -d= -f2-; }
dns_addr() { local ip; ip=$(conf_get IPV4); [ -n "$ip" ] || { c_e "IP belum di-set"; exit 1; }; echo "$ip:53"; }
ns_domain() { local h b; h=$(conf_get HOST); b=$(conf_get BASE); [ -n "$h" ] && [ -n "$b" ] || { c_e "domain belum di-set"; exit 1; }; echo "$b.$h"; }
target() { echo "$(conf_get SSH_USER)@$(conf_get HOST):$(conf_get SSH_PORT)"; }
save_txt() {
  cat >"$ETC/txt.public" <<EOF
# Tempel sebagai record TXT bernama <NS> (isi 1:1)
dnstt.pubkey=$(cat "$ETC/slowdns.pub")
dnstt.ns=$(ns_domain)
dnstt.dns=$(dns_addr)
EOF
  chmod 644 "$ETC/txt.public"
}

firewall_open() {
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 53/udp comment "$UFW_TUNNEL_COMMENT" >/dev/null 2>&1 || true
  fi
  iptables -C INPUT -p tcp -s 172.16.77.0/24 --dport "$(conf_get SSH_PORT)" -j ACCEPT 2>/dev/null \
    || iptables -I INPUT -p tcp -s 172.16.77.0/24 --dport "$(conf_get SSH_PORT)" -j ACCEPT
}

firewall_close() {
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw delete allow 53/udp >/dev/null 2>&1 || true
  fi
  while iptables -C INPUT -p tcp -s 172.16.77.0/24 --dport "$(conf_get SSH_PORT)" -j ACCEPT 2>/dev/null; do
    iptables -D INPUT -p tcp -s 172.16.77.0/24 --dport "$(conf_get SSH_PORT)" -j ACCEPT
  done
}

make_sshd_container() {
  local port; port=$(conf_get SSH_PORT)
  docker rm -f "$SSHD_CT" >/dev/null 2>&1 || true
  docker run -d --name "$SSHD_CT" --restart=always --network "$NET" --ip 172.16.77.2 \
    -v /etc/passwd:/etc/passwd:ro \
    -v /etc/shadow:/etc/shadow:ro \
    -v /etc/group:/etc/group:ro \
    -v /root/.ssh:/root/.ssh:ro \
    -v /home:/home \
    alpine:3.20 sh -c "apk add --no-cache openssh-server bash >/dev/null 2>&1; \
      ssh-keygen -A >/dev/null 2>&1; \
      printf 'Port $port\nPasswordAuthentication yes\nPubkeyAuthentication yes\nPermitRootLogin yes\nUseDNS no\n' > /etc/ssh/sshd_config; \
      exec /usr/sbin/sshd -D -e -f /etc/ssh/sshd_config"
}

install_server() {
  root_only
  [ "$(uname -m)" = x86_64 ] || { c_e "binary hanya amd64"; return; }
  command -v docker >/dev/null || { c_e "docker belum ada"; return; }
  [ -s "$ETC/config" ] || { c_e "config belum ada (jalankan lewat install.sh)"; return; }
  [ -s "$ETC/slowdns.key" ] && { c_y "sudah terpasang"; return; }
  mkdir -p "$ETC"; chmod 700 "$ETC"
  echo "[1/6] unduh binary"; curl -fsSL "$PUB_URL" -o "$ETC/dnstt-server"; chmod 755 "$ETC/dnstt-server"
  echo "[2/6] kunci"; "$ETC/dnstt-server" -gen-key -privkey-file "$ETC/slowdns.key" -pubkey-file "$ETC/slowdns.pub"; chmod 600 "$ETC/slowdns.key"
  echo "[3/6] parameter (dari config)"
  local port mtu; port=$(conf_get SSH_PORT); mtu=$(conf_get MTU)
  save_txt
  echo "[4/6] jaringan + sshd container"
  docker network inspect "$NET" >/dev/null 2>&1 || docker network create --subnet 172.16.77.0/24 "$NET"
  make_sshd_container
  echo "[5/6] dnstt container"
  docker rm -f "$CNAME_CT" >/dev/null 2>&1 || true
  docker run -d --name "$CNAME_CT" --restart=always --network "$NET" \
    -p 53:5300/udp \
    -v "$ETC:/etc/dnstt:ro" \
    --entrypoint /etc/dnstt/dnstt-server "$IMG" \
    -udp :5300 -privkey-file /etc/dnstt/slowdns.key -mtu "$mtu" "$(ns_domain)" "$SSHD_CT:$port"
  firewall_open
  sleep 2
  if [ "$(docker inspect -f '{{.State.Running}}' "$CNAME_CT" 2>/dev/null)" = true ] && [ "$(docker inspect -f '{{.State.Running}}' "$SSHD_CT" 2>/dev/null)" = true ]; then
    c_r "OK SlowDNS (container) aktif"
  else
    c_e "container gagal start; logs:"; docker logs "$CNAME_CT" 2>&1 | tail -3; docker logs "$SSHD_CT" 2>&1 | tail -3
  fi
  show_info
}

remove_server() {
  root_only
  firewall_close
  docker rm -f "$CNAME_CT" "$SSHD_CT" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$ETC"
  c_r "OK dihapus (Marzban & user host tetap)"
}

regen_key() {
  root_only
  [ -s "$ETC/slowdns.key" ] || { c_e "belum install"; return; }
  docker stop "$CNAME_CT" >/dev/null 2>&1 || true
  "$ETC/dnstt-server" -gen-key -privkey-file "$ETC/slowdns.key" -pubkey-file "$ETC/slowdns.pub"
  chmod 600 "$ETC/slowdns.key"; save_txt
  docker start "$CNAME_CT" >/dev/null 2>&1 || true
  c_r "OK kunci baru (update di app!)"; show_info
}

status_server() {
  root_only
  docker ps --filter "name=$CNAME_CT" --filter "name=$SSHD_CT" --format '{{.Names}} {{.Status}}' 2>/dev/null
  echo "publish 53/udp:"; docker port "$CNAME_CT" 2>/dev/null || c_y "tak ada"
}

show_info() {
  root_only; [ -s "$ETC/txt.public" ] || { c_e "belum install"; return; }
  echo; c_r "===== SALIN KE APP (record TXT <NS>) ====="; cat "$ETC/txt.public"
  echo; c_y "===== value app ====="
  echo "  DNS  : $(dns_addr)"; echo "  NS   : $(ns_domain)"
  echo "  Pubkey: $(cat "$ETC/slowdns.pub")"; echo "  SSH  : $(target)"
}

menu() {
  while :; do
    echo; echo "--- SlowDNS (docker) ---"
    echo "1) Install"; echo "2) Info"; echo "3) Regenerate kunci"; echo "4) Status"; echo "5) Hapus"; echo "0) Kembali"
    read -rp "Pilih: " o
    case "$o" in 1) install_server; pause;; 2) show_info; pause;; 3) regen_key; pause;; 4) status_server; pause;; 5) remove_server; pause;; 0) break;; *) c_y "?";; esac
  done
}

[ "${1:-}" ] && { "$@"; exit 0; }
root_only; menu
