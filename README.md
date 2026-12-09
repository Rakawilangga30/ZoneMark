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
scrcpy/                    # (Opsional, di-ignore git) taruh folder scrcpy di sini agar adb.exe otomatis terpakai
output/                    # (Otomatis dibuat) hasil .xlsx, .csv, dan folder bug_captures/
```

## Prasyarat & Instalasi (Windows)

1. **Ruby (`>= 3.0`) + DevKit** — install melalui RubyInstaller (`winget install RubyInstallerTeam.RubyWithDevKit.3.4`). Cek: `ruby -v`.
2. **ADB (`adb.exe`)** — salah satu dari:
   - Taruh folder `scrcpy` (yang berisi `adb.exe`) ke dalam folder proyek ini (`scrcpy/adb.exe`), **atau**
   - Install Android Platform-Tools dan tambahkan ke `PATH`, **atau**
   - Set environment variable `$env:ADB_PATH`.
3. **Perangkat Android** — aktifkan **Developer Options** & **USB Debugging**, colok kabel USB, lalu setujui popup RSA (*Allow USB debugging*) di layar HP.
4. **Install Ruby Gems** di folder proyek:
   ```powershell
   bundle install
   ```
5. *(Opsional)* **Appium** — hanya jika ingin screenshot lewat Appium alih-alih ADB langsung:
   ```powershell
   npm install -g appium
   appium driver install uiautomator2
   appium.cmd
   ```

## Cara Pakai (Web UI — Direkomendasikan)

1. Sambungkan HP Android via USB dan buka game yang ingin dites.
2. Jalankan server Web UI di terminal PowerShell dari folder proyek:
   ```powershell
   bundle exec ruby ui_server.rb
   ```
   Browser akan terbuka otomatis di `http://127.0.0.1:4567`.
3. Pada panel **1. Data Tes & Perangkat**:
   - Pastikan banner status di atas berwarna hijau (**ADB Siap**). Jika masih merah, colok kabel USB / izinkan USB Debugging di HP lalu klik **Refresh ADB**.
   - `UDID`, `Nama Device`, `Package Game`, dan `App Version` akan terisi otomatis (tetap bisa diedit manual).
   - Isi **Biome / Stage**, pilih **Grafik** (`Low` / `Medium` / `High`), **Interval** (disarankan `1.0` detik untuk game 60 FPS), dan **Costume / Catatan** jika perlu.
4. Pada panel **2. Daftar Checkpoint (Zone)**:
   - Pilih template Biome (mis. `OFFICE`) atau ketik/paste daftar checkpoint Anda sendiri (1 baris per checkpoint), lalu klik **Simpan Template Biome** agar tersimpan permanen.
   - Untuk tanpa daftar checkpoint di awal, klik **Mode Auto (CP 1, 2...)**.
5. Klik **Mulai Test Sekarang**, lalu mainkan game di HP. Saat jendela browser aktif, gunakan shortcut:
   - **`Spasi`** — catat FPS checkpoint sekarang (`Min-Max` & `Avg FPS`) dan lanjut ke checkpoint berikutnya
   - **`Z`** atau **`Backspace`** — Undo jika salah pencet pindah checkpoint
   - **`S`** — Skip checkpoint saat ini
   - **`B`** — Manual Bug Capture (screenshot + 100 baris logcat terakhir)
   - **`Q`** — Selesai tes dan simpan `.xlsx` + `.csv`
6. Setelah mengetes beberapa preset grafik (`Low`, `Medium`, `High`) pada sesi yang sama, centang run yang ingin digabung di bagian **Gabung ke Excel**, lalu klik **Download Excel (.xlsx • Rapi)**.

## Cara Pakai (Mode CLI)

```powershell
$env:QA_UDID       = "<UDID_HP>"
$env:QA_PACKAGE    = "<NAMA_PACKAGE_GAME>"
$env:QA_USE_APPIUM = "false"
$env:QA_POLL_SECONDS = "1"
bundle exec ruby observer.rb
```

- Tekan **`ENTER`** di terminal untuk manual bug capture.
- Tekan **`q` + `ENTER`** (atau `Ctrl+C`) untuk berhenti dan mencetak ringkasan.

## Catatan Teknis

- **Sumber data FPS:** Diambil dari timestamp hardware VSync (*actual present time*) di `dumpsys SurfaceFlinger --latency` pada layer rendering game (otomatis mendeteksi `SurfaceView[...](BLAST)`, `SurfaceView`, maupun layer aplikasi biasa), sehingga bisa digunakan untuk **berbagai game Android** (tidak terikat satu game saja).
- **Interval polling:** Buffer `SurfaceFlinger --latency` menampung hingga 127 frame terakhir. Untuk game **60 FPS ke atas**, gunakan interval `1.0` detik agar 100% frame tertangkap tanpa terpotong jeda antar-polling.
- **CSV vs Excel:** Selalu buka file **`.xlsx`** (atau klik **Download Excel (.xlsx • Rapi)**) untuk melihat tabel rapi dengan sel teks eksplisit. File **`.csv`** memisahkan kolom `Min FPS` dan `Max FPS` sebagai data mentah agar tidak salah terbaca sebagai tanggal di Excel.
