# frozen_string_literal: true

require 'zip'
require 'time'

# Pure-Ruby Excel (.xlsx) generator using rubyzip.
# Lays out one or more runs (e.g. Low / Medium / High) side-by-side in the
# QA checkpoint table format, plus a second worksheet with raw 1s FPS samples.
module XlsxExporter
  module_function

  # Style indices in styles.xml
  STYLE_DEFAULT     = 0
  STYLE_TITLE       = 1 # Bold, centered, bordered, soft blue fill
  STYLE_SUBHEADER   = 2 # Bold, centered, bordered, gray fill
  STYLE_COL_HEADER  = 3 # Bold, centered, bordered, slate fill
  STYLE_CELL_LEFT   = 4 # Left-aligned, bordered
  STYLE_CELL_CENTER = 5 # Center-aligned, bordered
  STYLE_FOOTER_LBL  = 6 # Bold, centered, bordered, light gray
  STYLE_FOOTER_VAL  = 7 # Centered, bordered
  STYLE_CELL_TEXT   = 8 # Centered, bordered, explicit Text format (@) so ranges like 10-38 never become dates

  def generate(runs, output_path)
    raise ArgumentError, 'No runs to export' if runs.nil? || runs.empty?

    FileUtils.mkdir_p(File.dirname(output_path))
    shared = []
    shared_index = {}

    str_idx = lambda do |val|
      s = val.to_s
      return shared_index[s] if shared_index.key?(s)

      idx = shared.size
      shared << s
      shared_index[s] = idx
      idx
    end

    summary_xml = build_summary_sheet(runs, str_idx)
    raw_xml     = build_raw_sheet(runs, str_idx)
    styles_xml  = build_styles_xml
    shared_xml  = build_shared_strings_xml(shared)

    buf = Zip::OutputStream.write_buffer do |zos|
      write_entry(zos, '[Content_Types].xml', content_types_xml)
      write_entry(zos, '_rels/.rels', root_rels_xml)
      write_entry(zos, 'xl/workbook.xml', workbook_xml)
      write_entry(zos, 'xl/_rels/workbook.xml.rels', workbook_rels_xml)
      write_entry(zos, 'xl/styles.xml', styles_xml)
      write_entry(zos, 'xl/sharedStrings.xml', shared_xml)
      write_entry(zos, 'xl/worksheets/sheet1.xml', summary_xml)
      write_entry(zos, 'xl/worksheets/sheet2.xml', raw_xml)
    end

    File.binwrite(output_path, buf.string)
    output_path
  end

  def write_entry(zos, name, content)
    zos.put_next_entry(name)
    zos.write(content)
  end

  def col_letter(zero_based_col)
    n = zero_based_col + 1
    out = +''
    while n.positive?
      n, rem = (n - 1).divmod(26)
      out.prepend((65 + rem).chr)
    end
    out
  end

  def cell_ref(row_1based, col_0based)
    "#{col_letter(col_0based)}#{row_1based}"
  end

  def xml_esc(text)
    text.to_s
        .gsub('&', '&amp;')
        .gsub('<', '&lt;')
        .gsub('>', '&gt;')
        .gsub('"', '&quot;')
        .gsub("'", '&apos;')
  end

  def str_cell(row, col, val, style, str_idx)
    idx = str_idx.call(val)
    %(<c r="#{cell_ref(row, col)}" t="s" s="#{style}"><v>#{idx}</v></c>)
  end

  def num_cell(row, col, val, style)
    %(<c r="#{cell_ref(row, col)}" s="#{style}"><v>#{val}</v></c>)
  end

  def build_summary_sheet(runs, str_idx)
    # Each run occupies 3 columns: Zone | FPS (Min-Max) | Avg FPS
    # With 1 blank spacer column between runs.
    max_rows = runs.map { |r| r[:rows].size }.max || 0
    merges = []
    grid = Hash.new { |h, k| h[k] = {} }

    runs.each_with_index do |run, run_idx|
      base_col = run_idx * 4
      c0 = base_col
      c1 = base_col + 1
      c2 = base_col + 2

      # Row 1: Biome header
      grid[1][c0] = str_cell(1, c0, run[:biome].to_s.upcase, STYLE_TITLE, str_idx)
      grid[1][c1] = str_cell(1, c1, '', STYLE_TITLE, str_idx)
      grid[1][c2] = str_cell(1, c2, '', STYLE_TITLE, str_idx)
      merges << "#{cell_ref(1, c0)}:#{cell_ref(1, c2)}"

      # Row 2: Graphics preset header
      grid[2][c0] = str_cell(2, c0, run[:graphics].to_s, STYLE_SUBHEADER, str_idx)
      grid[2][c1] = str_cell(2, c1, '', STYLE_SUBHEADER, str_idx)
      grid[2][c2] = str_cell(2, c2, '', STYLE_SUBHEADER, str_idx)
      merges << "#{cell_ref(2, c0)}:#{cell_ref(2, c2)}"

      # Row 3: Column headers
      grid[3][c0] = str_cell(3, c0, 'Zone', STYLE_COL_HEADER, str_idx)
      grid[3][c1] = str_cell(3, c1, 'FPS (Min-Max)', STYLE_COL_HEADER, str_idx)
      grid[3][c2] = str_cell(3, c2, 'Avg FPS', STYLE_COL_HEADER, str_idx)

      # Checkpoint rows start at row 4
      run[:rows].each_with_index do |row_data, i|
        r = 4 + i
        grid[r][c0] = str_cell(r, c0, row_data[:zone], STYLE_CELL_LEFT, str_idx)
        grid[r][c1] = str_cell(r, c1, row_data[:range_str], STYLE_CELL_TEXT, str_idx)
        avg = row_data[:avg_fps]
        grid[r][c2] = if avg.is_a?(Numeric)
                        num_cell(r, c2, avg, STYLE_CELL_CENTER)
                      else
                        str_cell(r, c2, avg.to_s, STYLE_CELL_CENTER, str_idx)
                      end
      end

      footer_start = 4 + max_rows
      # Footer 1: Version
      r_ver = footer_start
      grid[r_ver][c0] = str_cell(r_ver, c0, 'Version', STYLE_FOOTER_LBL, str_idx)
      grid[r_ver][c1] = str_cell(r_ver, c1, run[:app_version].to_s.empty? ? 'N/A' : run[:app_version], STYLE_FOOTER_VAL, str_idx)
      grid[r_ver][c2] = str_cell(r_ver, c2, '', STYLE_FOOTER_VAL, str_idx)
      merges << "#{cell_ref(r_ver, c1)}:#{cell_ref(r_ver, c2)}"

      # Footer 2: Device
      r_dev = footer_start + 1
      grid[r_dev][c0] = str_cell(r_dev, c0, 'Device', STYLE_FOOTER_LBL, str_idx)
      grid[r_dev][c1] = str_cell(r_dev, c1, run[:device_name].to_s.empty? ? run[:udid] : run[:device_name], STYLE_FOOTER_VAL, str_idx)
      grid[r_dev][c2] = str_cell(r_dev, c2, '', STYLE_FOOTER_VAL, str_idx)
      merges << "#{cell_ref(r_dev, c1)}:#{cell_ref(r_dev, c2)}"

      # Footer 3: Costume / Notes
      r_cos = footer_start + 2
      grid[r_cos][c0] = str_cell(r_cos, c0, 'Costume / Note', STYLE_FOOTER_LBL, str_idx)
      grid[r_cos][c1] = str_cell(r_cos, c1, run[:costume].to_s.empty? ? '-' : run[:costume], STYLE_FOOTER_VAL, str_idx)
      grid[r_cos][c2] = str_cell(r_cos, c2, '', STYLE_FOOTER_VAL, str_idx)
      merges << "#{cell_ref(r_cos, c1)}:#{cell_ref(r_cos, c2)}"
    end

    cols_xml = +'<cols>'
    runs.each_index do |run_idx|
      base = run_idx * 4 + 1
      cols_xml << %(<col min="#{base}" max="#{base}" width="18" customWidth="1"/>)
      cols_xml << %(<col min="#{base + 1}" max="#{base + 1}" width="15" customWidth="1"/>)
      cols_xml << %(<col min="#{base + 2}" max="#{base + 2}" width="11" customWidth="1"/>)
      cols_xml << %(<col min="#{base + 3}" max="#{base + 3}" width="3" customWidth="1"/>)
    end
    cols_xml << '</cols>'

    rows_xml = +''
    grid.keys.sort.each do |r|
      rows_xml << %(<row r="#{r}">)
      grid[r].keys.sort.each { |c| rows_xml << grid[r][c] }
      rows_xml << '</row>'
    end

    merge_xml = if merges.empty?
                  ''
                else
                  %(<mergeCells count="#{merges.size}">) +
                    merges.map { |m| %(<mergeCell ref="#{m}"/>) }.join +
                    '</mergeCells>'
                end

    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        #{cols_xml}
        <sheetData>#{rows_xml}</sheetData>
        #{merge_xml}
      </worksheet>
    XML
  end

  def build_raw_sheet(runs, str_idx)
    headers = ['Run #', 'Biome', 'Graphics', 'Device', 'Version', 'Costume', 'Zone', 'Timestamp', 'Elapsed (s)', 'FPS']
    rows_xml = +'<row r="1">'
    headers.each_with_index { |h, c| rows_xml << str_cell(1, c, h, STYLE_COL_HEADER, str_idx) }
    rows_xml << '</row>'

    row_num = 2
    runs.each_with_index do |run, run_idx|
      Array(run[:raw_samples]).each do |sample|
        rows_xml << %(<row r="#{row_num}">)
        rows_xml << num_cell(row_num, 0, run_idx + 1, STYLE_CELL_CENTER)
        rows_xml << str_cell(row_num, 1, run[:biome], STYLE_CELL_CENTER, str_idx)
        rows_xml << str_cell(row_num, 2, run[:graphics], STYLE_CELL_CENTER, str_idx)
        rows_xml << str_cell(row_num, 3, run[:device_name], STYLE_CELL_LEFT, str_idx)
        rows_xml << str_cell(row_num, 4, run[:app_version], STYLE_CELL_CENTER, str_idx)
        rows_xml << str_cell(row_num, 5, run[:costume], STYLE_CELL_LEFT, str_idx)
        rows_xml << str_cell(row_num, 6, sample[:zone], STYLE_CELL_LEFT, str_idx)
        rows_xml << str_cell(row_num, 7, sample[:timestamp], STYLE_CELL_CENTER, str_idx)
        rows_xml << num_cell(row_num, 8, sample[:elapsed_s], STYLE_CELL_CENTER)
        fps = sample[:fps]
        rows_xml << if fps.is_a?(Numeric)
                      num_cell(row_num, 9, fps, STYLE_CELL_CENTER)
                    else
                      str_cell(row_num, 9, fps.to_s, STYLE_CELL_CENTER, str_idx)
                    end
        rows_xml << '</row>'
        row_num += 1
      end
    end

    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <cols>
          <col min="1" max="1" width="8" customWidth="1"/>
          <col min="2" max="6" width="16" customWidth="1"/>
          <col min="7" max="7" width="18" customWidth="1"/>
          <col min="8" max="8" width="24" customWidth="1"/>
          <col min="9" max="10" width="12" customWidth="1"/>
        </cols>
        <sheetData>#{rows_xml}</sheetData>
      </worksheet>
    XML
  end

  def build_shared_strings_xml(strings)
    items = strings.map { |s| %(<si><t xml:space="preserve">#{xml_esc(s)}</t></si>) }.join
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="#{strings.size}" uniqueCount="#{strings.size}">
        #{items}
      </sst>
    XML
  end

  def build_styles_xml
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2">
          <font><sz val="11"/><name val="Calibri"/></font>
          <font><b/><sz val="11"/><name val="Calibri"/></font>
        </fonts>
        <fills count="6">
          <fill><patternFill patternType="none"/></fill>
          <fill><patternFill patternType="gray125"/></fill>
          <fill><patternFill patternType="solid"><fgColor rgb="FFD9E1F2"/></patternFill></fill>
          <fill><patternFill patternType="solid"><fgColor rgb="FFEDEDED"/></patternFill></fill>
          <fill><patternFill patternType="solid"><fgColor rgb="FFD9D9D9"/></patternFill></fill>
          <fill><patternFill patternType="solid"><fgColor rgb="FFF2F2F2"/></patternFill></fill>
        </fills>
        <borders count="2">
          <border><left/><right/><top/><bottom/><diagonal/></border>
          <border>
            <left style="thin"><color auto="1"/></left>
            <right style="thin"><color auto="1"/></right>
            <top style="thin"><color auto="1"/></top>
            <bottom style="thin"><color auto="1"/></bottom>
            <diagonal/>
          </border>
        </borders>
        <cellStyleXfs count="1">
          <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
        </cellStyleXfs>
        <cellXfs count="9">
          <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
          <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="0" fontId="1" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="0" fontId="1" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="left" vertical="center"/></xf>
          <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="0" fontId="1" fillId="5" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
          <xf numFmtId="49" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
        </cellXfs>
      </styleSheet>
    XML
  end

  def content_types_xml
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
      </Types>
    XML
  end

  def root_rels_xml
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
      </Relationships>
    XML
  end

  def workbook_xml
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets>
          <sheet name="QA FPS Summary" sheetId="1" r:id="rId1"/>
          <sheet name="Raw Samples" sheetId="2" r:id="rId2"/>
        </sheets>
      </workbook>
    XML
  end

  def workbook_rels_xml
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
      </Relationships>
    XML
  end
end
