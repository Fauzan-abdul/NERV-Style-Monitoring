#!/usr/bin/env bash
# ==========================================================
#  LINUXOPS MONITOR  //  NERV TACTICAL DISPLAY
#  Proyek Akhir Sistem Operasi (TIK103) - Pertemuan 15
#
#  Penggunaan : ./monitor.sh [cpu|mem|disk|svc|all|live|health|serve|deps|help]
#  Tanpa argumen akan membuka menu interaktif.
#  Log        : logs/monitor_YYYY-MM-DD.log (di samping skrip ini)
# ==========================================================

set -u

# ---------- Konfigurasi ----------
BASE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="${LOG_DIR:-$BASE_DIR/logs}"
# URL layanan yang dicek; ubah dengan: LINUXOPS_URL=http://127.0.0.1:8081/ ./monitor.sh all
URL="${LINUXOPS_URL:-http://127.0.0.1:8080/}"
HC_TIMEOUT=3     # batas waktu health-check (detik)
BAR_COUNT=30     # jumlah bar (2 kolom per bar)
LINE_WIDTH=72
# Interval refresh mode live (detik); ubah dengan: LIVE_INTERVAL=3
LIVE_INTERVAL=${LIVE_INTERVAL:-1.5}
SELF=${0##*/}

# Pecah URL menjadi host dan port
_hp=${URL#*://}; _hp=${_hp%%/*}
URL_HOST=${_hp%%:*}
if [[ $_hp == *:* ]]; then
  PORT=${_hp##*:}
elif [[ $URL == https://* ]]; then
  PORT=443
else
  PORT=80
fi
[[ $PORT =~ ^[0-9]+$ ]] || PORT=80
# Pengecekan port LISTEN hanya bermakna untuk layanan di host ini
IS_LOCAL=0
case $URL_HOST in 127.0.0.1|localhost) IS_LOCAL=1 ;; esac

# Membuat direktori log jika belum tersedia
mkdir -p "$LOG_DIR"

# ---------- Warna (gaya HUD Evangelion) ----------
if [[ ( -t 1 || -n "${FORCE_COLOR:-}" ) && -z "${NO_COLOR:-}" ]]; then
  USE_COLOR=1
  RED=$'\e[1;38;5;196m'   # judul / garis / status DOWN
  ORG=$'\e[1;38;5;208m'   # label / status WARNING
  WHT=$'\e[38;5;252m'     # nilai
  TEAL=$'\e[1;38;5;79m'   # status OK
  DIM=$'\e[38;5;238m'     # segmen bar kosong
  RST=$'\e[0m'
else
  USE_COLOR=0; RED=""; ORG=""; WHT=""; TEAL=""; DIM=""; RST=""
fi
# Gradasi teal -> biru untuk bar (truecolor jika didukung, 256 warna jika tidak)
GRAD=(86 85 79 80 74 38 32 33 27 26 21)
TRUECOLOR=0
[[ ${COLORTERM:-} == *truecolor* || ${COLORTERM:-} == *24bit* ]] && TRUECOLOR=1
# warna tiap bar dihitung sekali
BAR_COLORS=()
BAR_DIM=()
if (( USE_COLOR )); then
  for ((i = 0; i < BAR_COUNT; i++)); do
    if (( TRUECOLOR )); then
      r=$(( 96 + (40 - 96) * i / (BAR_COUNT - 1) ))
      g=$(( 208 + (80 - 208) * i / (BAR_COUNT - 1) ))
      b=$(( 190 + (240 - 190) * i / (BAR_COUNT - 1) ))
      printf -v "BAR_COLORS[$i]" '\e[38;2;%d;%d;%dm' "$r" "$g" "$b"
      printf -v "BAR_DIM[$i]" '\e[38;2;%d;%d;%dm' $(( r * 22 / 100 )) $(( g * 22 / 100 )) $(( b * 22 / 100 ))
    else
      printf -v "BAR_COLORS[$i]" '\e[38;5;%dm' "${GRAD[$(( i * ${#GRAD[@]} / BAR_COUNT ))]}"
    fi
  done
fi

# ---------- Helper tampilan ----------
hr() {
  local i
  printf '%s' "$RED"
  for ((i = 0; i < LINE_WIDTH; i++)); do printf '─'; done
  printf '%s\n' "$RST"
}

# Format angka persen per-sepuluh (mis. 343 -> 34.3)
fmt10() { printf '%d.%d' $(( $1 / 10 )) $(( $1 % 10 )); }

# Satu baris bar 'pil' (row 0=atas, 1=tengah, 2=bawah); argumen kedua = persen per-sepuluh (0..1000)
bar_row() {
  local row=$1 p10=$2 filled i out="" glyph
  (( p10 > 1000 )) && p10=1000
  (( p10 < 0 )) && p10=0
  filled=$(( (p10 * BAR_COUNT + 500) / 1000 ))
  case $row in 0) glyph="▄" ;; 1) glyph="█" ;; *) glyph="▀" ;; esac
  for ((i = 0; i < BAR_COUNT; i++)); do
    if (( i < filled )); then
      out+="${BAR_COLORS[i]:-}${glyph} "
    elif (( USE_COLOR )); then
      out+="${BAR_DIM[i]:-$DIM}${glyph} "
    elif (( row == 1 )); then
      out+="· "
    else
      out+="  "
    fi
  done
  printf '%s%s' "$out" "$RST"
}

# Status sumber daya dari persentase: NOMINAL < 60%, CAUTION 60-84%, CRITICAL >= 85%
status_text() {
  local p=$(( $1 / 10 ))
  if   (( p >= 85 )); then echo "CRITICAL"
  elif (( p >= 60 )); then echo "CAUTION"
  else echo "NOMINAL"; fi
}

status_colored() {
  local t; t=$(status_text "$1")
  case $t in
    CRITICAL) printf '%s%s%s' "$RED" "$t" "$RST" ;;
    CAUTION)  printf '%s%s%s' "$ORG" "$t" "$RST" ;;
    *)        printf '%s%s%s' "$WHT" "$t" "$RST" ;;
  esac
}

kv() { printf '%s%s%s %s%s%s' "$ORG" "$1" "$RST" "$WHT" "$2" "$RST"; }

section() { printf ' %s▌%s %s%s%s\n' "$RED" "$RST" "$ORG" "$1" "$RST"; }

# Mewarnai tabel dari stdin: baris pertama = header
table() {
  local first=1 l
  while IFS= read -r l; do
    if (( first )); then
      printf ' %s%s%s\n' "$ORG" "$l" "$RST"; first=0
    else
      printf ' %s%s%s\n' "$WHT" "$l" "$RST"
    fi
  done
}

# Satu blok SUBJECT (3 baris bar + 1 baris detail): nomor, kode, nama, persen per-sepuluh, detail, [label status berwarna]
subject() {
  local no=$1 code=$2 name=$3 p10=$4 detail=$5 label=${6:-}
  [[ -n $label ]] || label=$(status_colored "$p10")
  printf ' %sSUBJECT%s    %s\n' "$RED" "$RST" "$(bar_row 0 "$p10")"
  printf ' %s%-11s%s%s\n' "$RED" "$no" "$RST" "$(bar_row 1 "$p10")"
  printf ' %s%-11s%s%s\n' "$ORG" "$code" "$RST" "$(bar_row 2 "$p10")"
  printf '%12s%s%5s%%%s  %s' "" "$ORG" "$(fmt10 "$p10")" "$RST" "$label"
  printf '   %s%s %s%s\n' "$WHT" "$name" "$detail" "$RST"
}

# ---------- Port dan layanan HTTP ----------
# Apakah port TCP $1 berstatus LISTEN? Dibaca langsung dari /proc/net/tcp (0A = LISTEN), jadi tidak butuh ss.
port_listening() {
  local hex f files=()
  hex=$(printf '%04X' "$1")
  # hanya berkas yang ada: /proc/net/tcp6 tidak ada bila IPv6 nonaktif, dan awk akan berhenti dengan galat
  for f in /proc/net/tcp /proc/net/tcp6; do
    [[ -r $f ]] && files+=("$f")
  done
  (( ${#files[@]} )) || return 1
  awk -v p="$hex" '$4 == "0A" { n = split($2, a, ":"); if (toupper(a[n]) == p) f = 1 } END { exit !f }' "${files[@]}"
}

# Daftar port TCP LISTEN. Memakai ss -lnt; jika ss tidak ada, dibaca dari /proc/net/tcp.
listen_ports() {
  if command -v ss >/dev/null 2>&1; then
    ss -lnt
    return 0
  fi
  printf '%-8s %s\n' "State" "Local Address:Port"
  local f sl la rem st rest a p
  for f in /proc/net/tcp /proc/net/tcp6; do
    [[ -r $f ]] || continue
    while read -r sl la rem st rest; do
      [[ $st == 0A ]] || continue
      p=$(( 16#${la##*:} ))
      a=${la%:*}
      if (( ${#a} == 8 )); then
        printf '%-8s %d.%d.%d.%d:%d\n' LISTEN $((16#${a:6:2})) $((16#${a:4:2})) $((16#${a:2:2})) $((16#${a:0:2})) "$p"
      elif [[ $a == 00000000000000000000000000000000 ]]; then
        printf '%-8s [::]:%d\n' LISTEN "$p"
      elif [[ $a == 00000000000000000000000001000000 ]]; then
        printf '%-8s [::1]:%d\n' LISTEN "$p"
      else
        printf '%-8s [ipv6]:%d\n' LISTEN "$p"
      fi
    done < "$f"
  done
}

HEALTH="DOWN"; HEALTH_MSG=""; HTTP_CODE="-"; LATENCY_MS="-"; PORT_STATE="-"

# Health-check HTTP: OK bila HTTP 200, WARNING bila kode lain, DOWN bila tidak dapat terhubung.
# Tidak pernah membuat skrip berhenti: kegagalan hanya menjadi status.
health_check() {
  local out t whole frac
  HEALTH="DOWN"; HEALTH_MSG=""; HTTP_CODE="-"; LATENCY_MS="-"
  if (( IS_LOCAL )); then
    if port_listening "$PORT"; then PORT_STATE="LISTEN"; else PORT_STATE="TIDAK LISTEN"; fi
  else
    PORT_STATE="remote"
  fi
  if ! command -v curl >/dev/null 2>&1; then
    HEALTH="UNKNOWN"; HEALTH_MSG="curl tidak tersedia"
    return 0
  fi
  if out=$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code} %{time_total}' \
        --connect-timeout 2 --max-time "$HC_TIMEOUT" "$URL" 2>/dev/null); then
    HTTP_CODE=${out%% *}
    t=${out##* }; t=${t/,/.}
    whole=${t%.*}; frac=${t#*.}000000; frac=${frac:0:6}
    LATENCY_MS=$(( 10#$whole * 1000 + 10#$frac / 1000 ))
    HEALTH_MSG="HTTP $HTTP_CODE"
    if [[ $HTTP_CODE == 200 ]]; then HEALTH="OK"; else HEALTH="WARNING"; fi
  else
    HEALTH="DOWN"; HEALTH_MSG="tidak dapat terhubung"
  fi
}

# Baris status seperti pada modul: "STATUS: OK (HTTP 200)"
status_line() { printf 'STATUS: %s (%s)' "$HEALTH" "$HEALTH_MSG"; }

hcol() {
  case $HEALTH in
    OK)      printf '%s' "$TEAL" ;;
    WARNING) printf '%s' "$ORG" ;;
    DOWN)    printf '%s' "$RED" ;;
    *)       printf '%s' "$DIM" ;;
  esac
}

# Bar layanan = ketersediaan: OK 100%, WARNING 50%, DOWN 0%
health_p10() {
  case $HEALTH in
    OK)      echo 1000 ;;
    WARNING) echo 500 ;;
    *)       echo 0 ;;
  esac
}

# ---------- Pengumpulan data ----------
# Mode live memakai selisih dari frame sebelumnya (tanpa sleep), jadi tidak memblokir
LIVE_MODE=0
PREV_T=""; PREV_I=""
cpu_sample() {
  local u n s i io irq sirq st t1 t2 i1 i2 dt di
  read -r _ u n s i io irq sirq st _ < /proc/stat
  t2=$(( u + n + s + i + io + irq + sirq + st )); i2=$(( i + io ))
  if [[ -n $PREV_T ]]; then
    t1=$PREV_T; i1=$PREV_I
  else
    t1=$t2; i1=$i2
    sleep 0.5
    read -r _ u n s i io irq sirq st _ < /proc/stat
    t2=$(( u + n + s + i + io + irq + sirq + st )); i2=$(( i + io ))
  fi
  dt=$(( t2 - t1 )); di=$(( i2 - i1 ))
  if (( dt > 0 )); then CPU10=$(( 1000 * (dt - di) / dt )); else CPU10=0; fi
  if (( LIVE_MODE )); then PREV_T=$t2; PREV_I=$i2; fi
  CPU_CORES=${CPU_CORES:-$(nproc 2>/dev/null || echo 1)}
}

mem_sample() {
  local total avail
  total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
  avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
  MEM_TOTAL_MB=$(( total / 1024 ))
  MEM_USED_MB=$(( (total - avail) / 1024 ))
  MEM10=$(( 1000 * (total - avail) / total ))
}

disk_sample() {
  read -r DISK_SIZE DISK_USED DISK_AVAIL DISK_PCT < <(df -P -h / | awk 'NR==2{print $2, $3, $4, $5}')
  DISK10=$(( ${DISK_PCT%\%} * 10 ))
}

# collect <scope>: health-check hanya dijalankan untuk scope svc dan all
collect() {
  local scope=${1:-all}
  HOST=$(hostname)
  KERNEL=$(uname -srm)
  NOW=$(date '+%Y-%m-%d %H:%M:%S')
  UPTIME_P=$(uptime -p 2>/dev/null || uptime)
  LOAD=$(cut -d' ' -f1-3 /proc/loadavg)
  PROCS=$(ps -e --no-headers | wc -l)
  cpu_sample
  mem_sample
  disk_sample
  if [[ $scope == all || $scope == svc ]]; then health_check; fi
}

# ---------- Tampilan ----------
show_header() {
  hr
  printf ' %sLINUXOPS MONITOR :: SYSTEM RESOURCE LEVEL%s\n' "$RED" "$RST"
  printf ' '; kv "HOSTNAME" "$HOST"; printf '    '; kv "TIME" "$NOW"; printf '\n'
  printf ' '; kv "KERNEL" "$KERNEL"; printf '\n'
  printf ' '; kv "ELAPSED" "$UPTIME_P"; printf '    '
  kv "PROCESSES" "$PROCS"; printf '    '; kv "LOAD" "$LOAD"; printf '\n'
  # Pada scope all, status layanan juga diringkas di header supaya tetap terlihat di terminal kecil (mode live)
  if [[ ${1:-} == all ]]; then
    printf ' %sSERVICE%s %s%s%s  %s%s:%s  %s  %s%s\n' "$ORG" "$RST" "$(hcol)" "$HEALTH" "$RST" \
      "$WHT" "$URL_HOST" "$PORT" "$HEALTH_MSG" "$PORT_STATE" "$RST"
  fi
  hr
  printf '%s%12s%-14s%-15s%-14s%-13s%s%s\n' "$DIM" "" 0 25 50 75 100 "$RST"
}

sub_cpu()  { subject 00 "FIRST .C"  "CPU"    "$CPU10"  "${CPU_CORES} core   load $LOAD"; }
sub_mem()  { subject 01 "THIRD .C"  "MEMORY" "$MEM10"  "${MEM_USED_MB} MB / ${MEM_TOTAL_MB} MB"; }
sub_disk() { subject 02 "SECOND .C" "DISK /" "$DISK10" "${DISK_USED} / ${DISK_SIZE}  (free ${DISK_AVAIL})"; }
sub_svc() {
  local d="${URL_HOST}:${PORT}  ${HEALTH_MSG}  ${PORT_STATE}"
  [[ $LATENCY_MS == - ]] || d+="  ${LATENCY_MS} ms"
  subject 03 "FOURTH .C" "SERVICE" "$(health_p10)" "$d" "$(hcol)$HEALTH$RST"
}

det_cpu() {
  section "TOP 5 PROCESSES BY CPU"
  ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 6 | table
}
det_mem() {
  section "MEMORY  (free -h)"
  free -h | table
}
det_disk() {
  section "SEMUA FILESYSTEM  (df -h)"
  df -h | table
}
det_svc() {
  local how="/proc/net/tcp"
  command -v ss >/dev/null 2>&1 && how="ss -lnt"
  section "LAYANAN HTTP LOKAL  (curl health-check)"
  printf ' '; kv "URL" "$URL"; printf '    '; kv "PORT" "$PORT ($PORT_STATE)"; printf '\n'
  printf ' %s%s%s\n' "$(hcol)" "$(status_line)" "$RST"
  echo
  section "PORT TCP LISTEN  ($how)"
  listen_ports | head -n 12 | table
}

log_file() { printf '%s/monitor_%s.log' "$LOG_DIR" "$(date +%F)"; }

write_log() {
  local scope=$1 ts logfile
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  logfile=$(log_file)
  {
    echo "=== $(date '+%F %T %Z')  [$scope] ==="
    echo "[Host] $HOST"
    echo "[Kernel] $KERNEL"
    echo "[Beban sistem] $UPTIME_P ; load $LOAD ; proses $PROCS"
    echo "[Ringkasan] CPU=$(fmt10 "$CPU10")% [$(status_text "$CPU10")] MEM=$(fmt10 "$MEM10")% [$(status_text "$MEM10")] (${MEM_USED_MB}MB/${MEM_TOTAL_MB}MB) DISK=${DISK_PCT} [$(status_text "$DISK10")] (${DISK_USED}/${DISK_SIZE})"
    if [[ $scope == mem || $scope == all ]]; then
      echo "[Memori]"
      free -h
    fi
    if [[ $scope == disk || $scope == all ]]; then
      echo "[Penyimpanan proyek]"
      df -h "$BASE_DIR"
      echo "[Semua filesystem]"
      df -h
    fi
    if [[ $scope == svc || $scope == all ]]; then
      echo "[Port TCP LISTEN]"
      listen_ports | head -n 12
    fi
    if [[ $scope == cpu || $scope == all ]]; then
      echo "[5 proses CPU teratas]"
      ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 6
    fi
    if [[ $scope == svc || $scope == all ]]; then
      echo "[HTTP health-check] URL=$URL PORT=$PORT ($PORT_STATE)"
      status_line; echo
    fi
  } | sed "s/^/[$ts] /" >> "$logfile"
  echo >> "$logfile"
}

# Menampilkan satu layar penuh (tanpa mengumpulkan data)
render_scope() {
  local scope=$1
  show_header "$scope"
  case $scope in
    cpu)  sub_cpu;  echo; det_cpu ;;
    mem)  sub_mem;  echo; det_mem ;;
    disk) sub_disk; echo; det_disk ;;
    svc)  sub_svc;  echo; det_svc ;;
    all)
      sub_cpu; echo; sub_mem; echo; sub_disk; echo; sub_svc; echo
      det_cpu; echo; det_svc; echo; det_mem; echo; det_disk ;;
  esac
  hr
}

# run_scope <cpu|mem|disk|svc|all> [simpan_log: 1|0]
run_scope() {
  local scope=$1 dolog=${2:-1}
  collect "$scope"
  render_scope "$scope"
  if (( dolog )); then
    write_log "$scope"
    printf ' %sLOG TERSIMPAN%s %s%s%s\n' "$ORG" "$RST" "$WHT" "$(log_file)" "$RST"
  fi
}

# Mode live tanpa flicker:
#  - data dikumpulkan LEBIH DULU, lalu seluruh frame dirender ke memori
#  - frame digambar sekali jalan di posisi (0,0); tiap baris dihapus sisanya (\e[K)
#    sehingga layar tidak pernah kosong (tidak ada 'clear' tiap frame)
#  - layar alternatif + kursor disembunyikan + auto-wrap dimatikan, dipulihkan saat keluar
#  - frame dipotong sesuai tinggi terminal supaya tidak scroll
live() {
  local rows frame hint out
  trap ':' INT
  hint=$(printf ' %sLIVE MODE - tekan Ctrl+C untuk berhenti%s' "$DIM" "$RST")
  (
    cleanup() { printf '\e[?7h\e[?25h\e[?1049l'; }
    trap cleanup EXIT
    trap 'exit 0' INT TERM
    LIVE_MODE=1
    collect all                               # sampel pertama SEBELUM pindah layar
    printf '\e[?1049h\e[?25l\e[?7l\e[2J'
    while true; do
      rows=$(tput lines 2>/dev/null || echo 40)
      frame=$(render_scope all)               # susun seluruh frame lebih dulu
      # potong sesuai tinggi layar, tetapi petunjuk selalu jadi baris terakhir
      out=$( { printf '%s\n' "$frame" | head -n $(( rows - 2 )); printf '%s\n' "$hint"; } | sed $'s/$/\e[K/' )
      printf '\e[H%s\e[J' "$out"
      sleep "$LIVE_INTERVAL"
      collect all                             # data frame berikutnya, baru digambar bila siap
    done
  )
  trap - INT
}

# ---------- Perintah tambahan ----------
# health: cek satu kali, cetak satu baris, catat ke log. Kode keluar: 0=OK, 1=WARNING, 2=DOWN, 3=UNKNOWN
cmd_health() {
  health_check
  printf '%s%s%s\n' "$(hcol)" "$(status_line)" "$RST"
  printf '[%s] %s  URL=%s\n' "$(date '+%F %T')" "$(status_line)" "$URL" >> "$(log_file)"
  case $HEALTH in
    OK)      return 0 ;;
    WARNING) return 1 ;;
    DOWN)    return 2 ;;
    *)       return 3 ;;
  esac
}

# serve: menyalakan server HTTP lokal (hanya 127.0.0.1) dari folder site/. Hentikan dengan Ctrl+C.
cmd_serve() {
  if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 tidak tersedia; server tidak dapat dijalankan." >&2
    return 1
  fi
  if port_listening "$PORT"; then
    echo "Port $PORT sudah dipakai. Pilih port lain, mis.: LINUXOPS_URL=http://127.0.0.1:8081/ ./$SELF serve" >&2
    return 1
  fi
  mkdir -p "$BASE_DIR/site"
  if [[ ! -f $BASE_DIR/site/index.html ]]; then
    cat > "$BASE_DIR/site/index.html" <<'HTML'
<!doctype html>
<html lang="id">
<head><meta charset="utf-8"><title>LinuxOps 15</title></head>
<body><h1>LinuxOps Project</h1><p>Server HTTP lokal aktif.</p></body>
</html>
HTML
  fi
  echo "Server HTTP lokal: http://127.0.0.1:$PORT/  (Ctrl+C untuk berhenti)"
  exec python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$BASE_DIR/site"
}

# deps: periksa perintah yang dibutuhkan
cmd_deps() {
  local c note
  section "KETERSEDIAAN PERINTAH"
  for c in ps free df uptime hostname curl ss python3; do
    case $c in
      curl)    note="health-check HTTP" ;;
      ss)      note="daftar port; jika tidak ada dipakai /proc/net/tcp" ;;
      python3) note="perintah serve (server HTTP lokal)" ;;
      *)       note="wajib" ;;
    esac
    if command -v "$c" >/dev/null 2>&1; then
      printf ' %s%-9s%s %s%-11s%s %s\n' "$ORG" "$c" "$RST" "$TEAL" "ADA" "$RST" "$note"
    else
      printf ' %s%-9s%s %s%-11s%s %s\n' "$ORG" "$c" "$RST" "$RED" "TIDAK ADA" "$RST" "$note"
    fi
  done
}

menu() {
  local choice
  while true; do
    clear 2>/dev/null
    hr
    printf ' %sNERV // LINUXOPS MONITOR%s\n' "$RED" "$RST"
    hr
    printf ' %s[1]%s SUBJECT 00 :: CPU & proses\n'  "$ORG" "$RST"
    printf ' %s[2]%s SUBJECT 01 :: Memori\n'                 "$ORG" "$RST"
    printf ' %s[3]%s SUBJECT 02 :: Disk\n'                             "$ORG" "$RST"
    printf ' %s[4]%s SUBJECT 03 :: Layanan HTTP & port\n' "$ORG" "$RST"
    printf ' %s[5]%s Semua subject\n'                  "$ORG" "$RST"
    printf ' %s[6]%s Live mode (refresh otomatis)\n' "$ORG" "$RST"
    printf ' %s[0]%s Keluar\n'                                 "$ORG" "$RST"
    hr
    printf ' %sPILIH >%s ' "$RED" "$RST"
    read -r choice || break
    case $choice in
      1) clear 2>/dev/null; run_scope cpu ;;
      2) clear 2>/dev/null; run_scope mem ;;
      3) clear 2>/dev/null; run_scope disk ;;
      4) clear 2>/dev/null; run_scope svc ;;
      5) clear 2>/dev/null; run_scope all ;;
      6) live; continue ;;
      0|q|Q) echo " MAGI SYSTEM DISCONNECTED."; break ;;
      *) echo " Pilihan tidak valid."; sleep 1; continue ;;
    esac
    printf '\n %sTekan Enter untuk kembali ke menu...%s' "$DIM" "$RST"
    read -r _ || break
  done
}

usage() {
  cat <<EOF
LinuxOps Monitor - edisi NERV

Penggunaan: ./$SELF [perintah]

  (kosong)   menu interaktif
  cpu        monitoring CPU + 5 proses teratas
  mem        monitoring memori
  disk       monitoring disk (semua filesystem)
  svc        layanan HTTP: health-check + port TCP LISTEN
  all        semua monitoring sekaligus
  live       tampilan live (Ctrl+C untuk berhenti)
  health     cek layanan satu kali; kode keluar 0=OK 1=WARNING 2=DOWN 3=UNKNOWN
  serve      nyalakan server HTTP lokal 127.0.0.1 dari folder site/
  deps       periksa perintah yang dibutuhkan
  help       bantuan ini

Variabel opsional:
  LINUXOPS_URL=url   alamat yang dicek (bawaan http://127.0.0.1:8080/)
  LOG_DIR=path       ganti direktori log (bawaan: logs/ di samping skrip)
  LIVE_INTERVAL=n    detik antar refresh mode live (bawaan 1.5)
  NO_COLOR=1         matikan warna
  FORCE_COLOR=1      paksa warna (mis. saat output di-pipe)
EOF
}

case "${1:-menu}" in
  cpu|mem|disk|svc|all) run_scope "$1" ;;
  live)                 live ;;
  health)               cmd_health; exit $? ;;
  serve)                cmd_serve; exit $? ;;
  deps)                 cmd_deps ;;
  menu)                 menu ;;
  help|-h|--help)       usage ;;
  *)                    usage; exit 1 ;;
esac
