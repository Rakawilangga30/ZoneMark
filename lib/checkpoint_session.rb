# frozen_string_literal: true

require_relative 'qa_core'
require_relative 'xlsx_exporter'

# Manages a single live QA checkpoint test run, collecting 1s SurfaceFlinger FPS
# samples into the active checkpoint bucket until the tester advances to the next.
class CheckpointRun
  attr_reader :id, :started_at, :udid, :device_name, :package_name, :app_version,
              :biome, :graphics, :costume, :poll_seconds, :checkpoints, :auto_mode,
              :xlsx_path, :csv_path

  def initialize(opts)
    @id           = Time.now.strftime('%Y%m%d_%H%M%S')
    @started_at   = Time.now
    @started_mono = mono
    @udid         = opts[:udid].to_s.strip
    @device_name  = opts[:device_name].to_s.strip
    @package_name = opts[:package_name].to_s.strip
    @app_version  = opts[:app_version].to_s.strip
    @biome        = opts[:biome].to_s.strip
    @graphics     = opts[:graphics].to_s.strip
    @costume      = opts[:costume].to_s.strip
    @poll_seconds = (opts[:poll_seconds] || 1.0).to_f.clamp(0.5, 10.0)
    @use_appium   = opts[:use_appium] == true

    list = Array(opts[:checkpoints]).map { |c| c.to_s.strip }.reject(&:empty?)
    @auto_mode   = list.empty?
    @checkpoints = @auto_mode ? [] : list

    @lock           = Mutex.new
    @running        = false
    @finished       = false
    @current_idx    = 0
    @active_samples = []
    @active_raw_fps = []
    @raw_samples    = []
    @rows           = []
    @recent_fps     = []
    @last_fps       = nil
    @layer_name     = nil
    @last_frame_ts  = nil
    @errors         = 0
    @captures       = 0
    @final_elapsed  = 0.0
    @adb_warning    = nil
    @stats_adapter  = Struct.new(:run_ref) do
      def count_capture
        run_ref.increment_captures
      end
    end.new(self)

    FileUtils.mkdir_p(Config::OUTPUT_DIR)
    FileUtils.mkdir_p(Config::BUG_CAPTURE_DIR)
    safe_tag = [@biome, @graphics].map { |s| s.gsub(/[^a-zA-Z0-9_-]/, '_') }.join('_')
    @csv_path  = File.join(Config::OUTPUT_DIR, "qa_#{safe_tag}_#{@id}.csv")
    @xlsx_path = File.join(Config::OUTPUT_DIR, "qa_#{safe_tag}_#{@id}.xlsx")
  end

  def start
    @lock.synchronize do
      return if @running || @finished

      @running = true
    end

    @appium = AppiumSession.new(udid: @udid, use_appium: @use_appium)
    @appium.start
    @capture = BugCapture.new(@stats_adapter, @appium, udid: @udid, package_name: @package_name)

    Console.log("Run started: #{@biome} [#{@graphics}] on #{@device_name} (#{@udid}) - #{@package_name}")
    @thread = Thread.new do
      Thread.current.report_on_exception = false
      poll_loop
    end
  end

  def stop!
    was_running = @lock.synchronize do
      return to_export_hash if @finished

      r = @running
      @running = false
      r
    end

    @thread&.join(Config::ADB_COMMAND_TIMEOUT_SECONDS + 3) if was_running
    @capture&.join_all(10)
    @appium&.quit

    @lock.synchronize do
      @final_elapsed = mono - @started_mono
      # If there are unsaved active samples in the current checkpoint, commit them on finish.
      commit_active_bucket_locked(skipped: false) unless @active_samples.empty?
      @finished = true
    end

    save_outputs!
    Console.log("Run finished & exported: #{@xlsx_path}")
    to_export_hash
  end

  def next_checkpoint!(skipped: false)
    @lock.synchronize do
      return nil unless @running

      row = commit_active_bucket_locked(skipped: skipped)
      @current_idx += 1
      row
    end
  end

  def undo_last_checkpoint!
    @lock.synchronize do
      return nil unless @running && !@rows.empty?

      last_row = @rows.pop
      @current_idx = [@current_idx - 1, 0].max
      # Restore numeric samples from the undone checkpoint back into active buffer
      restored = last_row.delete(:_numeric_samples) || []
      @active_samples = restored + @active_samples
      last_row
    end
  end

  def trigger_capture!
    return unless @capture

    zone = @lock.synchronize { current_zone_name_locked }
    @capture.trigger(reason: 'manual UI/hotkey trigger', checkpoint: zone)
  end

  def increment_captures
    @lock.synchronize { @captures += 1 }
  end

  def running?
    @lock.synchronize { @running }
  end

  def state_snapshot
    @lock.synchronize do
      active_nums = @active_samples
      active_stats = compute_stats(active_nums)
      {
        id: @id,
        running: @running,
        finished: @finished,
        elapsed_s: (@finished ? (@final_elapsed || 0.0) : (mono - @started_mono)).round(1),
        adb_warning: @adb_warning,
        udid: @udid,
        device_name: @device_name,
        package_name: @package_name,
        app_version: @app_version,
        biome: @biome,
        graphics: @graphics,
        costume: @costume,
        poll_seconds: @poll_seconds,
        auto_mode: @auto_mode,
        total_checkpoints: @checkpoints.size,
        current_index: @current_idx,
        current_zone: current_zone_name_locked,
        next_zone: next_zone_name_locked,
        last_fps: @last_fps,
        layer_name: @layer_name,
        recent_fps: @recent_fps.dup,
        active_sample_count: active_nums.size,
        active_range: active_stats[:range_str],
        active_avg: active_stats[:avg_fps],
        rows: @rows.map { |r| r.reject { |k, _| k == :_numeric_samples } },
        captures: @captures,
        recent_captures: @capture ? @capture.recent_captures : [],
        errors: @errors,
        csv_path: @csv_path,
        xlsx_path: @xlsx_path
      }
    end
  end

  def to_export_hash
    @lock.synchronize do
      {
        id: @id,
        udid: @udid,
        device_name: @device_name,
        package_name: @package_name,
        app_version: @app_version,
        biome: @biome,
        graphics: @graphics,
        costume: @costume,
        rows: @rows.map { |r| r.reject { |k, _| k == :_numeric_samples } },
        raw_samples: @raw_samples.dup,
        csv_path: @csv_path,
        xlsx_path: @xlsx_path
      }
    end
  end

  private

  def current_zone_name_locked
    if @current_idx < @checkpoints.size
      @checkpoints[@current_idx]
    else
      "CP #{@current_idx + 1}"
    end
  end

  def next_zone_name_locked
    nxt = @current_idx + 1
    if nxt < @checkpoints.size
      @checkpoints[nxt]
    else
      "CP #{nxt + 1}"
    end
  end

  def compute_stats(nums)
    if nums.empty?
      return { min_fps: nil, max_fps: nil, avg_fps: Parsers::NA, range_str: Parsers::NA, samples: 0 }
    end

    min_v = nums.min
    max_v = nums.max
    avg_v = (nums.sum / nums.size.to_f).round(1)
    min_i = min_v.round
    max_i = max_v.round
    range_str = min_i == max_i ? min_i.to_s : "#{min_i}-#{max_i}"
    { min_fps: min_v, max_fps: max_v, avg_fps: avg_v, range_str: range_str, samples: nums.size }
  end

  def commit_active_bucket_locked(skipped:)
    zone = current_zone_name_locked
    nums = skipped ? [] : @active_samples.dup
    stats = compute_stats(nums)
    row = {
      index: @rows.size + 1,
      zone: zone,
      range_str: skipped ? 'SKIP' : stats[:range_str],
      avg_fps: skipped ? 'SKIP' : stats[:avg_fps],
      min_fps: stats[:min_fps],
      max_fps: stats[:max_fps],
      samples: stats[:samples],
      _numeric_samples: nums
    }
    @rows << row
    @active_samples = []
    @final_elapsed = mono - @started_mono
    row
  end

  def poll_loop
    while running?
      started = mono
      sample_once
      sleep_until(started + @poll_seconds)
    end
  end

  def sleep_until(deadline)
    while mono < deadline && running?
      sleep [0.15, deadline - mono].min.clamp(0.01, 0.15)
    end
  end

  def sample_once
    layer = resolve_layer
    if layer.nil?
      record_fps_value(Parsers::NA)
      return
    end

    res = query_latency(layer)
    unless res.ok
      @layer_name    = nil
      @last_frame_ts = nil
      @lock.synchronize do
        @errors += 1
        @adb_warning = "Koneksi ADB bermasalah: #{res.err.strip}"
      end
      record_fps_value(Parsers::NA)
      return
    end

    timestamps = Parsers.surface_flinger_timestamps(res.out)
    if timestamps.empty?
      @layer_name    = nil
      @last_frame_ts = nil
      record_fps_value(Parsers::NA)
      return
    end

    @lock.synchronize { @adb_warning = nil }
    fps, @last_frame_ts = Parsers.calculate_fps(timestamps, @last_frame_ts)
    record_fps_value(fps)
  rescue StandardError => e
    @lock.synchronize { @errors += 1 }
    Console.log("FPS poll error: #{e.class}: #{e.message}", level: :warn)
  end

  def record_fps_value(fps)
    ts = Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')
    @lock.synchronize do
      return unless @running

      @last_fps = fps
      zone = current_zone_name_locked
      elapsed = (mono - @started_mono).round(1)
      @raw_samples << { zone: zone, timestamp: ts, elapsed_s: elapsed, fps: fps }
      if fps.is_a?(Numeric)
        @active_samples << fps
        @recent_fps << fps
        @recent_fps.shift while @recent_fps.size > 40
      end
    end
  end

  def resolve_layer
    return @layer_name if @layer_name

    res = Adb.run_for(@udid, 'shell', 'dumpsys', 'SurfaceFlinger', '--list')
    unless res.ok
      @lock.synchronize do
        @errors += 1
        @adb_warning = "Perangkat #{@udid} tidak merespons ADB: #{res.err.strip}"
      end
      return nil
    end

    @lock.synchronize { @adb_warning = nil }

    layers = Parsers.surface_flinger_layers(res.out)
    @layer_name = Parsers.pick_game_layer(layers, @package_name)
    Console.log("Tracking FPS layer: #{@layer_name}") if @layer_name
    @layer_name
  end

  def query_latency(layer)
    quoted = "'#{layer.gsub("'", "'\\''")}'"
    Adb.run_for(@udid, 'shell', "dumpsys SurfaceFlinger --latency #{quoted}")
  end

  def save_outputs!
    data = to_export_hash
    CSV.open(@csv_path, 'w') do |csv|
      csv << ['Biome', data[:biome], 'Graphics', data[:graphics], 'Version', data[:app_version],
              'Device', data[:device_name], 'Costume', data[:costume]]
      csv << ['Zone', 'Min FPS', 'Max FPS', 'Avg FPS', 'Samples']
      data[:rows].each do |row|
        min_v = row[:min_fps].is_a?(Numeric) ? row[:min_fps].round : row[:range_str]
        max_v = row[:max_fps].is_a?(Numeric) ? row[:max_fps].round : row[:range_str]
        csv << [row[:zone], min_v, max_v, row[:avg_fps], row[:samples]]
      end
    end
    XlsxExporter.generate([data], @xlsx_path)
  end
end

# Coordinates the active run and keeps completed runs from the same UI session
# so Low / Medium / High runs can be exported side-by-side into one Excel file.
class SessionManager
  def initialize
    @lock           = Mutex.new
    @active_run     = nil
    @completed_runs = []
  end

  def start_run(params)
    udid = params[:udid].to_s.strip
    raise ArgumentError, 'Perangkat Android belum dipilih. Colok USB dan klik Refresh ADB.' if udid.empty?

    state = Adb.run_for(udid, 'get-state', timeout: 5)
    unless state.ok && state.out.strip == 'device'
      detail = state.err.strip.empty? ? state.out.strip : state.err.strip
      detail = 'tidak terdeteksi' if detail.empty?
      raise ArgumentError, "Perangkat #{udid} tidak terhubung via ADB (#{detail}). " \
                           'Colok kabel USB, aktifkan USB Debugging, lalu klik Refresh ADB.'
    end

    stop_active_if_any
    run = CheckpointRun.new(params)
    @lock.synchronize { @active_run = run }
    run.start
    run.state_snapshot
  end

  def stop_run
    run = @lock.synchronize { @active_run }
    return nil unless run

    exported = run.stop!
    @lock.synchronize do
      @completed_runs << exported unless @completed_runs.any? { |r| r[:id] == exported[:id] }
    end
    run.state_snapshot
  end

  def next_checkpoint(skipped: false)
    run = @lock.synchronize { @active_run }
    raise 'Tidak ada sesi test yang sedang berjalan' unless run&.running?

    run.next_checkpoint!(skipped: skipped)
  end

  def undo_checkpoint
    run = @lock.synchronize { @active_run }
    raise 'Tidak ada sesi test yang sedang berjalan' unless run&.running?

    run.undo_last_checkpoint!
  end

  def trigger_capture
    run = @lock.synchronize { @active_run }
    raise 'Tidak ada sesi test yang sedang berjalan' unless run&.running?

    run.trigger_capture!
  end

  def clear_history
    @lock.synchronize { @completed_runs.clear }
  end

  def state
    run = @lock.synchronize { @active_run }
    completed = @lock.synchronize do
      @completed_runs.map do |r|
        {
          id: r[:id],
          biome: r[:biome],
          graphics: r[:graphics],
          device_name: r[:device_name],
          app_version: r[:app_version],
          costume: r[:costume],
          row_count: r[:rows].size,
          xlsx_path: r[:xlsx_path],
          csv_path: r[:csv_path]
        }
      end
    end

    {
      active_run: run&.state_snapshot,
      completed_runs: completed,
      logs: Console.recent_logs(40)
    }
  end

  def export_runs_xlsx(run_ids: nil)
    runs = select_runs(run_ids)
    raise 'Belum ada data run untuk di-export' if runs.empty?

    first = runs.first
    tag = first[:biome].to_s.gsub(/[^a-zA-Z0-9_-]/, '_')
    out_path = File.join(Config::OUTPUT_DIR, "qa_combined_#{tag}_#{Time.now.strftime('%Y%m%d_%H%M%S')}.xlsx")
    XlsxExporter.generate(runs, out_path)
    out_path
  end

  def export_latest_csv
    runs = select_runs(nil)
    raise 'Belum ada data run untuk di-export' if runs.empty?

    latest = runs.last
    return latest[:csv_path] if latest[:csv_path] && File.file?(latest[:csv_path])

    out_path = File.join(Config::OUTPUT_DIR, "qa_export_#{Time.now.strftime('%Y%m%d_%H%M%S')}.csv")
    CSV.open(out_path, 'w') do |csv|
      csv << ['Zone', 'Min FPS', 'Max FPS', 'Avg FPS', 'Samples']
      latest[:rows].each do |r|
        min_v = r[:min_fps].is_a?(Numeric) ? r[:min_fps].round : r[:range_str]
        max_v = r[:max_fps].is_a?(Numeric) ? r[:max_fps].round : r[:range_str]
        csv << [r[:zone], min_v, max_v, r[:avg_fps], r[:samples]]
      end
    end
    out_path
  end

  private

  def stop_active_if_any
    run = @lock.synchronize { @active_run }
    return unless run&.running?

    exported = run.stop!
    @lock.synchronize do
      @completed_runs << exported unless @completed_runs.any? { |r| r[:id] == exported[:id] }
    end
  end

  def select_runs(run_ids)
    @lock.synchronize do
      all = @completed_runs.dup
      if @active_run && !@active_run.running?
        snap = @active_run.to_export_hash
        all << snap unless all.any? { |r| r[:id] == snap[:id] }
      elsif @active_run&.running?
        all << @active_run.to_export_hash
      end

      return all if run_ids.nil? || run_ids.empty?

      all.select { |r| run_ids.include?(r[:id]) }
    end
  end
end
