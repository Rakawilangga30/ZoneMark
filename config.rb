# frozen_string_literal: true

# Centralized configuration for the Passive QA Telemetry & Auto-Capture Observer.
#
# Every value can be edited here OR overridden with an environment variable,
# so no company-specific data ever has to be hardcoded or committed.
#
#   PowerShell:  $env:QA_UDID = "R58M1234567"; $env:QA_PACKAGE = "com.studio.game"
#   cmd.exe:     set QA_UDID=R58M1234567
module Config
  # ---- Device / app under test ------------------------------------------
  # Find your UDID with:  adb devices
  UDID         = ENV.fetch('QA_UDID', 'YOUR_DEVICE_UDID')
  PACKAGE_NAME = ENV.fetch('QA_PACKAGE', 'com.example.mobilegame')

  # ---- Session timing -----------------------------------------------------
  SESSION_DURATION_SECONDS = Integer(ENV.fetch('QA_SESSION_SECONDS', '600')) # 10 minutes
  POLLING_INTERVAL_SECONDS = Float(ENV.fetch('QA_POLL_SECONDS', '3'))

  # ---- ADB ------------------------------------------------------------------
  # Uses $env:ADB_PATH if set, otherwise bundled scrcpy/adb.exe, then PATH/SDK.
  def self.detect_adb_path
    explicit = ENV['ADB_PATH']
    return explicit if explicit && !explicit.strip.empty?

    local_candidates = [
      File.join(__dir__, 'scrcpy', 'adb.exe'),
      File.join(__dir__, 'scrcpy', 'adb')
    ]
    local_found = local_candidates.find { |p| File.file?(p) }
    return local_found if local_found

    path_dirs = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
    exe_names = Gem.win_platform? ? ['adb.exe', 'adb'] : ['adb']
    path_dirs.each do |dir|
      exe_names.each do |exe|
        candidate = File.join(dir, exe)
        return candidate if File.file?(candidate)
      end
    end

    candidates = [
      File.join(ENV.fetch('LOCALAPPDATA', ''), 'Android', 'Sdk', 'platform-tools', 'adb.exe'),
      'C:\\platform-tools\\adb.exe'
    ]
    candidates.find { |p| !p.empty? && File.file?(p) } || 'adb'
  end

  ADB_PATH                    = detect_adb_path
  ADB_COMMAND_TIMEOUT_SECONDS = 15

  # ---- Output directories & UI ----------------------------------------------
  OUTPUT_DIR      = File.join(__dir__, 'output')
  BUG_CAPTURE_DIR = File.join(OUTPUT_DIR, 'bug_captures')
  BIOMES_FILE     = File.join(__dir__, 'biomes.json')
  UI_PORT         = Integer(ENV.fetch('QA_UI_PORT', '4567'))

  # ---- Appium ---------------------------------------------------------------
  # Appium is only used to attach a passive session and grab screenshots.
  # If it cannot connect (or USE_APPIUM is false) screenshots fall back to
  # `adb exec-out screencap -p`, so the observer keeps working either way.
  USE_APPIUM        = ENV.fetch('QA_USE_APPIUM', 'true').downcase == 'true'
  APPIUM_SERVER_URL = ENV.fetch('APPIUM_SERVER_URL', 'http://127.0.0.1:4723')
  SCREENSHOT_METHOD = USE_APPIUM ? :appium : :adb # :appium or :adb

  # ---- Manual bug capture ---------------------------------------------------
  LOGCAT_TAIL_LINES = 100 # lines dumped into each manual bug capture
end
