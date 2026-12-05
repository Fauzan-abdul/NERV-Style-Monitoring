# LinuxOps Monitor

Proyek akhir **Sistem Operasi (TIK103), Pertemuan 15**, opsi A: monitoring proses, memori, dan disk dengan Bash, ditambah layanan HTTP lokal, log harian, dan health-check. Tampilan terminal bergaya HUD NERV.

> Edisi bahasa Inggris: `monitor_en.sh` (logika identik, hanya teks yang berbeda).

## Fitur

- **CPU** dari selisih dua pembacaan `/proc/stat`, ditambah 5 proses teratas (`ps`).
- **Memori** dari `/proc/meminfo` dan `free`.
- **Disk** dari `df`.
- **Jaringan**: port TCP berstatus LISTEN lewat `ss`, atau `/proc/net/tcp` jika `ss` tidak ada.
- **Health-check HTTP** dengan `curl`. Status: `OK`, `WARNING`, `DOWN`, `UNKNOWN`.
- **Log harian** `logs/monitor_YYYY-MM-DD.log`, setiap baris berawalan timestamp.
- **Mode live** tanpa kedip (frame disusun di memori lalu digambar sekali).
- **Server lokal** `serve` untuk bahan uji.

## Prasyarat

| Perintah | Fungsi | Wajib |
|---|---|---|
| `bash` 4+ | menjalankan skrip | ya |
| `ps`, `free`, `df`, `uptime`, `hostname` | data sistem | ya |
| `curl` | health-check | tidak (tanpa curl status `UNKNOWN`) |
| `ss` | daftar port | tidak (diganti `/proc/net/tcp`) |
| `python3` | perintah `serve` | hanya untuk `serve` |

Cek otomatis: `./monitor.sh deps`.

## Cara menjalankan

```bash
mkdir -p ~/linuxops15 && cd ~/linuxops15
chmod +x monitor.sh

# Terminal A: nyalakan server lokal (http://127.0.0.1:8080/)
./monitor.sh serve

# Terminal B: pakai monitor
./monitor.sh deps      # cek prasyarat
./monitor.sh all       # CPU + memori + disk + layanan
./monitor.sh health    # cek layanan sekali, ada kode keluar
./monitor.sh live      # tampilan live
./monitor.sh           # menu interaktif
```

## Cara menghentikan

- Server `serve` dan mode `live`: tekan **Ctrl+C**.
- Menu interaktif: pilih **0**.

## Perintah

| Perintah | Keterangan |
|---|---|
| *(kosong)* | menu interaktif |
| `cpu` / `mem` / `disk` | monitoring per sumber daya |
| `svc` | health-check dan port TCP LISTEN |
| `all` | semua sekaligus |
| `live` | tampilan live |
| `health` | cek satu kali, kode keluar 0=OK 1=WARNING 2=DOWN 3=UNKNOWN |
| `serve` | server HTTP lokal dari folder `site/` |
| `deps` | periksa perintah yang dibutuhkan |
| `help` | bantuan |

## Variabel lingkungan

| Variabel | Bawaan | Fungsi |
|---|---|---|
| `LINUXOPS_URL` | `http://127.0.0.1:8080/` | alamat yang dicek |
| `LOG_DIR` | `logs/` di samping skrip | folder log |
| `LIVE_INTERVAL` | `1.5` | detik antar refresh mode live |
| `NO_COLOR` | – | `1` mematikan warna |
| `FORCE_COLOR` | – | `1` memaksa warna (mis. saat di-pipe) |

Contoh: `LINUXOPS_URL=http://127.0.0.1:9000/ ./monitor.sh health`

## Membaca hasil

Status sumber daya: **NOMINAL** di bawah 60%, **CAUTION** 60–84%, **CRITICAL** 85% ke atas.
Bar layanan menunjukkan ketersediaan: OK = 100%, WARNING = 50%, DOWN = 0%.

| Status layanan | Arti | Kode keluar |
|---|---|---|
| OK | HTTP 200 | 0 |
| WARNING | kode HTTP selain 200 | 1 |
| DOWN | tidak dapat terhubung | 2 |
| UNKNOWN | `curl` tidak tersedia | 3 |

## Struktur folder

```
linuxops15/
├── monitor.sh        # versi Indonesia
├── monitor_en.sh     # versi Inggris
├── site/index.html   # halaman uji (dibuat otomatis oleh serve)
├── logs/             # log harian (dibuat otomatis)
├── README.md
├── tests/test_matrix.md
├── evidence/         # screenshot dan log pengujian
└── docs/
```

## Pengujian

Detail ada di `tests/test_matrix.md`. Ringkasnya:

| ID | Langkah | Harapan |
|---|---|---|
| T01 | server hidup, `curl -I` ke port 8080 | HTTP 200, `STATUS: OK (HTTP 200)` |
| T02 | `monitor.sh` dijalankan dua kali | log bertambah dua entri |
| T03 | server dimatikan (Ctrl+C), jalankan monitor | `STATUS: DOWN`, skrip tidak crash |
| T04 | server dinyalakan lagi | `STATUS: OK` kembali |

## Keamanan

- Server hanya bind ke `127.0.0.1`, bukan `0.0.0.0`.
- Tidak butuh `sudo`. Hindari `killall` dan `rm -rf` pada perintah uji.
- Jangan simpan password, token, atau NIM di log atau screenshot.

## Known issues dan batasan

- HTTP 200 hanya membuktikan satu endpoint menjawab, bukan seluruh layanan sehat.
- *Load average* bukan persen CPU; angka CPU berasal dari `/proc/stat`, sedangkan `%CPU` pada `ps` adalah statistik per proses.
- `python3 -m http.server` hanya untuk belajar, bukan produksi.
- Persen CPU bisa 100% sesaat saat sampling dua detik pada mesin kecil atau VM.
- Hanya diuji di Linux (membaca `/proc`); tidak berjalan di macOS atau Windows asli.
- Port 8080 sudah dipakai: `serve` berhenti dengan pesan jelas. Pakai port lain dengan `LINUXOPS_URL=http://127.0.0.1:8081/ ./monitor.sh serve`, lalu pakai `LINUXOPS_URL` yang sama saat menjalankan monitor.

## Anggota kelompok

| Nama | NIM | Peran |
|---|---|---|
| (isi) | (isi) | (isi) |

Kontribusi rinci: `kontribusi.md`.
