# ZoneMark — Passive QA FPS Observer & Checkpoint Logger

**ZoneMark** adalah alat bantu QA observasi pasif untuk menguji performa FPS game Android (3D Unreal/Unity maupun game Android lainnya) saat human tester bermain langsung di perangkat. Tool ini **tidak pernah mengirim input sentuhan** ke game — hanya membaca timestamp frame dari `SurfaceFlinger` melalui ADB dan mencatat FPS per checkpoint/zona.

## Fitur Utama

- **Web UI Dashboard (`ui_server.rb`)**:
  - **Auto-deteksi ADB**: otomatis membaca perangkat terhubung (UDID, model HP), package game aktif, dan `versionName`, serta memblokir/memberi peringatan jika kabel USB belum terhubung atau USB Debugging belum diizinkan.
  - **Pre-Test Metadata**: catat `Biome / Stage`, `Grafik` (`Low` / `Medium` / `High`), `Version`, `Device`, dan `Costume / Catatan`.
  - **Checkpoint per Biome (`biomes.json`)**: mendukung daftar checkpoint berbeda per biome (sudah tersedia preset `OFFICE`) maupun mode auto (`CP 1, CP 2, ...`).
  - **Kontrol Keyboard saat Bermain**: tekan **`Spasi`** untuk menutup checkpoint aktif (otomatis mengisi **FPS Min–Max** dan **Avg FPS**) lalu lanjut ke checkpoint berikutnya.
  - **Export Excel (`.xlsx`) & CSV**: menghasilkan file `.xlsx` rapi (termasuk menggabungkan run `Low`, `Medium`, `High` berdampingan dalam satu workbook) dan `.csv` data mentah.
- **Manual Bug Capture**: tekan **`B`** (Web UI) atau **`ENTER`** (CLI) kapan saja untuk mengambil screenshot (`Appium` atau fallback `adb exec-out screencap -p`) + 100 baris `adb logcat` terakhir ke `output/bug_captures/`.
- **Mode CLI (`observer.rb`)**: opsi terminal ringan untuk merekam FPS per 3 detik selama sesi berdurasi tetap (default 10 menit).

## Struktur Proyek

```text
config.rb                  # Konfigurasi & auto-deteksi path ADB (scrcpy/adb.exe, PATH, SDK)
Gemfile                    # Dependency Ruby (appium_lib_core, csv)
biomes.json                # Template daftar checkpoint per biome (preset OFFICE)
ui_server.rb               # Server Web UI lokal (http://127.0.0.1:4567)
observer.rb                # Mode CLI observasi pasif
lib/
  qa_core.rb               # Core ADB wrapper, parser SurfaceFlinger, Appium, BugCapture, BiomeStore
  checkpoint_session.rb    # Logika sesi per-checkpoint & penggabungan run
  xlsx_exporter.rb         # Generator Excel (.xlsx) berformat tabel QA + raw sheet
public/
  index.html               # Tampilan dashboard Web UI
scrcpy/                    # (Opsional, di-ignore git) hanya jika belum punya adb.exe di PATH/SDK
output/                    # (Otomatis dibuat) hasil .xlsx, .csv, dan folder bug_captures/
```

## Prasyarat & Instalasi (Windows)

1. **Ruby (`>= 3.0`) + DevKit** — install melalui RubyInstaller:
   ```powershell
   winget install RubyInstallerTeam.RubyWithDevKit.3.4
   ```
   Setelah instalasi selesai, **tutup dan buka ulang terminal** (atau restart VS Code) agar `PATH` terbaru terbaca, lalu verifikasi:
   ```powershell
   ruby -v
   bundle -v
   ```
2. **ADB (`adb.exe`)** — **tidak wajib install `scrcpy`**; ZoneMark hanya membutuhkan `adb.exe` dan otomatis mencarinya dengan urutan:
   - Environment variable `$env:ADB_PATH` (jika diset), lalu
   - Folder `scrcpy/adb.exe` di dalam proyek (opsional jika belum punya Android SDK), lalu
   - `adb.exe` di `PATH` sistem, lalu
   - Lokasi bawaan Android SDK (`%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe` atau `C:\platform-tools\adb.exe`).
3. **Perangkat Android** — aktifkan **Developer Options** & **USB Debugging**, colok kabel USB ke PC, lalu ketuk **Allow USB debugging** (izinkan popup RSA) di layar HP.
4. **Install Ruby Gems** di folder proyek (cukup sekali di awal):
   ```powershell
   bundle install
   ```
5. *(Opsional)* **Appium** — hanya jika ingin screenshot lewat Appium alih-alih `adb exec-out screencap`:
   ```powershell
   npm install -g appium
   appium driver install uiautomator2
   appium.cmd
   ```

## Cara Pakai (Web UI — Direkomendasikan)

1. **Sambungkan HP & buka game terlebih dahulu**:
   - Colok HP via USB (USB Debugging aktif & layar HP dalam kondisi menyala/terbuka).
   - **Buka game yang ingin dites sampai masuk ke tampilan game** sebelum membaca perangkat, agar auto-detect membaca package & versi game (bukan Launcher/Home Screen HP).
2. **Jalankan server Web UI** di terminal PowerShell dari folder proyek:
   ```powershell
   bundle exec ruby ui_server.rb
   ```
   Browser akan terbuka otomatis di `http://127.0.0.1:4567` (bisa ubah port lewat `$env:QA_UI_PORT`).
3. **Cek & lengkapi panel 1. Data Tes & Perangkat**:
   - Pastikan banner status di atas berwarna hijau (**ADB Siap**). Jika game baru dibuka setelah halaman tampil, klik **Refresh ADB** lagi.
   - Periksa kolom **`UDID`**, **`Nama Device`**, **`Package Game`**, dan **`App Version`** — pastikan `Package Game` dan `App Version` benar milik game yang diuji (edit manual jika yang terbaca aplikasi lain).
   - Isi **Biome / Stage**, pilih **Grafik** (`Low` / `Medium` / `High`), **Interval** (disarankan `1.0` detik untuk game 60 FPS), dan **Costume / Catatan** jika perlu.
4. **Atur panel 2. Daftar Checkpoint (Zone)**:
   - Pilih template Biome (mis. `OFFICE`) atau ketik/paste daftar checkpoint Anda sendiri (1 baris per checkpoint), lalu klik **Simpan Template Biome** agar tersimpan ke `biomes.json`.
   - Untuk tanpa daftar checkpoint di awal, klik **Mode Auto (CP 1, 2...)** (kolom teks dikosongkan).
5. **Mulai & jalankan tes**:
   - Klik **Mulai Test Sekarang**, lalu pastikan di **Live Monitor** angka **LIVE FPS** mulai terbaca (bukan `-` atau `N/A`) sebelum mulai masuk ke checkpoint.
   - Mainkan game di HP. Saat jendela browser ZoneMark aktif, gunakan tombol atau shortcut keyboard berikut:
     - **`Spasi`** — tutup checkpoint aktif (`Min-Max` & `Avg FPS`) dan lanjut ke checkpoint berikutnya
     - **`Z`** atau **`Backspace`** — Undo jika salah pencet pindah checkpoint
     - **`S`** — Skip checkpoint saat ini
     - **`B`** — Manual Bug Capture (screenshot + 100 baris logcat terakhir ke `output/bug_captures/`)
     - **`Q`** (atau klik tombol merah **Selesai**) — akhiri run tes saat ini dan simpan file `.xlsx` + `.csv`
   - ⚠️ **Catatan:** Selama tes masih berjalan, tombol biru di kiri berubah menjadi **Mulai Run Baru (Stop Run Ini)**. Jangan klik tombol tersebut jika masih berada di run yang sama, karena akan menghentikan run aktif dan memulai run baru lagi.
6. **Export hasil (.xlsx / .csv)**:
   - Setiap kali satu run selesai (klik **Selesai / `Q`**), file satuan `qa_<Biome>_<Grafik>_<timestamp>.xlsx` dan `.csv` otomatis tersimpan di folder `output/`.
   - Jika Anda mengetes beberapa preset grafik (`Low`, `Medium`, `High`) berturut-turut dalam sesi server yang sama, periksa **checkbox di bagian "Gabung ke Excel"** (pastikan hanya run valid yang Anda inginkan yang tercentang; gunakan **Reset List** untuk membersihkan daftar run lama), lalu klik **Download Excel (.xlsx • Rapi)** untuk menghasilkan file gabungan `qa_combined_<Biome>_<timestamp>.xlsx`.
7. **Selesai menggunakan aplikasi**: tekan `Ctrl + C` di terminal PowerShell untuk mematikan server Web UI.

## Cara Pakai (Mode CLI)

Mode CLI tidak memiliki auto-detect package/UDID seperti Web UI, sehingga variabel berikut harus diisi manual:

```powershell
# Cek UDID HP:            adb devices
# Cek package game aktif:  adb shell dumpsys window | findstr mCurrentFocus
$env:QA_UDID         = "<UDID_HP>"
$env:QA_PACKAGE      = "<NAMA_PACKAGE_GAME>"
$env:QA_USE_APPIUM   = "false"
$env:QA_POLL_SECONDS = "1"
bundle exec ruby observer.rb
```

- Tekan **`ENTER`** di terminal untuk manual bug capture.
- Tekan **`q` + `ENTER`** (atau `Ctrl+C`) untuk berhenti dan mencetak ringkasan.

## Troubleshooting Singkat

- **`bundle` / `ruby` tidak dikenali di PowerShell:** pastikan Ruby 3.4+ DevKit sudah di-install dan terminal/editor sudah ditutup lalu dibuka ulang.
- **`LIVE FPS` terus menampilkan `N/A`:** pastikan game sedang terbuka penuh di layar depan HP (tidak di-minimize/layar terkunci) dan nilai **Package Game** di Web UI sudah sesuai.
- **`App Version` bukan versi game:** terjadi jika **Refresh ADB** ditekan saat HP masih di Home Screen/aplikasi lain. Buka game dulu, lalu klik **Refresh ADB** (atau ketik manual).

## Arsitektur, Sistem, dan Fungsi Komponen

Berikut penjelasan peran setiap teknologi dan bagian internal di dalam ZoneMark:

### 1. Teknologi & Sistem Eksternal yang Dipakai

- **Ruby (`>= 3.0`) & Bundler (`Gemfile`)**
  - **Peran:** Bahasa pemrograman dan runtime utama yang menjalankan seluruh backend aplikasi (`ui_server.rb`, `observer.rb`, dan modul di `lib/`).
  - **Fungsinya:** Mengelola HTTP server lokal, menjalankan perintah ADB di background thread, menghitung statistik FPS, serta men-generate file Excel dan CSV.
  - **Library (Gem) yang dipakai:** `csv` (baca/tulis CSV), `appium_lib_core` (klien Appium opsional), dan `rubyzip` (membungkus XML menjadi file `.xlsx` murni dari Ruby), ditambah standard library Ruby (`socket`, `json`, `open3`, `fileutils`, `time`).
- **ADB (`adb.exe` — Android Debug Bridge)** (`module Adb` di `lib/qa_core.rb`)
  - **Peran:** Jembatan komunikasi utama antara PC dan HP Android lewat kabel USB (tanpa mengirim input sentuhan ke game).
  - **Fungsinya di aplikasi ini:**
    - Mengecek perangkat terhubung (`adb devices -l`, `get-state`).
    - Mendeteksi package game yang sedang aktif di layar depan (`dumpsys window`) dan versinya (`dumpsys package <pkg>`).
    - Mengambil daftar layer grafis dan timestamp frame dari `SurfaceFlinger`.
    - Mengambil screenshot (`exec-out screencap -p`) dan 100 baris log terakhir (`logcat -d -t 100`) saat Bug Capture.
- **SurfaceFlinger** (`module Parsers` di `lib/qa_core.rb`)
  - **Peran:** Layanan *compositor* grafis bawaan OS Android yang mengatur tampilan semua jendela/layer ke layar dan mencatat waktu tiap frame tampil (*hardware VSync / actual present time*).
  - **Fungsinya di aplikasi ini:** Menjadi sumber pengukuran FPS secara **pasif** untuk game Android apa pun:
    - `dumpsys SurfaceFlinger --list`: mencari layer rendering milik game (prioritas: `SurfaceView[...](BLAST)` → `SurfaceView` → layer package game).
    - `dumpsys SurfaceFlinger --latency <layer>`: mengambil buffer hingga 127 timestamp frame terakhir (nanodetik), lalu `Parsers.calculate_fps` menghitung FPS dari jumlah frame baru dibagi selisih waktunya.
- **Appium (`AppiumSession` di `lib/qa_core.rb`) — *Opsional***
  - **Peran:** Framework otomasi Android berbasis WebDriver/UiAutomator2.
  - **Fungsinya di aplikasi ini:** Hanya melakukan *passive attach* (`noReset`, `dontStopAppOnReset`, `autoLaunch: false`) untuk mengambil screenshot lewat `driver.save_screenshot` saat Bug Capture tanpa menutup/me-restart game. Jika server Appium tidak dijalankan atau gagal terhubung, ZoneMark otomatis *fallback* ke `adb exec-out screencap -p` sehingga pencatatan FPS tetap berjalan normal.

### 2. Komponen & Fungsi Internal Aplikasi

- **`config.rb` (`module Config`)**: Pusat konfigurasi aplikasi — auto-deteksi lokasi `adb.exe` (`$env:ADB_PATH`, `scrcpy/adb.exe`, `PATH`, atau Android SDK), pengaturan port Web UI (`4567`), timeout ADB (`15` detik), batas baris logcat (`100`), serta override via environment variables (`QA_UDID`, `QA_PACKAGE`, dll.).
- **`ui_server.rb` (`QaWebServer`)**: Web server HTTP lokal (`TCPServer` di `127.0.0.1:4567`) yang menyajikan tampilan dashboard dan menyediakan endpoint API JSON (`/api/devices`, `/api/biomes`, `/api/state`, `/api/session/*`, `/api/capture`, `/api/export/*`).
- **`public/index.html`**: Antarmuka Web Dashboard (HTML/CSS/JS) untuk auto-refresh status ADB & LIVE FPS, grafik sparkline, shortcut keyboard (`Spasi`, `Z`, `S`, `B`, `Q`), manajemen template biome, dan penggabungan export Excel.
- **`lib/checkpoint_session.rb`**:
  - **`CheckpointRun`**: Mesin perekam satu sesi tes — menjalankan thread polling FPS tiap interval, mengelompokkan sampel FPS ke checkpoint aktif, menghitung `Min-Max` & `Avg FPS`, mendukung *Undo* & *Skip*, lalu menulis `.csv` dan `.xlsx` saat run selesai.
  - **`SessionManager`**: Mengelola run yang sedang aktif serta menyimpan daftar run yang sudah selesai (`Low`, `Medium`, `High`) dalam memori agar bisa digabung ke satu file Excel.
- **`lib/qa_core.rb`**:
  - **`Console`**: Logger thread-safe untuk terminal sekaligus buffer 120 log terakhir untuk ditampilkan di panel Log Aktivitas Web UI.
  - **`BugCapture`**: Mengambil screenshot (via Appium atau ADB) + 100 baris `logcat` di background thread saat menekan `B` / `ENTER`, lalu menyimpannya ke `output/bug_captures/bug_<timestamp>/`.
  - **`BiomeStore`**: Membaca dan menyimpan template daftar checkpoint per biome ke `biomes.json`.
- **`lib/xlsx_exporter.rb` (`XlsxExporter`)**: Generator file Excel (`.xlsx`) murni menggunakan `rubyzip` yang membuat 2 worksheet: **`QA FPS Summary`** (tabel ringkasan per checkpoint yang bisa menampilkan run `Low` / `Medium` / `High` berdampingan, dengan sel rentang FPS diformat sebagai teks `@` agar `10-38` tidak berubah menjadi tanggal) dan **`Raw Samples`** (data sampel mentah per polling).
- **`observer.rb`**: Alternatif mode CLI (tanpa Web UI) untuk merekam FPS secara pasif selama durasi tetap (default 10 menit) ke file CSV dan mengambil Bug Capture dengan menekan `ENTER`.

## Catatan Teknis

- **Sumber data FPS:** Diambil dari timestamp hardware VSync (*actual present time*) di `dumpsys SurfaceFlinger --latency` pada layer rendering game (otomatis mendeteksi `SurfaceView[...](BLAST)`, `SurfaceView`, maupun layer aplikasi biasa), sehingga bisa digunakan untuk **berbagai game Android** (tidak terikat satu game saja).
- **Interval polling:** Buffer `SurfaceFlinger --latency` menampung hingga 127 frame terakhir. Untuk game **60 FPS ke atas**, gunakan interval `1.0` detik agar 100% frame tertangkap tanpa terpotong jeda antar-polling.
- **CSV vs Excel:** Selalu buka file **`.xlsx`** (atau klik **Download Excel (.xlsx • Rapi)**) untuk melihat tabel rapi dengan sel teks eksplisit. File **`.csv`** memisahkan kolom `Min FPS` dan `Max FPS` sebagai data mentah agar tidak salah terbaca sebagai tanggal di Excel.
