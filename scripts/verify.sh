#!/bin/bash
# Doğrulama testi: bilinen boyutta dosyalar indirir ve uygulamanın kaydettiklerini
# hem indirilen gerçek bayt sayısıyla hem de macOS çekirdeğinin kendi Wi-Fi
# sayaçlarıyla (netstat) karşılaştırır. Toplam ~52 MB indirir.
set -euo pipefail

DATA="$HOME/Library/Application Support/WiFiKullanim/usage.json"
IFACE="${IFACE:-en0}"
URL="https://speed.cloudflare.com/__down?bytes="

pgrep -x WiFiKullanim >/dev/null || { echo "Wi-Fi Kullanımı çalışmıyor, önce uygulamayı açın."; exit 1; }

WORK="$(cd "$(mktemp -d)" && pwd -P)"  # resolved path, as the app sees it
trap 'rm -rf "$WORK"' EXIT
# Ayrı adlı curl kopyaları: her test uygulamada kendi satırında görünür.
# macOS refuses to run a copied system binary under Apple's signature, so re-sign it locally.
for name in test-uzun test-kisa test-kapat; do
  cp /usr/bin/curl "$WORK/$name"
  codesign --force --sign - "$WORK/$name" 2>/dev/null
done

kernel_bytes() {
  netstat -ib -I "$IFACE" | awk '$3 ~ /^<Link/ { print $7 + $10; exit }'
}

# Uygulama verileri 2 dakikada bir diske yazar; tutarlı ölçüm için bir sonraki kaydı bekle.
wait_for_save() {
  local before
  before=$(stat -f %m "$DATA")
  for _ in $(seq 1 300); do
    [ "$(stat -f %m "$DATA")" != "$before" ] && return 0
    perl -e 'select(undef, undef, undef, 0.5)'
  done
  echo "Uygulama 150 sn içinde veri kaydetmedi."; exit 1
}

app_numbers() {
  python3 -I - "$DATA" "$WORK" <<'EOF'
import json, sys, datetime
data = json.load(open(sys.argv[1]))
work = sys.argv[2]
today = datetime.date.today().isoformat()
total = 0
apps = {"test-uzun": 0, "test-kisa": 0, "test-kapat": 0}
for network in data["days"].get(today, {}).values():
    total += network["total"]["rx"] + network["total"]["tx"]
    for key, app in network["apps"].items():
        for name in apps:
            # "name:" when the process exited before the app could look up its path
            if key in (f"{work}/{name}", f"name:{name}"):
                apps[name] += app["usage"]["rx"] + app["usage"]["tx"]
print(total, apps["test-uzun"], apps["test-kisa"], apps["test-kapat"])
EOF
}

download() { # <binary> <bytes> [extra curl args] -> prints bytes received
  "$WORK/$1" -s -o /dev/null -w "%{size_download}\n" "${@:3}" "$URL$2"
}

echo "Uygulamanın bir sonraki kaydı bekleniyor…"
wait_for_save
read -r app0 base_long base_short base_close <<<"$(app_numbers)"
kernel0=$(kernel_bytes)

echo "1/3 Tek uzun indirme (20 MB)…"
got_long=$(download test-uzun 20000000)

echo "2/3 Sekiz kısa ömürlü işlem (8 × 2 MB)…"
got_short=0
for _ in $(seq 8); do got_short=$((got_short + $(download test-kisa 2000000))); done

echo "3/3 Tek işlem, her biri kapanan sekiz bağlantı (8 × 2 MB, tarayıcı benzeri)…"
transfers=()
for _ in $(seq 8); do transfers+=(-o /dev/null "${URL}2000000"); done
got_close=$("$WORK/test-kapat" -s -H "Connection: close" -w "%{size_download}\n" "${transfers[@]}" | paste -sd+ - | bc)

echo "Sonuçların kaydedilmesi bekleniyor…"
perl -e 'select(undef, undef, undef, 2.5)'
wait_for_save
read -r app1 app_long app_short app_close <<<"$(app_numbers)"
kernel1=$(kernel_bytes)

python3 -I - "$got_long" "$((app_long - base_long))" "$got_short" "$((app_short - base_short))" \
  "$got_close" "$((app_close - base_close))" \
  "$((kernel1 - kernel0))" "$((app1 - app0))" <<'EOF'
import sys
v = [int(x) for x in sys.argv[1:]]
def mb(b): return f"{b / 1e6:8.2f} MB"
def diff(ref, got): return f"{(got - ref) / ref * 100:+6.1f}%" if ref else "   -"
print()
print(f"{'Test':<40}{'Gerçek':>12}{'Uygulama':>12}{'Fark':>9}")
for label, ref, got in [("Tek uzun indirme", v[0], v[1]),
                        ("Kısa ömürlü işlemler", v[2], v[3]),
                        ("Kapanan bağlantılar (tarayıcı benzeri)", v[4], v[5]),
                        ("Wi-Fi toplamı (çekirdek sayacı)", v[6], v[7])]:
    print(f"{label:<40}{mb(ref):>12}{mb(got):>12}{diff(ref, got):>9}")
print()
print("Uygulama satırları TCP/TLS veri baytlarını sayar (indirilen dosyadan biraz fazladır).")
print("Toplam, Wi-Fi kartının ham sayacıdır ve IP/TCP başlıklarını da içerir.")
EOF
