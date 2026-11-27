# mayling-slowdns

Tambah **SlowDNS (dnstt)** + menu kelola user SSH di VPS Marzban. SlowDNS berjalan di **container Docker**, sshd di-sidecar container, jadi **host tetap bersih** dan Marzban tak terganggu. Pola output kompatibel aplikasi mobile (NS subdomain, `DNS:port`, public key ala `id-biz`).

## Butuh
- VPS Debian 12 root, Docker + Marzban/MarLing aktif.
- Domain di Cloudflare + **Global API Key** (NS delegation otomatis).

## Pasang
```bash
apt-get update && apt-get install -y curl && \
curl -fsSL https://raw.githubusercontent.com/sodekah027/mayling-slowdns/main/install.sh -o /root/mayling.sh && \
chmod +x /root/mayling.sh && /root/mayling.sh
```
Buat user SSH dulu (menu 2), lalu Install (1).

## Cara kerja container
- `dnstt-server` (alpine) publish `53/udp` -> `5300`, kunci read-only dari `/etc/dnstt`.
- `sshd` (alpine sidecar, IP tetap 172.16.77.2) baca `/etc/ssh`,`/root/.ssh`,`/home` host.
- `iptables`: 1 aturan izinkan 172.16.77.0/24 -> sshd, + `ufw allow 53/udp`.

## Menu
1 Install | 2 Kelola user (add+expired,list,hapus) | 3 SSH key | 4 Cloudflare Tunnel | 5 Status | 6 Hapus | 7 Restore

## Produksi
Backup otomatis `/root/mayling-backup-*`; `sshd -t` sebelum reload; Marzban tak disentuh.
