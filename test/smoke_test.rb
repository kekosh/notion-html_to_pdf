# frozen_string_literal: true

# 合成の Notion エクスポートを ZIP にしてツールを通し、出来た PDF を確かめる
require 'bundler/setup'
require 'minitest/autorun'
require 'pdf-reader'
require 'zip'
require 'tmpdir'
require 'open3'
require 'rbconfig'

class SmokeTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  FIXTURE = File.join(__dir__, 'fixtures', 'notion_export')
  SUBPAGES = { '子ページA (Alpha)' => 'Alpha', '孫ページ (Gamma)' => 'Gamma', '子ページB (Beta)' => 'Beta' }.freeze

  def test_zip_to_pdf
    Dir.mktmpdir('n2p_smoke_') do |dir|
      zip_path = File.join(dir, 'Export.zip')
      build_zip(zip_path)
      assert utf8_flagged_entries(zip_path).empty?, 'ZIP のエントリに UTF-8 フラグが立っている'

      out, status = Bundler.with_original_env do
        Open3.capture2e(RbConfig.ruby, File.join(ROOT, 'notion-html_to_pdf.rb'), zip_path, '-o', File.join(dir, 'out.pdf'))
      end
      assert status.success?, "終了コード #{status.exitstatus}\n#{out}"

      pdf = Dir.glob(File.join(dir, '*_out.pdf')).first
      refute_nil pdf, "PDF が無い\n#{out}"
      reader = PDF::Reader.new(pdf)

      # ルート2ページ([改ページ]で分かれる) + サブページ3つ
      assert_equal 5, reader.page_count
      assert_operator image_count(reader), :>=, 1

      titles = outline_titles(reader)
      SUBPAGES.each_key { |t| assert_includes titles, t }

      text = reader.pages.map(&:text).join("\n")
      SUBPAGES.each_value { |marker| assert_includes text, marker }
    end
  end

  private

  # Notion と同じく、UTF-8 の名前を UTF-8 フラグ無しで書く
  def build_zip(zip_path)
    Zip.unicode_names = false
    Zip::File.open(zip_path, create: true) do |zip|
      Dir.glob('**/*', base: FIXTURE).sort.each do |rel|
        src = File.join(FIXTURE, rel)
        name = rel.unicode_normalize(:nfc)
        File.directory?(src) ? zip.mkdir(name) : zip.add(name, src)
      end
    end
  end

  # セントラルディレクトリを直に読み、汎用フラグのビット11が立つエントリ名を返す
  def utf8_flagged_entries(zip_path)
    data = File.binread(zip_path)
    flagged = []
    pos = 0
    while (pos = data.index("PK\x01\x02".b, pos))
      flags, = data[pos + 8, 2].unpack('v')
      name_len, extra_len, comment_len = data[pos + 28, 6].unpack('v3')
      flagged << data[pos + 46, name_len] if flags & 0x800 != 0
      pos += 46 + name_len + extra_len + comment_len
    end
    flagged
  end

  def image_count(reader)
    reader.pages.sum { |page| page.xobjects.values.count { |x| x.hash[:Subtype] == :Image } }
  end

  def outline_titles(reader)
    objects = reader.objects
    outlines = objects.deref(objects.deref(objects.trailer[:Root])[:Outlines])
    titles = []
    walk = lambda do |ref|
      while ref
        item = objects.deref(ref)
        titles << decode_pdf_string(objects.deref(item[:Title]))
        walk.call(item[:First])
        ref = item[:Next]
      end
    end
    walk.call(outlines && outlines[:First])
    titles
  end

  def decode_pdf_string(str)
    s = str.b
    return s.force_encoding('UTF-16BE')[1..].encode('UTF-8') if s.start_with?("\xFE\xFF".b)

    s.force_encoding('UTF-8')
  end
end
