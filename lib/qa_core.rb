# frozen_string_literal: true

require 'csv'
require 'fileutils'
require 'json'
require 'open3'
require 'time'
require_relative '../config'

def mono
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

def fmt_clock(seconds)
  s = seconds.to_i
  format('%02d:%02d', s / 60, s % 60)
end

# --------------------------------------------------------------------------
# Thread-safe console logger (plus optional in-memory log ring for Web UI)
# --------------------------------------------------------------------------
module Console
  LOCK       = Mutex.new
  WIDTH      = 118
  MAX_RECENT = 120
  @status_visible = false
  @recent = []

  class << self
    def log(msg, level: :info)
      stamp = Time.now.strftime('%H:%M:%S')
      entry = { time: stamp, level: level.to_s, message: msg.to_s }
      LOCK.synchronize do
        clear_status_line
        $stdout.puts "[#{stamp}] #{level.to_s.upcase.ljust(5)} #{msg}"
        @recent << entry
        @recent.shift while @recent.size > MAX_RECENT
      end
    end

    def recent_logs(limit = 40)
      LOCK.synchronize { @recent.last(limit) }
    end

    def status(text)
      LOCK.synchronize do
        $stdout.print "\r#{text.ljust(WIDTH)[0, WIDTH]}"
        @status_visible = true
      end
    end

    def finish_status
      LOCK.synchronize { clear_status_line }
    end

    private

    def clear_status_line
      return unless @status_visible

      $stdout.print "\r#{' ' * WIDTH}\r"
      @status_visible = false
    end
  end
end

# --------------------------------------------------------------------------
# ADB wrapper (multi-device friendly)
# --------------------------------------------------------------------------
module Adb
  Result = Struct.new(:out, :err, :ok, keyword_init: true)

  module_function

  def run_for(udid, *args, timeout: Config::ADB_COMMAND_TIMEOUT_SECONDS, binary: false)
    cmd = [Config::ADB_PATH]
    cmd.push('-s', udid) unless udid.nil? || udid.to_s.strip.empty?
    cmd.concat(args)

    out = +''
    err = +''
    ok  = false

    Open3.popen3(*cmd) do |stdin, stdout, stderr, waiter|
      stdin.close
      stdout.binmode if binary
      t_out = Thread.new { stdout.read }
      t_err = Thread.new { stderr.read }

      if waiter.join(timeout)
        out = t_out.value.to_s
        err = t_err.value.to_s
        ok  = waiter.value.success?
      else
        kill_process(waiter.pid)
        t_out.kill
        t_err.kill
        err = "timeout after #{timeout}s"
      end
    end

    out = out.dup.force_encoding('UTF-8').scrub unless binary
    err = err.dup.force_encoding('UTF-8').scrub
    Result.new(out: out, err: err, ok: ok)
  rescue SystemCallError => e
    Result.new(out: '', err: "cannot run adb: #{e.message}", ok: false)
  end

  def run(*args, timeout: Config::ADB_COMMAND_TIMEOUT_SECONDS, binary: false)
    run_for(Config::UDID, *args, timeout: timeout, binary: binary)
  end

  def list_devices
    out, = Open3.capture2e(Config::ADB_PATH, 'devices', '-l')
    out.to_s.scrub
  rescue SystemCallError => e
    "cannot run adb: #{e.message}"
  end

  # Returns structured array of connected devices with model, foreground package, and version.
  def connected_devices
    res = run_for(nil, 'devices', '-l', timeout: 8)
    return [] unless res.ok

    res.out.each_line.filter_map do |raw|
      line = raw.strip
      next if line.empty? || line.start_with?('List of devices')

      parts = line.split(/\s+/)
      udid  = parts[0]
      state = parts[1]
      next unless udid && state

      model = line[/model:(\S+)/, 1] || udid
      info = {
        udid: udid,
        state: state,
        model: model,
        foreground_package: nil,
        app_version: nil
      }

      if state == 'device'
        fg = detect_foreground_package(udid)
        info[:foreground_package] = fg
        info[:app_version] = detect_app_version(udid, fg) if fg
      end

      info
    end
  end

  def detect_foreground_package(udid)
    res = run_for(udid, 'shell', 'dumpsys window | grep -E "mCurrentFocus|mFocusedApp"', timeout: 6)
    return nil unless res.ok

    res.out.each_line do |line|
      if (m = line.match(%r{\b([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)/[a-zA-Z0-9_.$]+}))
        return m[1]
      end
    end
    nil
  end

  def detect_app_version(udid, package_name)
    return nil if package_name.nil? || package_name.strip.empty?

    res = run_for(udid, 'shell', "dumpsys package #{package_name} | grep versionName", timeout: 6)
    return nil unless res.ok

    m = res.out.match(/versionName=(\S+)/)
    m ? m[1] : nil
  end

  def kill_process(pid)
    return unless pid

    Process.kill('KILL', pid)
  rescue StandardError
    nil
  end
end

# --------------------------------------------------------------------------
# Parsers: SurfaceFlinger layer discovery and FPS calculation
# --------------------------------------------------------------------------
module Parsers
  NA               = 'N/A'
  PENDING_FRAME_NS = 9_223_372_036_854_775_807 # INT64_MAX sentinel for unpresented frames

  module_function

  def surface_flinger_layers(text)
    return [] if text.nil? || text.empty?

    text.each_line.filter_map do |raw|
      line = raw.strip
      next if line.empty?

      if (m = line.match(/\ARequestedLayerState\{(.+?)(?:\s+parentId=|\})/))
        m[1].strip
      else
        line
      end
    end
  end

  def pick_game_layer(layers, package_name)
    matching = layers.select do |name|
      name.include?(package_name) &&
        !name.start_with?('Background for ', 'Bounds for ') &&
        !name.include?('ActivityRecordInputSink') &&
        !name.start_with?('ActivityRecord{')
    end
    return nil if matching.empty?

    matching.find { |n| n.start_with?('SurfaceView[') && n.include?('(BLAST)') } ||
      matching.find { |n| n.start_with?('SurfaceView') } ||
      matching.find { |n| n.start_with?("#{package_name}/") } ||
      matching.first
  end

  def surface_flinger_timestamps(text)
    return [] if text.nil? || text.empty?

    lines = text.each_line.map(&:strip).reject(&:empty?)
    return [] if lines.size <= 1

    lines.drop(1).filter_map do |line|
      parts = line.split
      next unless parts.size >= 3

      actual_ns = parts[1].to_i
      next if actual_ns <= 0 || actual_ns >= PENDING_FRAME_NS

      actual_ns
    end.uniq.sort
  end

  def calculate_fps(timestamps, last_frame_ts)
    return [NA, last_frame_ts] if timestamps.empty?

    newest = timestamps.last
    if last_frame_ts.nil? || last_frame_ts < timestamps.first
      return [NA, newest] if timestamps.size < 2

      dt = (newest - timestamps.first) / 1_000_000_000.0
      fps = dt.positive? ? ((timestamps.size - 1) / dt).round(1) : NA
      return [fps, newest]
    end

    new_frames = timestamps.select { |t| t > last_frame_ts }
    return [0.0, last_frame_ts] if new_frames.empty?

    dt = (new_frames.last - last_frame_ts) / 1_000_000_000.0
    fps = dt.positive? ? (new_frames.size / dt).round(1) : NA
    [fps, new_frames.last]
  end
end

# --------------------------------------------------------------------------
# Appium: passive attach only (no UI actions are ever issued)
# --------------------------------------------------------------------------
class AppiumSession
  attr_reader :driver

  def initialize(udid: Config::UDID, use_appium: Config::USE_APPIUM)
    @udid       = udid
    @use_appium = use_appium
    @driver     = nil
  end

  def start
    return unless @use_appium

    require 'appium_lib_core'
    caps = {
      'platformName'              => 'Android',
      'appium:automationName'     => 'UiAutomator2',
      'appium:udid'               => @udid,
      'appium:noReset'            => true,
      'appium:dontStopAppOnReset' => true,
      'appium:shouldTerminateApp' => false,
      'appium:autoLaunch'         => false,
      'appium:forceAppLaunch'     => false,
      'appium:newCommandTimeout'  => 86_400
    }
    Console.log("Attaching Appium session at #{Config::APPIUM_SERVER_URL} (can take 10-30 s)...")
    core    = Appium::Core.for(capabilities: caps)
    @driver = core.start_driver(server_url: Config::APPIUM_SERVER_URL)
    Console.log('Appium session attached (passive, no app restart).')
  rescue LoadError, StandardError => e
    @driver = nil
    Console.log("Appium unavailable (#{e.class}: #{e.message.to_s.lines.first&.strip}). " \
                'Screenshots will use ADB screencap.', level: :warn)
  end

  def quit
    @driver&.quit
  rescue StandardError
    nil
  ensure
    @driver = nil
  end
end

# --------------------------------------------------------------------------
# Manual bug capture: screenshot + logcat tail, saved to bug_captures/bug_<ts>/
# --------------------------------------------------------------------------
class BugCapture
  def initialize(stats, appium, udid: Config::UDID, package_name: Config::PACKAGE_NAME)
    @stats        = stats
    @appium       = appium
    @udid         = udid
    @package_name = package_name
    @io_lock      = Mutex.new
    @threads      = []
    @thr_lock     = Mutex.new
    @recent       = []
  end

  def recent_captures
    @thr_lock.synchronize { @recent.dup }
  end

  def trigger(reason: 'manual trigger (ENTER)', checkpoint: nil)
    detected_at = mono
    thr = Thread.new do
      Thread.current.report_on_exception = false
      capture(reason, checkpoint, detected_at)
    rescue StandardError => e
      Console.log("Bug capture failed: #{e.class}: #{e.message}", level: :error)
    end
    @thr_lock.synchronize do
      @threads.reject! { |t| !t.alive? }
      @threads << thr
    end
  end

  def join_all(timeout = 15)
    list = @thr_lock.synchronize { @threads.dup }
    list.each { |t| t.join(timeout) }
  end

  private

  def capture(reason, checkpoint, detected_at)
    @io_lock.synchronize do
      stamp = Time.now.strftime('%Y%m%d_%H%M%S_%L')
      dir   = File.join(Config::BUG_CAPTURE_DIR, "bug_#{stamp}")
      FileUtils.mkdir_p(dir)

      shot_path = File.join(dir, "screenshot_#{stamp}.png")
      t0        = mono
      method    = take_screenshot(shot_path)
      shot_ms   = ((mono - t0) * 1000).round

      tail     = logcat_tail
      log_path = File.join(dir, "logcat_#{stamp}.txt")
      File.write(log_path, build_log_text(reason, checkpoint, tail, method))

      total_ms = ((mono - detected_at) * 1000).round
      @stats.count_capture if @stats.respond_to?(:count_capture)
      shot_desc = method ? "#{method} #{shot_ms} ms" : 'FAILED'
      Console.log("BUG CAPTURED in #{total_ms} ms [screenshot: #{shot_desc}] -> #{dir}", level: :bug)

      @thr_lock.synchronize do
        @recent << {
          timestamp: Time.now.strftime('%H:%M:%S'),
          checkpoint: checkpoint,
          dir: dir,
          screenshot: File.basename(shot_path),
          method: method&.to_s || 'failed',
          latency_ms: total_ms
        }
        @recent.shift while @recent.size > 20
      end
    end
  end

  def take_screenshot(path)
    if @appium&.driver
      begin
        @appium.driver.save_screenshot(path)
        return :appium if File.size?(path)
      rescue StandardError => e
        Console.log("Appium screenshot failed (#{e.class}); falling back to ADB.", level: :warn)
      end
    end

    res = Adb.run_for(@udid, 'exec-out', 'screencap', '-p', binary: true)
    if res.ok && res.out.bytesize > 100
      File.binwrite(path, res.out)
      :adb
    else
      Console.log("ADB screencap failed: #{res.err.strip}", level: :warn)
      nil
    end
  end

  def logcat_tail
    res = Adb.run_for(@udid, 'logcat', '-d', '-t', Config::LOGCAT_TAIL_LINES.to_s)
    res.ok ? res.out.lines.map(&:chomp) : []
  end

  def build_log_text(reason, checkpoint, tail, method)
    header = []
    header << "# Captured   : #{Time.now.iso8601(3)}"
    header << "# Trigger    : #{reason}"
    header << "# Checkpoint : #{checkpoint}" if checkpoint
    header << "# Device     : #{@udid}   Package: #{@package_name}"
    header << "# Screenshot method: #{method || 'none'}"
    header << "# Last #{tail.size} logcat lines"
    header << ('#' * 72)
    (header + tail).join("\n") << "\n"
  end
end

# --------------------------------------------------------------------------
# Biome template store (biomes.json)
# --------------------------------------------------------------------------
class BiomeStore
  def initialize(path = Config::BIOMES_FILE)
    @path = path
    @lock = Mutex.new
  end

  def all
    @lock.synchronize { load_data }
  end

  def save_biome(name, checkpoints)
    clean_name = name.to_s.strip
    raise ArgumentError, 'Biome name cannot be empty' if clean_name.empty?

    clean_cps = Array(checkpoints).map { |c| c.to_s.strip }.reject(&:empty?)
    @lock.synchronize do
      data = load_data
      data[clean_name] = clean_cps
      write_data(data)
      data
    end
  end

  def delete_biome(name)
    clean_name = name.to_s.strip
    @lock.synchronize do
      data = load_data
      data.delete(clean_name)
      write_data(data)
      data
    end
  end

  private

  def load_data
    return {} unless File.file?(@path)

    parsed = JSON.parse(File.read(@path, encoding: 'UTF-8'))
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def write_data(data)
    File.write(@path, JSON.pretty_generate(data) + "\n", encoding: 'UTF-8')
  end
end
