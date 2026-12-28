# frozen_string_literal: true

require "spec_helper"
require "eikogram-cgm"

RSpec.describe Eikogram::Pdf::Projection::Cgm do
  def fixture(name)
    Eikogram::Cgm.parse(read_fixture("projection", "cgm", "#{name}.cgm"))
  end

  def write(projection)
    io = StringIO.new("".b)
    projection.document.write(io: io)
    io.string
  end

  def content(model)
    bytes = write(described_class.new(model))
    Eikogram::Pdf.parse(bytes).pages.first.decoded_content
  end

  # The source gem's CgmFixtures.minimal and .precision_switch, plus
  # ClearTextFixtures.sample and .real_vdc serialized with #to_binary.
  %i[minimal precision_switch sample real_vdc].each do |name|
    it "projects every picture in #{name}.cgm to a reproducible, valid page at its VDC extent" do
      model = fixture(name)
      expect(model).to be_valid
      bytes = write(described_class.new(model))
      expect(write(described_class.new(fixture(name)))).to eq(bytes)
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
      boxes = model.pictures.map do |picture|
        extent = picture.vdc_extent
        [extent.first_corner.x, extent.first_corner.y, extent.second_corner.x, extent.second_corner.y]
      end
      expect(Eikogram::Pdf.parse(bytes).pages.map(&:media_box)).to eq(boxes)
    end
  end

  it "clips the dashed red polyline and draws the hollow shapes and text" do
    stream = content(fixture(:minimal))
    expect(stream).to include(<<~PDF)
      0 0 1000 1000 re
      W
      n
      1 0 0 RG
      5 w
      [6 3 1 3] 0 d
      10 10 m
      100 10 l
      100 100 l
      S
    PDF
    expect(stream).to include("200 200 m\n300 200 l\n250 300 l\nh\nS",
                              "400 400 80 80 re\nS", "660 600 m", "730 700 m", "700 730 c",
                              "1 0 0 1 800 800 Tm\n/F1 10 Tf\n(CGM) Tj")
  end

  it "resets the line type at the second picture and preserves changes of coordinate precision" do
    pdf = Eikogram::Pdf.parse(write(described_class.new(fixture(:precision_switch))))
    expect(pdf.pages.first.decoded_content).to include("[6 3 1 3 1 3] 0 d", "1 2 m\n3 4 l",
                                                       "5 6 m\n7 8 l", "9 10 m")
    expect(pdf.pages[1].decoded_content).to include("[] 0 d\n1 1 m")
  end

  it "preserves real coordinates, widths and direct RGB components" do
    stream = content(fixture(:real_vdc))
    expect(stream).to include("1.5 w", "1.5 1.5 m\n8.25 2.5 l\nS")
    rgb = stream.lines.find { |line| line.end_with?(" RG\n") }
    expect(rgb.split.first(3).map(&:to_f)).to eq([10, 20, 30].map { |v| v / 255.0 })
  end

  it "keeps the solid interior, visible edge and text paints independent" do
    stream = content(fixture(:sample))
    expect(stream).to include("1 0 0 RG\n3 w", "10 10 m\n50 10 l\n50 40 l\nS", "20 50 l\nh\nS",
                              "0 0 1 RG\n2 w\n[] 0 d\n0 1 0 rg\n100 20 60 50 re\nB*",
                              "110 50 m", "170 50 m", "150 60 c", "0 0 0 rg\nBT", "(hi) Tj")
  end

  it "reports unsupported elements in order with their source locations" do
    projection = described_class.new(fixture(:sample))
    expect(projection.warnings).to eq([
                                        described_class::UnsupportedElement.new("CHARACTER ORIENTATION", 5, 16, 232),
                                        described_class::UnsupportedElement.new("TEXT ALIGNMENT", 5, 18, 242),
                                        described_class::UnsupportedElement.new("TEXT PATH", 5, 17, 256),
                                      ])
    expect(described_class.new(fixture(:minimal)).warnings).to be_empty
  end

  def element(klass, id, data = "".b)
    Eikogram::Cgm::Binary::Framer.encode(klass, id, data)
  end

  def drawing(*elements, descriptors: "")
    bytes = element(0, 1, "\0") + descriptors + element(0, 3, "\0") +
      element(2, 6, [0, 0, 100, 100].pack("n*")) + element(0, 4) +
      elements.join + element(0, 5) + element(0, 2)
    Eikogram::Cgm.parse(bytes)
  end

  it "maps each ordered VDC extent to its own scaled, upright page box" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'axes';
      BEGPIC 'up'; VDCEXT (-10,5) (20,40); BEGPICBODY; LINE -10,5 20,40; ENDPIC;
      BEGPIC 'reversed'; VDCEXT (60,50) (10,20); BEGPICBODY; LINE 60,50 10,20; ENDPIC;
      ENDMF;
    CGM
    pdf = Eikogram::Pdf.parse(write(described_class.new(model, scale: 2)))
    expect(pdf.pages.map(&:media_box)).to eq([[-20, 10, 40, 80], [20, 40, 120, 100]])
    expect(pdf.pages.first.decoded_content).to start_with("2 0 0 2 0 0 cm\n")
    expect(pdf.pages[1].decoded_content).to start_with("-2 0 0 -2 140 140 cm\n")
  end

  it "strokes a tilted ellipse through both conjugate radii before restoring graphics state" do
    model = drawing(element(4, 17, [50, 40, 65, 50, 45, 60].pack("n*")))
    stream = content(model)
    expect(stream).to include("65 50 m\n")
    expect(stream.lines.grep(/ c$/).map { |line| line.split.last(3) }).to eq(
      [%w[45 60 c], %w[35 30 c], %w[55 20 c], %w[65 50 c]]
    )
    expect(stream.lines.map { |line| line.split.last }).to end_with(*%w[m c c c c h S Q])
  end

  it "paints a filled ellipse with its original edge width and no intervening state changes" do
    stream = content(fixture(:sample))
    expect(stream).to match(/2 w\n\[\] 0 d\n0 1 0 rg\n170 50 m\n(?:[^\n]+ c\n){4}h\nB\*\nQ\n/)
  end

  it "uses the same one-point pen for default lines and every hollow area on a scaled page" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'h'; BEGPIC 'p'; VDCEXT (0,0) (32767,32767); BEGPICBODY;
      LINE 100,100 20000,20000; RECT 1000,1000 30000,30000;
      POLYGON 100,100 500,100 300,500; CIRCLE 2000,2000 500;
      ELLIPSE 2000,2000 2500,2000 2000,3000; ENDPIC; ENDMF;
    CGM
    page = Eikogram::Pdf.parse(write(described_class.new(model, scale: 0.02))).pages.first
    strokes = page.decoded_content.scan(/q\n(.*?)S\nQ\n/m).flatten
    expect(strokes.size).to eq(5)
    expect(strokes).to all(include("50 w\n"))
  end

  it "defaults character height to one percent of a real unit extent before page scaling" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'r'; VDCTYPE REAL; BEGPIC 'p'; VDCEXT (0,0) (1.0,1.0);
      BEGPICBODY; TEXT 0.1,0.1 FINAL 'hello'; ENDPIC; ENDMF;
    CGM
    page = Eikogram::Pdf.parse(write(described_class.new(model, scale: 500))).pages.first
    expect(page.media_box).to eq([0, 0, 500, 500])
    expect(page.decoded_content).to include("/F1 0.01 Tf\n(hello) Tj")
  end

  it "derives text height from each picture's longer side and resets explicit heights" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'heights';
      BEGPIC 'tall'; VDCEXT (10,530) (110,30); BEGPICBODY;
      TEXT 20,40 FINAL 'tall'; CHARHEIGHT 8; TEXT 20,60 FINAL 'explicit'; ENDPIC;
      BEGPIC 'wide'; VDCEXT (410,10) (10,60); BEGPICBODY; TEXT 20,40 FINAL 'wide'; ENDPIC;
      BEGPIC 'default'; BEGPICBODY; TEXT 100,100 FINAL 'default'; ENDPIC; ENDMF;
    CGM
    pdf = Eikogram::Pdf.parse(write(described_class.new(model)))
    expect(pdf.pages.map { |page| page.decoded_content.lines.grep(/ Tf$/) }).to eq(
      [["/F1 5 Tf\n", "/F1 8 Tf\n"], ["/F1 4 Tf\n"], ["/F1 327.67 Tf\n"]]
    )
  end

  it "converts fractional and millimetre pen widths separately for each picture" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'widths';
      BEGPIC 'first'; VDCEXT (210,0) (10,80);
      LINEWIDTHMODE FRACTIONAL; EDGEWIDTHMODE MILLIMETRE; BEGPICBODY;
      LINEWIDTH 0.125; LINE 20,30 40,50;
      EDGEVIS ON; EDGEWIDTH 2.0; RECT 50,20 80,60; ENDPIC;
      BEGPIC 'second'; VDCEXT (10,0) (90,50);
      LINEWIDTHMODE MILLIMETRE; EDGEWIDTHMODE FRACTIONAL; BEGPICBODY;
      LINEWIDTH 1.0; LINE 20,30 40,50;
      EDGEVIS ON; EDGEWIDTH 0.25; RECT 50,20 80,40; ENDPIC;
      ENDMF;
    CGM
    projection = described_class.new(model, scale: 2)
    expect(projection.warnings).to be_empty
    pdf = Eikogram::Pdf.parse(write(projection))
    widths = pdf.pages.map { |page| page.decoded_content.lines.grep(/ w$/).map(&:to_f) }
    expect(widths[0]).to match([25, be_within(1e-8).of(72 / 25.4)])
    expect(widths[1]).to match([be_within(1e-8).of(36 / 25.4), 20])
  end

  it "scales absolute widths with the page and uses a nominal PDF point for scaled widths" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'widths'; BEGPIC 'picture'; VDCEXT (0,0) (100,80);
      LINEWIDTHMODE ABSOLUTE; EDGEWIDTHMODE SCALED; BEGPICBODY;
      LINEWIDTH 4; LINE 20,30 40,50;
      EDGEVIS ON; EDGEWIDTH 4.0; RECT 50,20 80,60; ENDPIC; ENDMF;
    CGM
    page = Eikogram::Pdf.parse(write(described_class.new(model, scale: 2))).pages.first
    expect(page.decoded_content.lines.grep(/ w$/)).to eq(["4 w\n", "2 w\n"])
  end

  it "warns when the requested page scale overrides metric CGM scaling" do
    model = Eikogram::Cgm.parse_cleartext(<<~CGM)
      BEGMF 'metric'; BEGPIC 'picture'; SCALEMODE METRIC 0.5;
      VDCEXT (0,0) (100,80); BEGPICBODY; ENDPIC; ENDMF;
    CGM
    projection = described_class.new(model, scale: 2)
    expect(projection.warnings).to eq(
      [described_class::UnsupportedElement.new("SCALING MODE", 2, 1, model.elements[2].offset)]
    )
    expect(projection.document.pages.first.media_box).to eq([0, 0, 200, 160])
  end

  it "uses the current colour table for indexed lines and solid interiors, including redefinitions" do
    model = drawing(
      element(5, 34, [9, 65_535, 0, 0, 0, 65_535, 0].pack("n*")),
      element(5, 4, [9].pack("n")), element(5, 22, [1].pack("n")), element(5, 23, [10].pack("n")),
      element(4, 1, [2, 3, 4, 5].pack("n*")), element(4, 11, [5, 6, 15, 26].pack("n*")),
      element(5, 34, [9, 0, 0, 65_535].pack("n*")), element(4, 1, [6, 7, 8, 9].pack("n*")),
      descriptors: element(1, 7, [16].pack("n")) + element(1, 8, [16].pack("n"))
    )
    expect(model).to be_valid
    stream = content(model)
    expect(stream).to include("1 0 0 RG", "0 1 0 rg\n5 6 10 20 re\nf*", "0 0 1 RG")
  end

  it "uses the current index and VDC widths for continuous and discontinuous cubic curves" do
    model = drawing(
      element(3, 1, [8].pack("n")),
      element(4, 26, [2, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14].pack("C*")),
      element(4, 26, [1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16].pack("C*")),
      descriptors: element(1, 6, [8].pack("n"))
    )
    expect(described_class.new(model).warnings).to be_empty
    expect(content(model)).to include("1 2 m\n3 4 5 6 7 8 c\n9 10 11 12 13 14 c\nS",
                                      "1 2 m\n3 4 5 6 7 8 c\n9 10 m\n11 12 13 14 15 16 c\nS")
  end

  it "warns on incomplete raw parameters and continues with the following line" do
    model = drawing(element(4, 26, [2, 1, 2].pack("n*")), element(5, 34, "\1\2"),
                    element(4, 1, [1, 2, 3, 4].pack("n*")))
    projection = described_class.new(model)
    expect(projection.warnings.map(&:identifier)).to eq([26, 34])
    expect(content(model)).to include("1 2 m\n3 4 l\nS")
  end

  it "can disable and replace a clip rectangle without intersecting it with the old one" do
    line = element(4, 1, [0, 0, 100, 100].pack("n*"))
    model = drawing(element(3, 5, [10, 10, 30, 30].pack("n*")), line, element(3, 6, [0].pack("n")), line,
                    element(3, 5, [40, 40, 60, 60].pack("n*")), element(3, 6, [1].pack("n")), line)
    stream = content(model)
    expect(stream.scan(/q\n(.*?)Q\n/m).flatten.map { |s| s.lines.first }).to eq(
      ["10 10 20 20 re\n", "0 0 0 RG\n", "40 40 20 20 re\n"]
    )
    expect(stream.scan("W\nn\n").size).to eq(2)
  end
end
