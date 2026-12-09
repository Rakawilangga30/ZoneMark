#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'socket'
require_relative 'lib/checkpoint_session'

$stdout.sync = true
$stderr.sync = true

# Minimal multi-threaded HTTP server for the local QA Dashboard UI.
class QaWebServer
  PUBLIC_DIR = File.join(__dir__, 'public')
  MIME_TYPES = {
    '.html' => 'text/html; charset=utf-8',
    '.js'   => 'application/javascript; charset=utf-8',
    '.css'  => 'text/css; charset=utf-8',
    '.json' => 'application/json; charset=utf-8',
    '.png'  => 'image/png',
    '.xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    '.csv'  => 'text/csv; charset=utf-8'
  }.freeze

  def initialize(port: Config::UI_PORT)
    @port    = port
    @biomes  = BiomeStore.new
    @manager = SessionManager.new
    @running = true
  end

  def start
    @server = TCPServer.new('127.0.0.1', @port)
    url = "http://127.0.0.1:#{@port}"
    Console.log("QA Dashboard UI berjalan di #{url}")
    open_browser(url) if ENV.fetch('QA_NO_BROWSER', 'false').downcase != 'true'

    trap('INT') { shutdown }

    while @running
      begin
        client = @server.accept
        Thread.new(client) do |sock|
          handle_client(sock)
        rescue StandardError => e
          Console.log("HTTP error: #{e.class}: #{e.message}", level: :warn)
        ensure
          sock&.close unless sock&.closed?
        end
      rescue IOError, Errno::EBADF
        break
      end
    end
  end

  def shutdown
    @running = false
    @manager.stop_run
    @server&.close unless @server&.closed?
  rescue StandardError
    nil
  end

  private

  def open_browser(url)
    return unless Gem.win_platform?

    system('cmd', '/c', 'start', '', url)
  end

  def handle_client(sock)
    request_line = sock.gets
    return unless request_line

    method, raw_target, = request_line.split(' ', 3)
    return unless method && raw_target

    headers = {}
    while (line = sock.gets)
      line = line.chomp
      break if line.empty?

      k, v = line.split(':', 2)
      headers[k.downcase.strip] = v.strip if k && v
    end

    len = headers['content-length'].to_i
    body = len.positive? ? sock.read(len) : ''
    path, query_str = raw_target.split('?', 2)
    query = parse_query(query_str)

    route(sock, method.upcase, path, query, body)
  end

  def parse_query(str)
    return {} if str.nil? || str.empty?

    str.split('&').each_with_object({}) do |pair, acc|
      k, v = pair.split('=', 2)
      acc[decode_uri(k)] = decode_uri(v.to_s) if k
    end
  end

  def decode_uri(s)
    s.tr('+', ' ').gsub(/%([0-9A-Fa-f]{2})/) { [Regexp.last_match(1)].pack('H2') }
  end

  def parse_json(body)
    return {} if body.nil? || body.strip.empty?

    JSON.parse(body, symbolize_names: true)
  end

  def route(sock, method, path, query, body)
    case [method, path]
    when ['GET', '/']
      serve_file(sock, File.join(PUBLIC_DIR, 'index.html'))
    when ['GET', '/api/devices']
      json_ok(sock, { adb_path: Config::ADB_PATH, devices: Adb.connected_devices })
    when ['GET', '/api/biomes']
      json_ok(sock, { biomes: @biomes.all })
    when ['POST', '/api/biomes']
      data = parse_json(body)
      updated = @biomes.save_biome(data[:name], data[:checkpoints])
      json_ok(sock, { biomes: updated })
    when ['DELETE', '/api/biomes']
      updated = @biomes.delete_biome(query['name'])
      json_ok(sock, { biomes: updated })
    when ['GET', '/api/state']
      json_ok(sock, @manager.state)
    when ['POST', '/api/session/start']
      data = parse_json(body)
      state = @manager.start_run(data)
      json_ok(sock, { active_run: state })
    when ['POST', '/api/session/next']
      data = parse_json(body)
      row = @manager.next_checkpoint(skipped: data[:skipped] == true)
      json_ok(sock, { committed: row, state: @manager.state })
    when ['POST', '/api/session/undo']
      undone = @manager.undo_last_checkpoint_safe
      json_ok(sock, { undone: undone, state: @manager.state })
    when ['POST', '/api/session/stop']
      state = @manager.stop_run
      json_ok(sock, { stopped: state, state: @manager.state })
    when ['POST', '/api/session/clear']
      @manager.clear_history
      json_ok(sock, { state: @manager.state })
    when ['POST', '/api/capture']
      @manager.trigger_capture
      json_ok(sock, { ok: true, state: @manager.state })
    when ['GET', '/api/export/xlsx']
      ids = query['ids']&.split(',')&.map(&:strip)&.reject(&:empty?)
      file_path = @manager.export_runs_xlsx(run_ids: ids)
      serve_download(sock, file_path)
    when ['GET', '/api/export/csv']
      file_path = @manager.export_latest_csv
      serve_download(sock, file_path)
    else
      json_err(sock, 404, "Not found: #{method} #{path}")
    end
  rescue ArgumentError, RuntimeError => e
    json_err(sock, 400, e.message)
  rescue StandardError => e
    json_err(sock, 500, "#{e.class}: #{e.message}")
  end

  def serve_file(sock, file_path)
    return json_err(sock, 404, 'File not found') unless File.file?(file_path)

    ext = File.extname(file_path).downcase
    content = File.binread(file_path)
    write_http(sock, 200, MIME_TYPES[ext] || 'application/octet-stream', content)
  end

  def serve_download(sock, file_path)
    return json_err(sock, 404, 'Export file not found') unless File.file?(file_path)

    ext = File.extname(file_path).downcase
    content = File.binread(file_path)
    headers = { 'Content-Disposition' => %(attachment; filename="#{File.basename(file_path)}") }
    write_http(sock, 200, MIME_TYPES[ext] || 'application/octet-stream', content, headers)
  end

  def json_ok(sock, payload)
    write_http(sock, 200, 'application/json; charset=utf-8', JSON.generate(payload))
  end

  def json_err(sock, code, msg)
    write_http(sock, code, 'application/json; charset=utf-8', JSON.generate({ error: msg }))
  end

  def write_http(sock, status, content_type, body, extra_headers = {})
    reason = { 200 => 'OK', 400 => 'Bad Request', 404 => 'Not Found', 500 => 'Internal Server Error' }[status] || 'OK'
    bytes = body.b
    hdrs = [
      "HTTP/1.1 #{status} #{reason}",
      "Content-Type: #{content_type}",
      "Content-Length: #{bytes.bytesize}",
      'Cache-Control: no-store',
      'Connection: close'
    ]
    extra_headers.each { |k, v| hdrs << "#{k}: #{v}" }
    sock.write(hdrs.join("\r\n") + "\r\n\r\n")
    sock.write(bytes)
  end
end

class SessionManager
  def undo_last_checkpoint_safe
    undo_checkpoint
  end
end

QaWebServer.new.start if $PROGRAM_NAME == __FILE__
