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
  %w[test-023 test-027 test-152 text-align].each do |fixture|
    it "projects #{fixture} to a deterministic, Lens-valid PDF" do
      bytes = pdf(described_class.new(parse(fixture)))
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
      expect(pdf(described_class.new(parse(fixture)))).to eq(bytes)
    end
  end

  describe "EMF fixtures" do
    let(:projection) { described_class.new(parse(name)) }
    let(:page) { Eikogram::Pdf.parse(pdf(projection)).pages.first }
    let(:content) { page.decoded_content }

    context "with aligned ExtTextOutW runs" do
      let(:name) { "text-align" }

      it "draws upright Helvetica glyphs at their explicit advances" do
        glyphs = content.scan(%r{^BT\n1 0 0 1 (\d+) 0 Tm\n/F1 20 Tf\n\((.)\) Tj\nET$})
        expect(glyphs.map(&:last).join).to eq("L-topL-baseL-bottomC-topC-baseC-bottomR-topR-baseR-bottomupdate-cp")
        expect(glyphs.last(9).map(&:first)).to eq(%w[0 11 22 33 44 55 0 11 22])
        expect(projection.document.fonts["Helvetica"]).to eq(:F1)
        expect(page.resources[:Font]).not_to be_nil
        expect(content).to include("64 40 m\n76 40 l\nS\n", "70 34 m\n70 46 l\nS\n")
        expect(projection.warnings.map(&:type_id).uniq).to eq([18])
      end

      it "offsets left, centered and right origins for top, baseline and bottom and honors TA_UPDATECP" do
        origins = content.scan(/^1 0 0 -1 ([\d.]+) ([\d.]+) cm$/).drop(1)
        expected = [
          %w[70 54.36], %w[70 110], %w[70 175.86],
          %w[172.5 54.36], %w[167 110], %w[156 175.86],
          %w[275 54.36], %w[264 110], %w[242 175.86],
          %w[20 270], %w[86 270]
        ]
        expect(origins).to eq(expected)
      end
    end

    context "with a world-transformed polygon" do
      let(:name) { "test-023" }

      it "maps the offset header bounds and composes the world transform with the page reflection" do
        expect(page.media_box).to eq([8, 8, 238, 143])
        world = "0.9605532884597778 0 0 0.9402791261672974 -168.89959716796875 -82.50568389892578 cm\n"
        expect(content.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n", world])
      end

      it "paints with the selected pen, brush and default alternate rule" do
        expect(content).to include("0 0 0 RG\n1 w", "1 0.8 0.403921568627451 rg\n311 125 m\n292 109 l",
                                   "348 96 l\nh\nB*")
      end

      it "reports unsupported records by type and source offset and keeps drawing" do
        expect(projection.warnings).to include(described_class::UnsupportedRecord.new(type_id: 70, offset: 152))
        expect(content).to include("311 125 m")
      end
    end

    context "with a polygon and a polyline" do
      let(:name) { "test-027" }

      it "maps both figures into the viewport, changes pens and strokes the open line" do
        expect(page.media_box).to eq([1, 1, 55, 37])
        expect(content).to start_with("1 0 0 -1 0 38 cm\n")
        expect(content.scan("#{56.0 / 1464} 0 0 #{38.0 / 1005} 0 0 cm\n").size).to eq(2)
        expect(content).to include("1429 970 m\n1199 635 l", "1429 970 l\nh\nB\n",
                                   "0.30980392156862746 0.011764705882352941 0.49411764705882355 RG\n8 w",
                                   "591 485 m\n573 476 l", "944 696 l\nS")
      end
    end

    context "with a bracketed Bézier path" do
      let(:name) { "test-152" }

      it "closes, fills and strokes all eleven Bézier segments once with the extended pen" do
        expect(page.media_box).to eq([74, -711, 326, -515])
        expect(content).to include("1 0 0 -1 0 -1226 cm", "0.3333333333333333 0 0 0.3333333333333333 0 0 cm",
                                   "15 w", "1 1 1 rg\n920 -2126 m\n280 -2126 280 -2126 280 -2126 c")
        expect(content.scan(/ c$/).size).to eq(11)
        expect(content).to end_with("920 -2126 c\nh\nB\nQ\n")
        expect(content.lines.grep(/^[BSf]/)).to eq(["B\n"])
      end

      it "warns only for the background mode" do
        expect(projection.warnings).to eq([described_class::UnsupportedRecord.new(18, 128)])
      end
    end
  end

  describe "record sequences" do
    let(:points) { [{ x: 10, y: 20 }, { x: 30, y: 40 }, { x: 50, y: 60 }] }
    let(:line) { records::Polyline.new(cptl: 3, aptl: points) }
    let(:polygon) { records::Polygon.new(cptl: 3, aptl: points) }
    let(:header) { parse("test-023").header }

    def records
      Eikogram::Emf::Emr::Binary::Records
    end

    def adapter(*wires)
      wrapped = wires.map { |wire| Eikogram::Emf::Model::Emr::Records::WireAdapter.new(wire: wire) }
      model = Eikogram::Emf::Model::Metafile.new(format: :emf, header: header, records: wrapped)
      described_class.new(model)
    end

    def project(*wires)
      Eikogram::Pdf.parse(pdf(adapter(*wires))).pages.first.decoded_content
    end

    def bracket(*wires)
      [records::BeginPath.new, *wires, records::EndPath.new]
    end

    describe "text" do
      let(:box) { { left: 10, top: 1, right: 15, bottom: 50 } }

      def wide_text(text, **fields)
        bytes = text.encode("UTF-16LE").b
        records::ExtTextOutW.new(i_type: 84, ptl_reference: points.first, n_chars: bytes.bytesize / 2,
                                 off_string: 76, trailing: bytes, **fields)
      end

      def ansi_text(bytes, dx: nil, options: 0)
        trailing = bytes.b
        if dx
          trailing << ("\0" * (-bytes.bytesize % 4))
          offset = 76 + trailing.bytesize
          trailing << dx.pack("l<*")
        end
        records::ExtTextOutA.new(i_type: 83, ptl_reference: points.first, n_chars: bytes.bytesize,
                                 off_string: 76, off_dx: offset || 0, f_options: options, trailing: trailing)
      end

      def select_font(**attributes)
        font = Eikogram::Emf::Emr::Binary::LogFont.new(height: -20, **attributes)
        [records::CreateFontIndirectW.new(i_type: 82, ih_object: 1, body: font.to_binary_s),
         records::SelectObject.new(i_type: 37, ih_object: 1)]
      end

      def expect_skipped(result, type)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type, nil)])
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to eq(project)
      end

      [{ escapement: -450 }, { orientation: 900 }].each do |angles|
        it "warns once without painting rotated text with #{angles}" do
          expect_skipped(adapter(*select_font(**angles), wide_text("AB")), 84)
        end
      end

      it "warns once without painting Symbol charset bytes as letters" do
        expect_skipped(adapter(*select_font(char_set: 2), ansi_text("AB")), 83)
      end

      it "warns once and skips the entire run containing a non-WinAnsi glyph" do
        expect_skipped(adapter(wide_text("AЖ")), 84)
      end

      it "warns once without painting text requested as path outlines" do
        expect_skipped(adapter(*bracket(wide_text("AB")), records::FillPath.new), 84)
      end

      [[134, "5\xA1\xC034", "5±34"], [128, "A\x81\x7EBC", "A×BC"]].each do |charset, input, text|
        it "combines byte advances for a two-byte character in charset #{charset}" do
          run = ansi_text(input, dx: [10, 20, 0, 10, 10])
          result = adapter(*select_font(char_set: charset), run)
          expect(result.warnings).to be_empty
          stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
          expect(stream.scan(/^1 0 0 1 (\d+) 0 Tm$/).flatten).to eq(%w[0 10 30 40])
          expect(stream.scan(/^\((.)\) Tj$/).join).to eq(text.encode("Windows-1252").b)
        end
      end

      it "sums signed distances from both bytes of each multibyte character" do
        run = ansi_text("\xA1\xC0\xA1\xC0X", dx: [13, -3, 4, 12, 6])
        stream = project(*select_font(char_set: 134), run)
        expect(stream.scan(/^1 0 0 1 (-?\d+) 0 Tm$/).flatten).to eq(%w[0 10 26])
      end

      def expect_position_after_skip(*skipped, x:, y:)
        result = adapter(records::MoveToEx.new(origin: { x: 100, y: 100 }), records::SetTextAlign.new(text_align_mode: 1),
                         *skipped, ansi_text("C", dx: [15]))
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(83, nil)])
        stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
        expect(stream.lines.grep(/ Tj$/)).to eq(["(C) Tj\n"])
        expect(stream).to include("1 0 0 -1 #{x} #{y + 8.616} cm\n")
      end

      it "advances TA_UPDATECP past skipped path outlines" do
        expect_position_after_skip(*bracket(ansi_text("AB", dx: [15, 15])), x: 130, y: 100)
      end

      it "advances TA_UPDATECP past skipped glyph indices" do
        expect_position_after_skip(ansi_text("AB", dx: [15, 15], options: 0x10), x: 130, y: 100)
      end

      it "advances TA_UPDATECP by the signed x and y pairs of a skipped ETO_PDY run" do
        expect_position_after_skip(ansi_text("AB", dx: [35, -7, -5, 2], options: 0x2000), x: 130, y: 95)
      end

      [[100, -100, 110, 62.384], [-100, 100, 90, 22.384], [-200, -300, 80, 85.152]].each do |cx, cy, x, y|
        it "keeps GM_COMPATIBLE text upright and left to right in a #{cx} by #{cy} viewport" do
          result = adapter(records::SetMapMode.new(map_mode: 8),
                           records::SetWindowExtEx.new(extent: { cx: 100, cy: 100 }),
                           records::SetViewportExtEx.new(extent: { cx: cx, cy: cy }),
                           records::SetViewportOrgEx.new(origin: { x: 100, y: 100 }),
                           wide_text("AB", i_graphics_mode: 1))
          expect(result.warnings).to be_empty
          stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
          expect(stream).to include("(AB) Tj")
          matrix = Eikogram::Pdf::Model::Matrix
          placement = stream.lines.grep(/ (?:cm|Tm)$/).reduce(matrix.identity) do |ctm, op|
            ctm * matrix.new(*op.split.take(6).map(&:to_f))
          end
          expect(placement.to_a.first(4)).to eq([cx.abs / 100, 0, 0, cy.abs / 100])
          expect(placement.e).to eq(x)
          expect(placement.f).to be_within(0.001).of(y)
        end
      end

      it "fills ETO_OPAQUE with the default white background even without characters" do
        result = adapter(wide_text("", f_options: 2, rcl: box))
        expect(result.warnings).to be_empty
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content)
          .to eq("1 0 0 -1 0 151 cm\nq\n1 g\n10 1 5 49 re\nf\nQ\n")
      end

      it "fills ETO_OPAQUE before painting the text in its own color" do
        stream = project(wide_text("AB", f_options: 2, rcl: box))
        expect(stream).to include("1 g\n10 1 5 49 re\nf\n1 0 0 -1 10 28.616 cm\n0 g\nBT", "(AB) Tj")
      end

      it "restricts ETO_CLIPPED to the current run" do
        stream = project(wide_text("ABCDEFGH", f_options: 4, rcl: box), wide_text("next"))
        expect(stream).to include("q\n10 1 5 49 re\nW\nn\n1 0 0 -1 10 28.616 cm",
                                  "(ABCDEFGH) Tj\nET\nQ\nq\n1 0 0 -1 10 28.616 cm", "(next) Tj")
      end

      it "saves and restores the background color and maps a combined ANSI fill and clip" do
        run = records::ExtTextOutA.new(i_type: 83, n_chars: 2, off_string: 76, trailing: "AB", f_options: 6, rcl: box)
        result = adapter(records::SaveDc.new, records::SetBkColor.new(color: { red: 255 }),
                         records::SetWorldTransform.new(xform: { m11: 2, m22: 3 }), run,
                         records::RestoreDc.new(saved_dc: -1), wide_text("", f_options: 2, rcl: box))
        expect(result.warnings).to be_empty
        stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
        expect(stream).to include("2 0 0 3 0 0 cm\n1 0 0 rg\n10 1 5 49 re\nf\n10 1 5 49 re\nW\nn\n", "(AB) Tj")
        expect(stream).to end_with("q\n1 g\n10 1 5 49 re\nf\nQ\n")
      end

      it "warns without filling the rectangle when the glyphs cannot be projected" do
        expect_skipped(adapter(wide_text("AЖ", f_options: 2, rcl: box)), 84)
      end

      it "warns if ETO_NO_RECT omits the rectangle required by ETO_OPAQUE" do
        expect_skipped(adapter(wide_text("", f_options: 0x102)), 84)
      end

      it "decodes ANSI with the selected charset and restores the font, alignment and color" do
        result = adapter(records::SaveDc.new, *select_font(char_set: 204),
                         records::SetTextAlign.new(text_align_mode: 24), records::SetTextColor.new(color: { blue: 255 }),
                         ansi_text("\xC0"), ansi_text("\x88"), records::RestoreDc.new(saved_dc: -1), ansi_text("\xC0"))
        # CP1251 0xC0 is Cyrillic, 0x88 is the euro. The default charset is CP1252.
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(83, nil)])
        stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
        expect(stream.lines.grep(/ Tj$/)).to eq(["(\x80) Tj\n".b, "(\xC0) Tj\n".b])
        expect(stream).to include("1 0 0 -1 10 20 cm\n0 0 1 rg\nBT", "1 0 0 -1 10 28.616 cm\n0 g\nBT")
        expect(stream.lines.grep(/ Tf$/)).to eq(["/F1 20 Tf\n", "/F1 12 Tf\n"])
      end

      it "measures encoded WinAnsi widths when right-aligning text without Dx" do
        stream = project(records::SetTextAlign.new(text_align_mode: 26), wide_text("é"))
        expect(stream).to include("1 0 0 -1 #{10 - 6.672} 20 cm", "(\xE9) Tj".b)
      end

      it "moves TA_RIGHT | TA_UPDATECP by signed advances even across a skipped run" do
        skipped = records::ExtTextOutW.new(i_type: 84, n_chars: 2, off_string: 76, off_dx: 80,
                                           trailing: "AЖ".encode("UTF-16LE").b + [17, -3].pack("l<*"))
        run = records::ExtTextOutA.new(i_type: 83, n_chars: 3, off_string: 76, off_dx: 80,
                                       trailing: "ABC\0".b + [-3, 8, 5].pack("l<*"))
        result = adapter(records::MoveToEx.new(origin: points.last), records::SetTextAlign.new(text_align_mode: 27),
                         skipped, run, run)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(84, nil)])
        stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
        expect(stream.scan(/^1 0 0 -1 (\d+) 60 cm$/).flatten).to eq(%w[26 16])
        expect(stream.scan(/^1 0 0 1 (-?\d+) 0 Tm$/).flatten).to eq(%w[0 -3 5 0 -3 5])
      end
    end

    it "strokes each standalone LineTo from the current position and advances it" do
      stream = project(records::MoveToEx.new(origin: { x: 10, y: 10 }),
                       records::LineTo.new(origin: { x: 90, y: 90 }), records::LineTo.new(origin: points.last))
      expect(stream).to include("10 10 m\n90 90 l\nS\n", "90 90 m\n50 60 l\nS\n")
    end

    %w[PolyPolygon PolyPolygon16].each do |kind|
      it "fills and strokes both #{kind} contours together" do
        triangle = [points.first, points.last, { x: 10, y: 60 }]
        vertices = triangle + triangle.reverse
        fields = kind.end_with?("16") ? { apts: vertices } : { aptl: vertices }
        polygons = records.const_get(kind).new(n_polys: 2, a_poly_counts: [3, 3], c_pts_total: 6, **fields)
        expect(project(polygons)).to end_with("10 20 m\n50 60 l\n10 60 l\nh\n10 60 m\n50 60 l\n10 20 l\nh\nB*\nQ\n")
      end
    end

    it "fills and strokes a closed ellipse inscribed in its box" do
      ellipse = records::Ellipse.new(rcl_box: { left: 10, top: 20, right: 90, bottom: 60 })
      stream = project(ellipse)
      expect(stream).to include("90 40 m\n", "50 20 c\n", "10 40 c\n", "50 60 c\n", "90 40 c\nh\nB*\n")
    end

    describe "path brackets" do
      def move
        records::MoveToEx.new(origin: points.first)
      end

      def segment
        records::LineTo.new(origin: points.last)
      end

      it "defers filling until FillPath and uses the brush and rule selected then" do
        stream = project(*bracket(polygon), line, records::SelectObject.new(ih_object: 0x80000004),
                         records::SetPolyFillMode.new(poly_fill_mode: 2), records::FillPath.new)
        expect(stream).to end_with("50 60 l\nS\nQ\nq\n0 g\n10 20 m\n30 40 l\n50 60 l\nh\nf\nQ\n")
      end

      it "strokes connected segments once, closing only the explicit CloseFigure" do
        curve = records::PolyBezierTo16.new(cpts: 3, apts: points)
        stream = project(*bracket(move, segment, curve, records::CloseFigure.new, line), records::StrokePath.new)
        expect(stream).to end_with("10 20 m\n50 60 l\n10 20 30 40 50 60 c\nh\n10 20 m\n30 40 l\n50 60 l\nS\nQ\n")
      end

      it "keeps mixed PolyDraw16 segments and multiple polygons in one bracket" do
        draw = records::PolyDraw16.new(cpts: 5, apts: points + points.take(2), ab_types: [6, 2, 4, 4, 5])
        polygons = records::PolyPolygon16.new(n_polys: 2, a_poly_counts: [3, 3], c_pts_total: 6,
                                              apts: points + points.reverse)
        stream = project(*bracket(draw, polygons), records::StrokePath.new)
        expect(stream).to end_with("10 20 m\n30 40 l\n50 60 10 20 30 40 c\nh\n" \
                                   "10 20 m\n30 40 l\n50 60 l\nh\n50 60 m\n30 40 l\n10 20 l\nh\nS\nQ\n")
      end

      it "warns for an incomplete PolyDraw curve without retaining earlier segments or moving the pen" do
        invalid = records::PolyDraw.new(i_type: 56, cptl: 3, aptl: points, ab_types: [6, 2, 4])
        result = adapter(*bracket(invalid, segment), records::StrokePath.new)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(56, nil)])
        expect(result.document.pages.first.decoded_content).to end_with("0 0 m\n50 60 l\nS\nQ\n")
      end

      it "closes each open subpath before a single StrokeAndFillPath" do
        stream = project(*bracket(move, segment, line), records::StrokeAndFillPath.new)
        expect(stream).to end_with("10 20 m\n50 60 l\nh\n10 20 m\n30 40 l\n50 60 l\nh\nB*\nQ\n")
      end

      it "maps each segment when recorded and keeps cosmetic widths in device units" do
        scale = records::SetWorldTransform.new(xform: { m11: 2, m22: 3 })
        stream = project(*bracket(move, scale, segment), records::ModifyWorldTransform.new(modify_mode: 1),
                         records::StrokePath.new)
        expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
        expect(stream).to include("1 w\n", "10 20 m\n100 180 l\nS\n")
      end

      it "keeps a geometric stroke six device units wide with 18/6 dashes across a viewport shift" do
        pen = records::ExtCreatePen.new(ih_pen: 1, pen_style: 0x10001, width: 3)
        scale = records::SetWorldTransform.new(xform: { m11: 2, m22: 2 })
        shift = records::SetViewportOrgEx.new(origin: { x: 8, y: -6 })
        middle = records::LineTo.new(origin: points[1])
        stream = project(pen, records::SelectObject.new(ih_object: 1), scale,
                         *bracket(move, middle, shift, segment), records::StrokePath.new)
        expect(stream).to include("2 0 0 2 8 -6 cm\n0 0 0 RG\n3 w\n[9 3] 0 d\n")
        expect(stream).to end_with("6 23 m\n26 43 l\n50 60 l\nS\nQ\n")
      end

      it "keeps recorded rectangles and curves fixed under a sheared geometric StrokeAndFillPath" do
        pen = records::ExtCreatePen.new(ih_pen: 1, pen_style: 0x10000, width: 3)
        rectangle = records::Rectangle.new(rcl_box: { left: 10, top: 20, right: 30, bottom: 40 })
        curve = records::PolyBezierTo.new(cptl: 3, aptl: points)
        shear = records::SetWorldTransform.new(xform: { m11: 2, m21: 1, m22: 2 })
        stream = project(*bracket(rectangle, move, curve, shear, segment), pen,
                         records::SelectObject.new(ih_object: 1), records::StrokeAndFillPath.new)
        expect(stream).to include("2 0 1 2 0 0 cm\n0 0 0 RG\n3 w\n", "0 10 m\n10 10 l\n5 20 l\n-5 20 l\nh\n")
        expect(stream).to end_with("0 10 m\n0 10 5 20 10 30 c\n50 60 l\nh\nB*\nQ\n")
      end

      it "falls back to device coordinates when the stroke mapping cannot be inverted" do
        pen = records::CreatePen.new(ih_pen: 1, width: { x: 3 })
        collapse = records::SetWorldTransform.new(xform: { m11: 2, m22: 0, dy: 7 })
        stream = project(pen, records::SelectObject.new(ih_object: 1),
                         *bracket(move, collapse, segment), records::StrokePath.new)
        expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
        expect(stream).to end_with("10 20 m\n100 7 l\nS\nQ\n")
      end

      it "discards open and finished paths on AbortPath without affecting later drawing" do
        stream = project(records::BeginPath.new, move, segment, records::AbortPath.new, *bracket(polygon),
                         records::AbortPath.new, records::FillPath.new, line)
        expect(stream).to eq(project(line))
      end

      it "does not paint unfinished, unconsumed or empty paths" do
        expect(project(records::BeginPath.new, polygon, records::StrokePath.new)).to eq(project)
        expect(project(*bracket(polygon))).to eq(project)
        expect(project(*bracket, records::FillPath.new)).to eq(project)
      end

      it "consumes a path even when a null pen suppresses the stroke" do
        stream = project(*bracket(line), records::SelectObject.new(ih_object: 0x80000008),
                         records::StrokePath.new, records::FillPath.new)
        expect(stream).to eq(project)
      end
    end

    describe "clipping" do
      let(:box) { { left: 10, top: 20, right: 120, bottom: 75 } }

      def intersect
        records::IntersectClipRect.new(rcl_clip: box)
      end

      def save
        records::SaveDc.new
      end

      def restore
        records::RestoreDc.new(saved_dc: -1)
      end

      def select_clip(mode)
        move = records::MoveToEx.new(origin: points.first)
        edges = records::PolylineTo.new(cptl: 2, aptl: [{ x: 50, y: 20 }, points.last])
        [*bracket(move, edges, records::CloseFigure.new), records::SelectClipPath.new(i_type: 67, region_mode: mode)]
      end

      it "nests path and rectangle intersections within the matching saves and restores" do
        sequence = [save, intersect, save, records::SetPolyFillMode.new(poly_fill_mode: 2),
                    *select_clip(1), line, restore, line, restore, line]
        result = adapter(*sequence)
        bytes = pdf(result)
        expect(result.warnings).to be_empty
        expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
        expect(pdf(adapter(*sequence))).to eq(bytes)
        stream = Eikogram::Pdf.parse(bytes).pages.first.decoded_content
        expect(stream).to include("q\n10 20 110 55 re\nW\nn\nq\n10 20 m\n50 20 l\n50 60 l\nh\nW\nn\n")
        expect(stream.scan(/^[qQSWn]$/)).to eq(%w[q W n q W n q S Q Q q S Q Q q S Q])
      end

      it "excludes the transformed rectangle from the offset page and pops both clips on a relative restore" do
        scale = records::SetWorldTransform.new(xform: { m11: 2, m22: 3 })
        exclude = records::ExcludeClipRect.new(rcl_clip: box)
        stream = project(save, intersect, save, scale, exclude, records::RestoreDc.new(saved_dc: -2), line)
        expect(stream).to include("q\n10 20 110 55 re\nW\nn\nq\n8 8 230 135 re\n" \
                                  "20 60 m\n240 60 l\n240 225 l\n20 225 l\nh\nW*\nn\nQ\nQ\nq\n")
        expect(stream).to end_with("10 20 m\n30 40 l\n50 60 l\nS\nQ\n")
      end

      it "replaces an inherited clip with RGN_COPY and recovers it on RestoreDC" do
        stream = project(intersect, save, *select_clip(5), line, restore, line)
        expect(stream).to include("10 20 110 55 re\nW\nn\nq\nQ\nQ\nq\n10 20 m\n50 20 l\n50 60 l\nh\nW*\nn\n",
                                  "S\nQ\nQ\nq\n10 20 110 55 re\nW\nn\nq\n")
        expect(stream).to end_with("S\nQ\nQ\n")
      end

      it "warns on an empty RGN_AND path without emitting a clip operator", :aggregate_failures do
        result = adapter(*bracket, records::SelectClipPath.new(i_type: 67, region_mode: 1), line)
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to eq(project(line))
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(67, nil)])
      end

      it "warns on an empty RGN_COPY path without discarding the existing clip", :aggregate_failures do
        result = adapter(intersect, *bracket, records::SelectClipPath.new(i_type: 67, region_mode: 5), line)
        expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to eq(project(intersect, line))
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(67, nil)])
      end

      it "warns once for an unsupported clip mode, leaving the existing clip in effect" do
        result = adapter(save, intersect, *select_clip(2), line, restore)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(67, nil)])
        expect(pdf(result)).to eq(pdf(adapter(save, intersect, line, restore)))
      end
    end

    %w[Polygon Polygon16 Polyline Polyline16].each do |kind|
      it "skips an empty #{kind} without painting or disturbing the next line" do
        fields = kind.end_with?("16") ? { cpts: 0, apts: [] } : { cptl: 0, aptl: [] }
        empty = records.const_get(kind).new(**fields)
        expect(project(empty)).to eq("1 0 0 -1 0 151 cm\n")
        expect(project(empty, line)).to eq(project(line))
      end
    end

    it "fills a rectangle with a null pen, strokes a polygon with a null brush and skips invisible figures" do
      rectangle = records::Rectangle.new(rcl_box: { left: 10, top: 20, right: 120, bottom: 75 })
      stream = project(records::SetPolyFillMode.new(poly_fill_mode: 2),
                       records::SelectObject.new(ih_object: 0x80000008), rectangle, line,
                       records::SelectObject.new(ih_object: 0x80000005), polygon,
                       records::SelectObject.new(ih_object: 0x80000007), polygon)
      expect(stream).to include("1 g\n10 20 110 55 re\nf\n", "10 20 m\n30 40 l\n50 60 l\nh\nS\n")
      expect(stream.scan(/ m$/).size).to eq(1)
    end

    it "keeps WHITE_BRUSH selectable after DeleteObject on its stock handle" do
      result = adapter(records::SelectObject.new(ih_object: 0x80000004),
                       records::DeleteObject.new(ih_object: 0x80000000),
                       records::SelectObject.new(ih_object: 0x80000000), polygon)
      expect(result.warnings).to be_empty
      expect(result.document.pages.first.decoded_content).to include("1 g\n10 20 m", "h\nB*")
    end

    it "fills a 32-bit polygon with a custom brush and a null pen" do
      shape = records::Polygon.new(cptl: 3, aptl: [points.first, points.last, { x: 40_000, y: -40_000 }])
      stream = project(records::CreateBrushIndirect.new(ih_brush: 1, color: { green: 255 }),
                       records::SelectObject.new(ih_object: 1), records::CreatePen.new(ih_pen: 2, pen_style: 5),
                       records::SelectObject.new(ih_object: 2), shape)
      expect(stream).to include("0 1 0 rg\n10 20 m\n50 60 l\n40000 -40000 l\nh\nf*\n")
    end

    it "strokes standalone 16- and 32-bit Béziers from their own first point" do
      curve = points + [points.first]
      stream = project(records::PolyBezier.new(cptl: 4, aptl: curve),
                       records::PolyBezier16.new(cpts: 4, apts: curve))
      expect(stream.scan("10 20 m\n30 40 50 60 10 20 c\nS\n").size).to eq(2)
    end

    it "continues from the last Bézier endpoint across record widths" do
      stream = project(records::PolyBezierTo.new(cptl: 3, aptl: points),
                       records::PolyBezierTo16.new(cpts: 3, apts: points))
      expect(stream).to include("0 0 m\n10 20 30 40 50 60 c\nS", "50 60 m\n10 20 30 40 50 60 c\nS")
    end

    it "keeps zero-width CreatePen strokes one device unit wide under a tenfold world transform" do
      stream = project(records::CreatePen.new(ih_pen: 1, width: { x: 0 }),
                       records::SelectObject.new(ih_object: 1),
                       records::SetWorldTransform.new(xform: { m11: 10, m22: 10 }), line)
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(stream).to include("1 w\n", "100 200 m\n300 400 l\n500 600 l\nS")
    end

    it "maps default and stock pen figures into a nonuniform viewport without stretching their strokes" do
      stream = project(records::SetMapMode.new(map_mode: 8), records::SetWindowExtEx.new(extent: { cx: 2, cy: 2 }),
                       records::SetViewportExtEx.new(extent: { cx: 6, cy: 4 }), polygon,
                       records::SelectObject.new(ih_object: 0x80000006), line,
                       records::SelectObject.new(ih_object: 0x80000007),
                       records::PolyBezier.new(cptl: 4, aptl: points + [points.first]))
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(stream.lines.grep(/ G$/)).to eq(["0 G\n", "1 G\n", "0 G\n"])
      expect(stream.scan(/^1 w$/).size).to eq(3)
      expect(stream).to include("30 40 m\n90 80 l\n150 120 l\nh\nB*", "30 40 m\n90 80 l\n150 120 l\nS",
                                "30 40 m\n90 80 150 120 30 40 c\nS")
    end

    it "preserves cosmetic dashes on a sheared rectangle and scales a geometric pen with the same transform" do
      rectangle = records::Rectangle.new(rcl_box: { left: 10, top: 20, right: 30, bottom: 40 })
      stream = project(records::SetWorldTransform.new(xform: { m11: 2, m21: 1, m22: 3, dx: 4, dy: 7 }),
                       records::ExtCreatePen.new(ih_pen: 1, pen_style: 1, width: 1),
                       records::SelectObject.new(ih_object: 1), rectangle,
                       records::ExtCreatePen.new(ih_pen: 2, pen_style: 0x10001, width: 1),
                       records::SelectObject.new(ih_object: 2), rectangle)
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n", "2 0 1 3 4 7 cm\n"])
      expect(stream.scan("1 w\n[3 1] 0 d").size).to eq(2)
      expect(stream).to include("44 67 m\n84 67 l\n104 127 l\n64 127 l\nh\nB*\nQ\nq\n2 0 1 3 4 7 cm",
                                "10 20 20 20 re\nB*")
    end

    it "replaces, multiplies and resets world transforms without accumulating PDF matrices" do
      shift = { m11: 1, m22: 1, dx: 4, dy: 7 }
      scale = { m11: 2, m22: 3 }
      sequence = [
        records::SetWorldTransform.new(xform: shift),
        records::ModifyWorldTransform.new(xform: scale, modify_mode: 2), line,
        records::SetWorldTransform.new(xform: shift),
        records::ModifyWorldTransform.new(xform: scale, modify_mode: 3), line,
        records::ModifyWorldTransform.new(modify_mode: 1), line
      ]
      cosmetic = project(*sequence)
      expect(cosmetic.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n"])
      expect(cosmetic.lines.grep(/ m$/)).to eq(["24 67 m\n", "28 81 m\n", "10 20 m\n"])

      stream = project(records::ExtCreatePen.new(ih_pen: 1, pen_style: 0x10000, width: 1),
                       records::SelectObject.new(ih_object: 1), *sequence)
      expect(stream.lines.grep(/ cm$/)).to eq(["1 0 0 -1 0 151 cm\n", "2 0 0 3 4 7 cm\n", "2 0 0 3 8 21 cm\n"])
      expect(stream.scan("10 20 m\n30 40 l\n50 60 l\nS\nQ\n").size).to eq(3)
    end

    it "restores the transform and selections across nested saves while keeping created handles" do
      stream = project(records::SaveDc.new, records::SetWorldTransform.new(xform: { m11: 2, m22: 2 }),
                       records::CreatePen.new(ih_pen: 1, width: { x: 3 }, color: { red: 255 }),
                       records::SelectObject.new(ih_object: 1), records::SaveDc.new,
                       records::SelectObject.new(ih_object: 0x80000005), polygon,
                       records::RestoreDc.new(saved_dc: -1), polygon, records::RestoreDc.new(saved_dc: -1),
                       polygon, records::SelectObject.new(ih_object: 1), line)
      expect(stream.scan(/^[qQ]$/)).to eq(%w[q q q Q Q q Q Q q Q q Q])
      expect(stream.scan("2 0 0 2 0 0 cm\n1 0 0 RG\n3 w").size).to eq(2)
      expect(stream.lines.grep(/^(?:B\*|S)$/)).to eq(["S\n", "B*\n", "B*\n", "S\n"])
      expect(stream).to include("0 G\n1 w", "Q\nq\n1 0 0 RG\n3 w")
    end

    it "pops every level through an absolute restore and balances outstanding saves" do
      stream = project(records::SaveDc.new, records::SaveDc.new, records::RestoreDc.new(saved_dc: 1),
                       records::SaveDc.new)
      expect(stream).to eq("1 0 0 -1 0 151 cm\nq\nq\nQ\nQ\nq\nQ\n")
    end

    it "reports invalid restores, deleted handles and incomplete curves without losing later drawing" do
      result = adapter(records::RestoreDc.new(i_type: 34, saved_dc: -1), records::CreatePen.new(ih_pen: 1),
                       records::DeleteObject.new(ih_object: 1), records::SelectObject.new(i_type: 37, ih_object: 1),
                       records::PolyBezier.new(i_type: 2, cptl: 3, aptl: points), line)
      expect(result.warnings).to eq([34, 37, 2].map { |id| described_class::UnsupportedRecord.new(id, nil) })
      expect(Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content).to end_with("50 60 l\nS\nQ\n")
    end

    it "selects a PS_INSIDEFRAME pen as a solid stroke with its own colour and width", :aggregate_failures do
      pen = records::CreatePen.new(i_type: 38, ih_pen: 1, pen_style: 6, width: { x: 4 }, color: { red: 255 })
      result = adapter(pen, records::SelectObject.new(i_type: 37, ih_object: 1), line)
      stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
      expect(result.warnings).to be_empty
      expect(stream).to include("1 0 0 RG\n4 w\n", "10 20 m\n30 40 l\n50 60 l\nS\n")
      expect(stream.lines.grep(/ d$/)).to be_empty
    end

    it "selects a PS_ALTERNATE pen with one device unit on and one off", :aggregate_failures do
      pen = records::ExtCreatePen.new(i_type: 95, ih_pen: 1, pen_style: 8, width: 1, color: { blue: 255 })
      result = adapter(pen, records::SelectObject.new(i_type: 37, ih_object: 1),
                       records::SetWorldTransform.new(xform: { m11: 2, m22: 3 }), line)
      stream = Eikogram::Pdf.parse(pdf(result)).pages.first.decoded_content
      expect(result.warnings).to be_empty
      expect(stream).to include("0 0 1 RG\n1 w\n[1 1] 0 d\n0 J\n", "20 60 m\n60 120 l\n100 180 l\nS\n")
    end

    it "uses a solid stroke for an all-zero user dash array while preserving valid zero entries" do
      pen = { pen_style: 0x10007, width: 3, num_style_entries: 2, color: { blue: 255 } }
      stream = project(records::ExtCreatePen.new(**pen, ih_pen: 1, style_entries: [0, 0]),
                       records::SelectObject.new(ih_object: 1), line,
                       records::ExtCreatePen.new(**pen, ih_pen: 2, style_entries: [0, 4]),
                       records::SelectObject.new(ih_object: 2), line)
      expect(stream.lines.grep(/ d$/)).to eq(["[0 4] 0 d\n"])
      expect(stream.scan("0 0 1 RG\n3 w\n").size).to eq(2)
      expect(stream.scan("50 60 l\nS\n").size).to eq(2)
    end

    supported = %i[Eof SaveDc RestoreDc SetWorldTransform ModifyWorldTransform
                   SetMapMode SetWindowOrgEx SetWindowExtEx SetViewportOrgEx SetViewportExtEx
                   CreateFontIndirectW SetTextAlign SetTextColor SetBkColor ExtTextOutA ExtTextOutW
                   SetPolyFillMode CreatePen ExtCreatePen CreateBrushIndirect SelectObject DeleteObject
                   Rectangle Ellipse Polygon Polygon16 PolyPolygon PolyPolygon16 Polyline Polyline16
                   MoveToEx LineTo PolyBezier PolyBezier16 PolyBezierTo PolyBezierTo16
                   BeginPath EndPath CloseFigure AbortPath
                   FillPath StrokePath StrokeAndFillPath SelectClipPath IntersectClipRect ExcludeClipRect]
    Eikogram::Emf::Emr::Binary::Records::TYPE_TO_NAME.merge(999 => :Raw).each do |id, kind|
      next if supported.include?(kind)

      it "warns once for #{kind} and continues with the next record" do
        result = adapter(records.lookup(id).new(i_type: id), line)
        expect(result.warnings).to eq([described_class::UnsupportedRecord.new(type_id: id, offset: nil)])
        expect(result.document.pages.first.decoded_content).to eq(adapter(line).document.pages.first.decoded_content)
      end
    end
  end
end
