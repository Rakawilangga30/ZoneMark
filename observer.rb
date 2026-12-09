#!/usr/bin/env ruby
# frozen_string_literal: true

# Passive QA Telemetry & Manual Capture Observer
#
# A human plays the game. This script NEVER sends touch input. It only:
#   1. polls SurfaceFlinger FPS into a CSV,
#   2. captures a screenshot + logcat tail when ENTER is pressed.
#
# Usage:  ruby observer.rb          (type ENTER = manual capture, q + ENTER = quit)

require 'timeout'
require_relative 'lib/qa_core'

$stdout.sync = true
$stderr.sync = true

# --------------------------------------------------------------------------
# Shared state
# --------------------------------------------------------------------------
class Session
  attr_reader :duration, :stop_reason

  def initialize(duration)
    @duration     = duration
    @started_mono = mono
    @started_at   = Time.now
    @stop_reason  = nil
  end

  attr_reader :started_at

  def elapsed
    mono - @started_mono
  end

  def remaining
    [@duration - elapsed, 0].max
  end

  # Safe to call from a trap handler (no mutex).
  def request_stop(reason)
    @stop_reason ||= reason
  end

  def stop_requested?
    @stop_reason ||= :time_up if remaining <= 0
    !@stop_reason.nil?
  end
end

class Stats
  def initialize
    @lock     = Mutex.new
    @samples  = 0
    @errors   = 0
    @min_fps  = nil
    @max_fps  = nil
    @fps_sum  = 0.0
    @fps_n    = 0
    @last_fps = nil
    @captures = 0
  end

  def record_sample(fps)
    @lock.synchronize do
      @samples += 1
      @last_fps = fps
      return unless fps.is_a?(Numeric)

      @min_fps  = fps if @min_fps.nil? || fps < @min_fps
      @max_fps  = fps if @max_fps.nil? || fps > @max_fps
      @fps_sum += fps
      @fps_n   += 1
    end
  end

  def record_error
    @lock.synchronize { @errors += 1 }
  end

  def count_capture
    @lock.synchronize { @captures += 1 }
  end

  def snapshot
    @lock.synchronize do
      {
        samples: @samples, errors: @errors,
        min_fps: @min_fps, max_fps: @max_fps,
        avg_fps: (@fps_n.zero? ? nil : (@fps_sum / @fps_n).round(1)),
        last_fps: @last_fps,
        captures: @captures
      }
    end
  end
end



# --------------------------------------------------------------------------
# Telemetry logger (SurfaceFlinger --latency -> FPS CSV)
# --------------------------------------------------------------------------
class TelemetryLogger
  HEADERS = %w[timestamp elapsed_s fps].freeze

  attr_reader :csv_path

  def initialize(session, stats, csv_path)
    @session       = session
    @stats         = stats
    @csv_path      = csv_path
    @io_lock       = Mutex.new
    @last_err_log  = 0.0
    @layer_name    = nil
    @last_frame_ts = nil
  end

  def start
    @file = File.open(@csv_path, 'w')
    @file.sync = true
    @file << CSV.generate_line(HEADERS)
    @thread = Thread.new do
      Thread.current.report_on_exception = false
      run
    end
  end

  def stop
    @thread&.join(Config::ADB_COMMAND_TIMEOUT_SECONDS * 2 + 2)
    @io_lock.synchronize { @file&.close }
  end

  private

  def run
    until @session.stop_requested?
      started = mono
      sample_once
      sleep_until(started + Config::POLLING_INTERVAL_SECONDS)
    end
  end

  def sleep_until(deadline)
    while mono < deadline && !@session.stop_requested?
      sleep [0.2, deadline - mono].min.clamp(0.01, 0.2)
    end
  end

  def sample_once
    layer = resolve_layer
    if layer.nil?
      write_row(Parsers::NA)
      @stats.record_sample(Parsers::NA)
      return
    end

    res = query_latency(layer)
    unless res.ok
      @layer_name    = nil
      @last_frame_ts = nil
      @stats.record_error
      throttled_warn("adb SurfaceFlinger failed: #{res.err.strip}")
      write_row(Parsers::NA)
      @stats.record_sample(Parsers::NA)
      return
    end

    timestamps = Parsers.surface_flinger_timestamps(res.out)
    if timestamps.empty?
      # Re-check layer list on next poll in case the game recreated its SurfaceView.
      @layer_name    = nil
      @last_frame_ts = nil
      write_row(Parsers::NA)
      @stats.record_sample(Parsers::NA)
      return
    end

    fps, @last_frame_ts = Parsers.calculate_fps(timestamps, @last_frame_ts)
    write_row(fps)
    @stats.record_sample(fps)
  rescue StandardError => e
    @stats.record_error
    throttled_warn("telemetry sample error: #{e.class}: #{e.message}")
  end

  def resolve_layer
    return @layer_name if @layer_name

    list_res = Adb.run('shell', 'dumpsys', 'SurfaceFlinger', '--list')
    unless list_res.ok
      @stats.record_error
      throttled_warn("adb SurfaceFlinger --list failed: #{list_res.err.strip}")
      return nil
    end

    layers = Parsers.surface_flinger_layers(list_res.out)
    @layer_name = Parsers.pick_game_layer(layers, Config::PACKAGE_NAME)
    Console.log("Tracking FPS layer: #{@layer_name}") if @layer_name
    @layer_name
  end

  def query_latency(layer)
    quoted = "'#{layer.gsub("'", "'\\''")}'"
    Adb.run('shell', "dumpsys SurfaceFlinger --latency #{quoted}")
  end

  def write_row(fps)
    line = CSV.generate_line([
      Time.now.strftime('%Y-%m-%d %H:%M:%S.%L'),
      @session.elapsed.round(1),
      fps
    ])
    @io_lock.synchronize { @file << line unless @file.closed? }
  end

  def throttled_warn(msg)
    return if mono - @last_err_log < 15

    @last_err_log = mono
    Console.log(msg, level: :warn)
  end
end

# --------------------------------------------------------------------------
# Keyboard listener: ENTER = manual capture, q + ENTER = quit
# --------------------------------------------------------------------------
class KeyListener
  def initialize(session, capture)
    @session = session
    @capture = capture
  end

  def start
    @thread = Thread.new do
      Thread.current.report_on_exception = false
      while (line = $stdin.gets)
        break if @session.stop_requested?

        if line.strip.casecmp('q').zero?
          @session.request_stop(:quit_key)
          break
        end
        Console.log('Manual capture requested (ENTER)', level: :info)
        @capture.trigger(reason: 'manual trigger (ENTER)')
      end
    end
  end

  def stop
    @thread&.kill
  end
end

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
module Observer
  module_function

  def preflight!
    if Config::UDID.to_s.strip.empty? || Config::UDID == 'YOUR_DEVICE_UDID'
      warn "UDID is not configured. Set it in config.rb or via $env:QA_UDID.\n\nConnected devices:\n#{Adb.list_devices}"
      exit 1
    end

    state = Adb.run('get-state')
    unless state.ok && state.out.strip == 'device'
      warn "Device #{Config::UDID} not reachable (#{state.err.strip.empty? ? state.out.strip : state.err.strip})."
      warn "Connected devices:\n#{Adb.list_devices}"
      exit 1
    end

    pid = Adb.run('shell', 'pidof', Config::PACKAGE_NAME)
    return unless pid.out.strip.empty?

    Console.log("#{Config::PACKAGE_NAME} does not appear to be running. " \
                'Launch the game first; telemetry will read N/A until it is.', level: :warn)
  end

  def status_line(session, stats)
    s = stats.snapshot
    fps = s[:last_fps].is_a?(Numeric) ? format('%.1f', s[:last_fps]) : 'N/A'
    "TIME LEFT #{fmt_clock(session.remaining)} | elapsed #{fmt_clock(session.elapsed)} | " \
      "samples #{s[:samples]} | FPS #{fps} | " \
      "captures #{s[:captures]} | ENTER=capture q=quit"
  end

  def print_summary(session, stats, csv_path)
    s = stats.snapshot
    reason = {
      time_up: 'session time elapsed', interrupt: 'Ctrl+C', quit_key: 'quit key (q)'
    }.fetch(session.stop_reason, session.stop_reason.to_s)
    na = ->(v, unit = '') { v.nil? ? 'N/A' : "#{v}#{unit}" }

    puts
    puts '=' * 64
    puts ' SESSION SUMMARY'
    puts '=' * 64
    puts " Stopped because   : #{reason}"
    puts " Observed          : #{fmt_clock(session.elapsed)} of #{fmt_clock(session.duration)}"
    puts " Device / package  : #{Config::UDID} / #{Config::PACKAGE_NAME}"
    puts " Telemetry samples : #{s[:samples]} (#{s[:errors]} errors)"
    puts " Avg FPS           : #{na.call(s[:avg_fps])}"
    puts " Min / Max FPS     : #{na.call(s[:min_fps])} / #{na.call(s[:max_fps])}"
    puts " Manual captures   : #{s[:captures]}"
    puts " CSV               : #{csv_path}"
    puts " Bug folders       : #{Config::BUG_CAPTURE_DIR}"
    puts '=' * 64
  end

  def main
    preflight!
    FileUtils.mkdir_p(Config::OUTPUT_DIR)
    FileUtils.mkdir_p(Config::BUG_CAPTURE_DIR)

    csv_path = File.join(Config::OUTPUT_DIR, "performance_#{Time.now.strftime('%Y%m%d_%H%M%S')}.csv")
    session  = Session.new(Config::SESSION_DURATION_SECONDS)
    stats    = Stats.new
    appium   = AppiumSession.new

    trap('INT') do
      # Second Ctrl+C = hard exit in case something is stuck.
      exit!(130) if session.stop_reason
      session.request_stop(:interrupt)
    end

    appium.start
    capture   = BugCapture.new(stats, appium)
    telemetry = TelemetryLogger.new(session, stats, csv_path)
    keys      = KeyListener.new(session, capture)

    Console.log("Observation started: #{fmt_clock(session.duration)} session, polling every " \
                "#{Config::POLLING_INTERVAL_SECONDS}s. Play the game - ENTER = capture a bug, q = quit.")
    telemetry.start
    keys.start

    until session.stop_requested?
      Console.status(status_line(session, stats))
      sleep 1
    end

    Console.finish_status
    Console.log('Stopping observer threads...')
    telemetry.stop
    capture.join_all
    keys.stop
    appium.quit
    print_summary(session, stats, csv_path)
  end
end

Observer.main if $PROGRAM_NAME == __FILE__
