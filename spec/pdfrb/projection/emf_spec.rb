# frozen_string_literal: true

require "spec_helper"
require "eikogram-emf"
require "eikogram/emf/emr/binary/font"

RSpec.describe Pdfrb::Projection::Emf do
  def parse(name)
    Eikogram::Emf.parse(read_fixture("projection", "emf", "#{name}.emf"))
  end

  def pdf(projection)
    io = StringIO.new("".b)
    projection.document.write(io: io)
    io.string
  end

  # Copied verbatim from eikogram-emf's spec/fixtures/{emf,emf-color-text}.
  %w[test-023 test-027 test-152 text-align].each do |name|
    it "projects #{name} to a deterministic, Lens-valid PDF" do
      bytes = pdf(described_class.new(parse(name)))
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
      expect(pdf(described_class.new(parse(name)))).to eq(bytes)
    end
  end

  let(:projection) { described_class.new(parse(name)) }
  let(:page) { Eikogram::Pdf.parse(pdf(projection)).pages.first }
  let(:content) { page.decoded_content }

  context "with a world-transformed polygon" do
    let(:name) { "test-023" }

    def world_point(x, y)
      [(x * 0.9605532884597778) - 168.89959716796875, (y * 0.9402791261672974) - 82.50568389892578].join(" ")
    end

    it "maps the offset header bounds and composes the world transform with the page reflection" do
      expect(page.media_box).to eq([8, 8, 238, 143])
      expect(content.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(content).to include("#{world_point(311, 125)} m\n#{world_point(292, 109)} l")
    end

    it "paints with the selected pen, brush and default alternate rule" do
      expect(content).to include("0 0 0 RG\n1 w", "1 0.8 0.403921568627451 rg\n#{world_point(311, 125)} m",
                                 "#{world_point(348, 96)} l\nh\nB*")
    end

    it "reports unsupported records by type and source offset and keeps drawing" do
      expect(projection.warnings).to include(described_class::UnsupportedRecord.new(type_id: 70, offset: 152))
      expect(content).to include("#{world_point(311, 125)} m")
    end
  end

  context "with a polygon and a polyline" do
    let(:name) { "test-027" }

    def viewport_point(x, y)
      [x * (56.0 / 1464), y * (38.0 / 1005)].join(" ")
    end

    it "scales logical units into the viewport, then changes pens and strokes the open line" do
      expect(content.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 38 cm\n"])
      expect(content).to include("#{viewport_point(1429, 970)} m\n#{viewport_point(1199, 635)} l",
                                 "#{viewport_point(1429, 970)} l\nh\nB\n",
                                 "0.30980392156862746 0.011764705882352941 0.49411764705882355 RG\n8 w",
                                 "#{viewport_point(591, 485)} m\n#{viewport_point(573, 476)} l",
                                 "#{viewport_point(944, 696)} l\nS")
    end
  end

  context "with a bracketed Bézier path" do
    let(:name) { "test-152" }

    it "uses the extended pen and fills and strokes the entire figure once" do
      expect(page.media_box).to eq([74, -711, 326, -515])
      expect(content).to include("1 0 0 -1 0 -1226 cm", "0.3333333333333333 0 0 0.3333333333333333 0 0 cm",
                                 "15 w", "1 1 1 rg\n920 -2126 m\n280 -2126 280 -2126 280 -2126 c")
      expect(content.scan(/ c$/).size).to eq(11)
      expect(content.lines.grep(/^B/)).to eq(["B\n"])
    end
  end

  context "with ExtTextOutW" do
    let(:name) { "text-align" }

    it "draws upright aligned text and advances the current position under TA_UPDATECP" do
      expect(content).to include("64 40 m\n76 40 l\nS", "1 0 0 -1 167 110 cm",
                                 "1 0 0 -1 20 270 cm", "1 0 0 -1 86 270 cm")
      glyphs = content.scan(%r{1 0 0 1 (\d+) 0 Tm\n/F1 20 Tf\n\((.)\) Tj})
      expect(glyphs.map(&:last).join).to eq("L-topL-baseL-bottomC-topC-baseC-bottomR-topR-baseR-bottomupdate-cp")
      expect(glyphs.last(9).map(&:first)).to eq(%w[0 11 22 33 44 55 0 11 22])
      expect(page.resources[:Font]).not_to be_nil
    end
  end

  describe "record sequences" do
    let(:box) { { left: 10, top: 20, right: 120, bottom: 75 } }
    let(:points) { [{ x: 10, y: 20 }, { x: 30, y: 40 }, { x: 50, y: 60 }] }

    def records
      Eikogram::Emf::Emr::Binary::Records
    end

    def adapter(*wires)
      wrapped = wires.map { |wire| Eikogram::Emf::Model::Emr::Records::WireAdapter.new(wire: wire) }
      model = Eikogram::Emf::Model::Metafile.new(format: :emf, header: parse("test-023").header, records: wrapped)
      described_class.new(model)
    end

    def project(*wires)
      Eikogram::Pdf.parse(pdf(adapter(*wires))).pages.first.decoded_content
    end

    def positioned_text(dx)
      records::ExtTextOutW.new(i_type: 84, ptl_reference: points.first, n_chars: 3,
                               off_string: 76, off_dx: 84, trailing: "A\0B\0C\0\0\0".b + dx.pack("l<*"))
    end

    def ansi_text(bytes)
      records::ExtTextOutA.new(i_type: 83, n_chars: bytes.bytesize, off_string: 76, trailing: bytes.b)
    end

    def text_pair(text, dx: [10, 10])
      records::ExtTextOutW.new(i_type: 84, n_chars: 2, off_string: 76, off_dx: 80,
                               trailing: text.encode("UTF-16LE").b + dx.pack("l<*"))
    end

    def aligned_runs(mode, *runs)
      project(records::SetTextAlign.new(text_align_mode: mode), records::MoveToEx.new(origin: { x: 100, y: 50 }),
              *runs, records::LineTo.new(origin: { x: 0, y: 0 }))
    end

    def font_projection(*runs, **attributes)
      font = Eikogram::Emf::Emr::Binary::LogFont.new(height: -20, **attributes)
      adapter(records::CreateFontIndirectW.new(i_type: 82, ih_object: 1, body: font.to_binary_s),
              records::SelectObject.new(ih_object: 1), *runs)
    end

    it "warns instead of interpreting symbol glyphs as letters in either ExtTextOut variant" do
      wide = records::ExtTextOutW.new(i_type: 84, n_chars: 3, off_string: 76, trailing: "abc".encode("UTF-16LE").b)
      result = font_projection(wide, ansi_text("abc"), char_set: 2)
      expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 84, offset: nil),
                                     described_class::UnsupportedRecord.new(type_id: 83, offset: nil)])
      expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).not_to include("BT")
    end

    [{ escapement: 900, orientation: 900 }, { escapement: -450 }, { orientation: 900 }].each do |angles|
      it "warns instead of painting horizontal text for #{angles}" do
        result = font_projection(text_pair("AB"), **angles)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 84, offset: nil)])
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).not_to include("BT")
      end
    end

    [{ underline: 1 }, { strike_out: 1 }, { width: 12 }, { facename: "Unlisted".ljust(32, "\0").codepoints }].each do |attributes|
      it "reports the font record when approximating #{attributes.keys.first}" do
        result = font_projection(ansi_text("abc"), **attributes)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 82, offset: nil)])
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to include("(abc) Tj")
      end
    end

    it "decodes ANSI with the selected Russian font and warns for Cyrillic outside WinAnsi" do
      font = Eikogram::Emf::Emr::Binary::LogFont.new(char_set: 204, height: -12)
      result = adapter(records::CreateFontIndirectW.new(ih_object: 1, body: font.to_binary_s),
                       records::SaveDc.new, records::SelectObject.new(ih_object: 1),
                       ansi_text("\xC0"), ansi_text("\x88"), records::RestoreDc.new(saved_dc: -1),
                       ansi_text("\xC0"))
      expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 83, offset: nil)])
      # Windows-1251 0x88 is the euro (WinAnsi 0x80). Restoring the default
      # font makes 0xC0 a Latin capital A with grave again.
      stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
      expect(stream.lines.grep(/ Tj$/)).to eq(["(\x80) Tj\n".b, "(\xC0) Tj\n".b])
    end

    it "advances TA_UPDATECP by all signed distances even when the glyphs cannot be encoded" do
      skipped = text_pair("АБ", dx: [17, -3])
      result = adapter(records::SetTextAlign.new(text_align_mode: 25), records::MoveToEx.new(origin: points.first),
                       skipped, positioned_text([3, 4, 5]), records::LineTo.new(origin: points.last))
      expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 84, offset: nil)])
      stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
      expect(stream).to include("1 0 0 -1 24 20 cm", "36 20 m\n50 60 l")
      expect(stream.lines.grep(/ Tj$/)).to eq(["(A) Tj\n", "(B) Tj\n", "(C) Tj\n"])
    end

    it "moves TA_RIGHT | TA_UPDATECP to the left edge after each run" do
      stream = aligned_runs(3, text_pair("AB"), text_pair("CD"))
      expect(stream.scan(/^1 0 0 -1 (\d+) 58\.616 cm$/).flatten).to eq(%w[80 60])
      expect(stream).to include("60 50 m\n0 0 l\nS")
    end

    it "keeps TA_CENTER | TA_UPDATECP at the center of the run" do
      stream = aligned_runs(7, text_pair("AB"))
      expect(stream).to include("1 0 0 -1 90 58.616 cm", "100 50 m\n0 0 l\nS")
    end

    it "moves left by the signed advance of a skipped right-aligned run" do
      stream = aligned_runs(3, text_pair("АБ", dx: [17, -3]))
      expect(stream).not_to include("BT")
      expect(stream).to include("86 50 m\n0 0 l\nS")
    end

    it "keeps the current position for a skipped centered run" do
      stream = aligned_runs(7, text_pair("АБ"))
      expect(stream).not_to include("BT")
      expect(stream).to include("100 50 m\n0 0 l\nS")
    end

    it "keeps a cosmetic pen one device unit wide under a tenfold world transform" do
      stream = project(records::CreatePen.new(ih_pen: 1, width: { x: 1 }), records::SelectObject.new(ih_object: 1),
                       records::SetWorldTransform.new(xform: { m11: 10, m22: 10 }),
                       records::LineTo.new(origin: { x: 10, y: 7 }))
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(stream).to include("1 w\n", "0 0 m\n100 70 l\nS")
    end

    it "uses a solid stroke for an all-zero user dash array while preserving valid zero entries" do
      line = records::Polyline.new(cptl: 3, aptl: points)
      pen = { pen_style: 0x10007, width: 3, num_style_entries: 2, color: { blue: 255 } }
      stream = project(records::ExtCreatePen.new(**pen, ih_pen: 1, style_entries: [0, 0]),
                       records::SelectObject.new(ih_object: 1), line,
                       records::ExtCreatePen.new(**pen, ih_pen: 2, style_entries: [0, 4]),
                       records::SelectObject.new(ih_object: 2), line)
      expect(stream.lines.grep(/ d$/)).to eq(["[0 4] 0 d\n"])
      expect(stream.scan("0 0 1 RG\n3 w\n").size).to eq(2)
      expect(stream.scan("50 60 l\nS\n").size).to eq(2)
    end

    it "keeps WHITE_BRUSH selectable after DeleteObject on its stock handle" do
      result = adapter(records::SelectObject.new(i_type: 37, ih_object: 0x80000004),
                       records::DeleteObject.new(i_type: 40, ih_object: 0x80000000),
                       records::SelectObject.new(i_type: 37, ih_object: 0x80000000), records::Rectangle.new(rcl_box: box))
      expect(result.warnings).to be_empty
      expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to include("1 g\n10 20 110 55 re\nB*")
    end

    it "maps cosmetic pen geometry through a nonuniform viewport but scales geometric strokes with it" do
      line = records::Polyline.new(cptl: 3, aptl: points)
      stream = project(records::SetMapMode.new(map_mode: 8), records::SetWindowExtEx.new(extent: { cx: 2, cy: 2 }),
                       records::SetViewportExtEx.new(extent: { cx: 6, cy: 4 }),
                       records::ExtCreatePen.new(ih_pen: 1, pen_style: 1, width: 1),
                       records::SelectObject.new(ih_object: 1), line,
                       records::ExtCreatePen.new(ih_pen: 2, pen_style: 0x10000, width: 1),
                       records::SelectObject.new(ih_object: 2), line)
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n", "3 0 0 2 0 0 cm\n"])
      expect(stream).to include("1 w\n[3 1] 0 d", "30 40 m\n90 80 l\n150 120 l\nS\nQ\nq\n3 0 0 2 0 0 cm",
                                "10 20 m\n30 40 l\n50 60 l\nS")
    end

    it "warns about unsupported text outlines without painting an aborted path" do
      result = adapter(records::BeginPath.new, positioned_text([5, 10, 15]), records::AbortPath.new)
      expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 84, offset: nil)])
      expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to eq("1 0 0 -1 0 151 cm\n")
    end

    it "skips opaque ANSI text in a clip path while retaining its other geometry" do
      text = records::ExtTextOutA.new(i_type: 83, n_chars: 3, off_string: 76, f_options: 6,
                                      rcl: box, trailing: "Hi!\0".b)
      result = adapter(records::BeginPath.new, text, records::Rectangle.new(rcl_box: box),
                       records::EndPath.new, records::SelectClipPath.new(region_mode: 5),
                       records::Polyline.new(cptl: 3, aptl: points))
      expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: 83, offset: nil)])
      stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
      expect(stream).to start_with("1 0 0 -1 0 151 cm\nq\n10 20 110 55 re\nW*\nn\n")
      expect(stream).not_to include("BT")
    end

    it "places each glyph at its cumulative Dx even when two runs have the same width" do
      first = project(positioned_text([4, 13, 3]))
      second = project(positioned_text([11, 6, 3]))
      expect(first.lines.grep(/ Tm$/)).to eq(["1 0 0 1 0 0 Tm\n", "1 0 0 1 4 0 Tm\n", "1 0 0 1 17 0 Tm\n"])
      expect(second.lines.grep(/ Tm$/)).to eq(["1 0 0 1 0 0 Tm\n", "1 0 0 1 11 0 Tm\n", "1 0 0 1 17 0 Tm\n"])
    end

    it "keeps glyphs at full scale for signed Dx values with zero net advance" do
      stream = project(records::SetTextAlign.new(text_align_mode: 25), records::MoveToEx.new(origin: points.first),
                       positioned_text([-7, 7, 0]), records::LineTo.new(origin: points.last))
      expect(stream).to include("1 0 0 -1 10 20 cm", "1 0 0 1 -7 0 Tm", "10 20 m\n50 60 l")
      expect(stream.lines.grep(/ Tj$/)).to eq(["(A) Tj\n", "(B) Tj\n", "(C) Tj\n"])
    end

    it "intersects a rectangle with a closed path and restores the original clip and selections" do
      polygon = records::Polygon.new(cptl: 3, aptl: points)
      stream = project(records::SaveDc.new, records::IntersectClipRect.new(rcl_clip: box),
                       records::BeginPath.new, records::MoveToEx.new(origin: points.first),
                       records::PolylineTo.new(cptl: 2, aptl: points.drop(1)), records::CloseFigure.new,
                       records::EndPath.new, records::SelectClipPath.new(region_mode: 1),
                       records::SelectObject.new(ih_object: 0x80000008), polygon,
                       records::RestoreDc.new(saved_dc: -1), polygon)
      expect(stream).to include("10 20 110 55 re\nW\nn\n10 20 m\n30 40 l\n50 60 l\nh\nW*\nn", "h\nf*\nQ")
      expect(stream.scan(/^W/).size).to eq(2)
      expect(stream).to end_with("h\nB*\nQ\n")
    end

    it "keeps a finished path separate from other drawing and discards aborted figures" do
      stream = project(records::BeginPath.new, records::MoveToEx.new(origin: points.first),
                       records::LineTo.new(origin: points.last), records::AbortPath.new,
                       records::BeginPath.new, records::Rectangle.new(rcl_box: box), records::EndPath.new,
                       records::PolyBezier.new(cptl: 4, aptl: points + [points.first]), records::FillPath.new)
      expect(stream).to include("10 20 m\n30 40 50 60 10 20 c\nS", "10 20 110 55 re\nf*")
      expect(stream).not_to include("50 60 l")
    end

    it "strokes mixed line and Bézier segments and closes the last PolyDraw16 figure" do
      stream = project(records::BeginPath.new,
                       records::PolyDraw16.new(cpts: 5, apts: points + points.take(2), ab_types: [6, 2, 4, 4, 5]),
                       records::EndPath.new, records::StrokePath.new)
      expect(stream).to include("10 20 m\n30 40 l\n50 60 10 20 30 40 c\nh\nS")
    end

    it "uses one paint operation for multiple polygons and respects a null brush and dashed pen" do
      stream = project(records::CreatePen.new(ih_pen: 1, pen_style: 1, width: { x: 2 }, color: { red: 255 }),
                       records::SelectObject.new(ih_object: 1), records::SelectObject.new(ih_object: 0x80000005),
                       records::PolyPolygon16.new(n_polys: 2, a_poly_counts: [3, 3], c_pts_total: 6,
                                                  apts: points + points.reverse))
      expect(stream).to include("1 0 0 RG\n2 w", "[6 2] 0 d", "50 60 l\nh\n50 60 m", "10 20 l\nh\nS")
    end

    it "replaces an exclusion clip and keeps the new clip fixed when the world transform changes" do
      line = records::Polyline.new(cptl: 3, aptl: points)
      stream = project(records::ExcludeClipRect.new(rcl_clip: box), line,
                       records::BeginPath.new, records::Rectangle.new(rcl_box: box), records::EndPath.new,
                       records::SelectClipPath.new(region_mode: 5),
                       records::SetWorldTransform.new(xform: { m11: 2, m22: 2 }), line)
      expect(stream).to include("8 8 230 135 re\n10 20 110 55 re\nW*\nn", "Q\nq\n10 20 110 55 re\nW*\nn",
                                "20 40 m\n60 80 l\n100 120 l\nS")
      expect(stream.scan(/^W/).size).to eq(2)
    end

    it "replaces, multiplies and resets world transforms without accumulating PDF matrices" do
      line = records::Polyline.new(cptl: 3, aptl: points)
      shift = { m11: 1, m22: 1, dx: 4, dy: 7 }
      scale = { m11: 2, m22: 3 }
      stream = project(records::SetWorldTransform.new(xform: shift),
                       records::ModifyWorldTransform.new(xform: scale, modify_mode: 2), line,
                       records::SetWorldTransform.new(xform: shift),
                       records::ModifyWorldTransform.new(xform: scale, modify_mode: 3), line,
                       records::ModifyWorldTransform.new(modify_mode: 1), line)
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(stream.scan(/^(?:\d+ \d+ [ml]\n)+/)).to eq(["24 67 m\n64 127 l\n104 187 l\n",
                                                         "28 81 m\n68 141 l\n108 201 l\n",
                                                         "10 20 m\n30 40 l\n50 60 l\n"])
    end

    it "clips ANSI text to its opaque rectangle and uses the selected text color" do
      stream = project(records::SetTextColor.new(color: { blue: 255 }),
                       records::ExtTextOutA.new(ptl_reference: points.first, n_chars: 3, off_string: 76,
                                                f_options: 6, rcl: box, trailing: "Hi!\0".b))
      expect(stream).to include("10 20 110 55 re\nf\n10 20 110 55 re\nW\nn", "0 0 1 rg\nBT", "(Hi!) Tj")
    end
  end
end
