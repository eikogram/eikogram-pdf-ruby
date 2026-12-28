# frozen_string_literal: true

require "spec_helper"
require "eikogram-emf"

RSpec.describe Pdfrb::Projection::Emf do
  def parse(name)
    Eikogram::Emf.parse(read_fixture("projection", "emf", "#{name}.emf"))
  end

  def pdf(projection)
    io = StringIO.new("".b)
    projection.document.write(io: io)
    io.string
  end

  # Copied verbatim from eikogram-emf's spec/fixtures/emf.
  %w[test-023 test-027 test-152].each do |fixture|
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

      it "strokes the Bézier segments directly with the extended pen" do
        expect(page.media_box).to eq([74, -711, 326, -515])
        expect(content).to include("1 0 0 -1 0 -1226 cm", "0.3333333333333333 0 0 0.3333333333333333 0 0 cm",
                                   "15 w", "920 -2126 m\n280 -2126 280 -2126 280 -2126 c")
        expect(content.scan(/ c$/).size).to eq(11)
        expect(content).to end_with("920 -2126 c\nS\nQ\n")
      end

      it "warns for the background mode, path brackets, closure and deferred paint in source order" do
        expected = [[18, 128], [59, 316], [61, 500], [60, 508], [63, 516]]
        warnings = expected.map { |type, offset| described_class::UnsupportedRecord.new(type, offset) }
        expect(projection.warnings).to eq(warnings)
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
                   SetPolyFillMode CreatePen ExtCreatePen CreateBrushIndirect SelectObject DeleteObject
                   Rectangle Polygon Polygon16 Polyline Polyline16 PolyBezier PolyBezier16
                   MoveToEx PolyBezierTo PolyBezierTo16]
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
