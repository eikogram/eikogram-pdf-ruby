# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe Pdfrb::Fidelity do
  let(:document) { Eikogram::Pdf::Document.new }
  let(:page) { document.pages.add }

  def stream(content, **fields)
    object = document.add(fields, type: Eikogram::Pdf::Model::Cos::Stream)
    object.stream = content
    object.ref
  end

  def pdf_bytes
    output = StringIO.new("".b)
    document.write(io: output)
    output.string
  end

  def color_spaces
    tint = { FunctionType: 2, Domain: [0, 1], C0: [1, 1, 1], C1: [1, 0, 0], N: 1 }
    { Spot: [:Separation, :Vermilion, :DeviceRGB, tint],
      Calibrated: [:ICCBased, stream("profile", N: 3)], Unused: :DeviceCMYK }
  end

  def pattern_inventory(pattern)
    page[:Resources] = { Pattern: { P1: pattern } }
    page[:Contents] = stream("/Pattern cs /P1 scn 0 0 50 50 re f")
    Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
  end

  def type3_font(procedures, **overrides)
    fields = {
      Type: :Font, Subtype: :Type3, FontBBox: [0, 0, 10, 10], FontMatrix: [0.1, 0, 0, 0.1, 0, 0],
      Encoding: document.add({ Differences: [97, :a, :unused] }).ref,
      FirstChar: 97, LastChar: 98, Widths: [10, 10], CharProcs: document.add(procedures).ref,
      Resources: document.add({ ColorSpace: { Sp: color_spaces[:Spot] } }).ref
    }
    document.add(fields.merge(overrides))
  end

  def drawing
    font = document.add({ Type: :Font, Subtype: :Type1, BaseFont: :Helvetica })
    fonts = document.add({ F1: font.ref, Spare: { Subtype: :Type1, BaseFont: :Courier } })
    page.parent[:Resources] = document.add({ Font: fonts.ref, ColorSpace: color_spaces }).ref
    page[:Group] = document.add({ S: :Transparency, I: true, CS: :DeviceRGB }).ref
    page[:Contents] = stream(<<~PDF)
      q 1 0 0 1 5 6 cm 0 0 80 90 re W* n
      /Spot CS 0.5 SCN /Calibrated cs 0 0 1 scn
      BT /F1 12 Tf (Hello) Tj /F1 10 Tf (again) Tj ET Q
      /Spot cs 1 scn
    PDF
    pdf_bytes
  end

  it "inventories selected resources, the page group and a restored clip" do
    parsed = Eikogram::Pdf.parse(drawing).pages.first
    expect(parsed.fidelity).to eq(
      fonts: [{ resource: [:F1], base_font: "Helvetica", subtype: :Type1, embedded: false }],
      color_spaces: [
        { family: :DeviceRGB, components: 3 },
        { resource: [:Calibrated], family: :ICCBased, components: 3, icc_n: 3 },
        { resource: [:Spot], family: :Separation, components: 1, alternate: :DeviceRGB,
          colorant_names: ["Vermilion"] },
      ],
      transparency_groups: [
        { resource: [], kind: :Group, isolated: true, knockout: false, color_space: :DeviceRGB },
      ],
      clipping_paths: [{ resource: [], rule: :even_odd, path: [["re", [0, 0, 80, 90], [1, 0, 0, 1, 5, 6]]] }],
      unsupported_operators: []
    )
  end

  it "serializes identically on repeated walks and independent reads" do
    bytes = drawing
    first = Eikogram::Pdf.parse(bytes).pages.first
    second = Eikogram::Pdf.parse(bytes).pages.first
    expected = JSON.generate(first.fidelity)
    expect(JSON.generate(first.fidelity)).to eq(expected)
    expect(JSON.generate(described_class.for_page(second))).to eq(expected)
  end

  it "keeps a clip and the real warning when re and W are in separate content streams" do
    parts = ["0 0 1 1 re", "W n foo"]
    page[:Contents] = parts.map { |part| stream(part) }
    parsed = Eikogram::Pdf.parse(pdf_bytes).pages.first
    expect(parsed.decoded_content).to eq(parts.join)
    split = parsed.fidelity
    page[:Contents] = stream(parts.join(" "))
    expect(split).to eq(page.fidelity)
    expect(split[:clipping_paths]).to contain_exactly(
      { resource: [], rule: :nonzero, path: [["re", [0, 0, 1, 1], [1, 0, 0, 1, 0, 0]]] }
    )
    expect(split[:unsupported_operators]).to eq([{ resource: [], operator: "foo", offset: parts.join(" ").index("foo") }])
  end

  it "keeps adjacent Q and q operators distinct across page content streams" do
    page[:Contents] = [stream("q 1 0 0 rg 0 0 5 5 re f Q"), stream("q 0 0 2 2 re W n Q")]
    result = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    expect(result[:unsupported_operators]).to be_empty
    expect(result[:clipping_paths].size).to eq(1)
  end

  it "carries operands across streams without duplicating existing whitespace" do
    page[:Contents] = [stream("0 0"), stream(""), stream("1 1 re "), stream("W n foo")]
    result = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    page[:Contents] = stream("0 0 1 1 re W n foo")
    expect(result).to eq(page.fidelity)
  end

  ["0 g % note ", "0 g % note (x)"].each do |comment|
    it "ends the trailing comment in #{comment.inspect} before the next stream" do
      page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
      drawing = "BT /F1 9 Tf (x) Tj ET 0 0 5 5 re W n badop"
      page[:Contents] = [stream(comment), stream(drawing)]
      parsed = Eikogram::Pdf.parse(pdf_bytes).pages.first
      expect(parsed.decoded_content).to eq(comment + drawing)
      result = parsed.fidelity
      page[:Contents] = stream("#{comment}\n#{drawing}")
      expect(result).to eq(page.fidelity)
      expect(result[:fonts]).to contain_exactly(include(resource: [:F1], base_font: "Helvetica"))
      expect(result[:clipping_paths]).to contain_exactly(
        include(rule: :nonzero, path: [["re", [0, 0, 5, 5], [1, 0, 0, 1, 0, 0]]])
      )
      expect(result[:unsupported_operators]).to contain_exactly(include(operator: "badop"))
    end
  end

  it "keeps offsets unchanged for percent bytes in text and images and an existing comment newline" do
    parts = ["BT /F1 9 Tf (50%) Tj ET ", "BI /W 1 /H 1 /BPC 8 /CS /G ID % EI ", "% note ", "", "\nbadop"]
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = parts.map { |part| stream(part) }
    expect(page.fidelity[:unsupported_operators]).to eq(
      [{ resource: [], operator: "badop", offset: parts.join.index("badop") }]
    )
  end

  it "detects removal of an inherited ICC default used by rg" do
    spaces = document.add({ DefaultRGB: [:ICCBased, stream("profile", N: 3)], DefaultGray: [:CalGray, {}] })
    page.parent[:Resources] = { ColorSpace: spaces.ref }
    page[:Contents] = stream("1 0 0 rg 0 0 5 5 re f")
    before = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    spaces.value.delete(:DefaultRGB)
    after = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity

    expect(before[:color_spaces]).to eq([{ resource: [:DefaultRGB], family: :ICCBased, components: 3, icc_n: 3 }])
    expect(after[:color_spaces]).to eq([{ family: :DeviceRGB, components: 3 }])
  end

  it "detects loss of DefaultGray when a path uses the initial fill colour" do
    page[:Resources] = { ColorSpace: { DefaultGray: [:ICCBased, stream("profile", N: 1)] } }
    page[:Contents] = stream("0 0 20 20 re f")
    before = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    page[:Resources] = {}
    after = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity

    expect(before[:color_spaces]).to eq([{ resource: [:DefaultGray], family: :ICCBased, components: 1, icc_n: 1 }])
    expect(after[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }])
  end

  it "tracks initial stroke and fill independently across graphics state restoration" do
    page[:Contents] = stream("1 0 0 rg q 0 1 0 RG 0 0 1 1 re B Q 0 0 2 2 re B")
    expect(page.fidelity[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }, { family: :DeviceRGB, components: 3 }])
  end

  it "uses the initial grey space for components set before any colour space selection" do
    page[:Contents] = stream("0.5 sc 0 0 1 1 re f")
    expect(page.fidelity[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }])
  end

  it "counts initial colours for painted text but not invisible text or clipping alone" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = stream("0 0 20 20 re W n BT /F1 12 Tf 3 Tr (A) Tj 7 Tr (B) Tj ET")
    expect(page.fidelity[:color_spaces]).to be_empty
    page[:Contents] = stream("BT /F1 12 Tf (A) Tj ET")
    expect(page.fidelity[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }])
  end

  it "uses the initial fill colour for stencil images" do
    mask = stream("x", Subtype: :Image, Width: 1, Height: 1, ImageMask: true, BitsPerComponent: 1)
    page[:Resources] = { XObject: { Mask: mask } }
    page[:Contents] = stream("/Mask Do")
    expect(page.fidelity[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }])
    page[:Contents] = stream("BI /W 1 /H 1 /IM true ID x\nEI")
    expect(page.fidelity[:color_spaces]).to eq([{ family: :DeviceGray, components: 1 }])
  end

  it "resolves default spaces in the active form and restores the page's selections" do
    defaults = { DefaultGray: [:CalGray, {}], DefaultCMYK: [:ICCBased, stream("profile", N: 4)] }
    form = stream("0 G /DeviceCMYK cs 0 0 0 1 k", Subtype: :Form, Resources: { ColorSpace: defaults })
    page[:Resources] = { XObject: { Stamp: form } }
    page[:Contents] = stream("/Stamp Do /DeviceGray CS")
    spaces = [
      { family: :DeviceGray, components: 1 },
      { resource: %i[Stamp DefaultCMYK], family: :ICCBased, components: 4, icc_n: 4 },
      { resource: %i[Stamp DefaultGray], family: :CalGray, components: 1 },
    ]
    expect(page.fidelity[:color_spaces]).to eq(spaces)
  end

  it "detects loss of text clipping in all four clipping modes and showing operators" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    shows = ["(A) Tj", "[(B) -20 <ff>] TJ", "(C) '", '1 2 (D) "']
    content = shows.each_with_index.map { |show, i| "BT /F1 12 Tf #{i + 4} Tr #{show} ET" }.join(" ")
    page[:Contents] = stream(content)
    before = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    page[:Contents] = stream(content.gsub(/([4-7]) Tr/) { "#{Regexp.last_match(1).to_i - 4} Tr" })
    after = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity

    clips = before[:clipping_paths]
    expect(clips.map { |clip| clip[:kind] }).to eq(%i[text text text text])
    runs = clips.flat_map { |clip| clip[:runs] }
    expect(runs.map { |run| run[:rendering_mode] }).to eq([4, 5, 6, 7])
    expect(runs.map { |run| run[:items] }).to eq([["41"], ["42", -20, "ff"], ["43"], ["44"]])
    expect(after).to eq(before.merge(clipping_paths: []))
  end

  it "combines glyph runs at ET and ignores empty text and modes restored by Q" do
    form = stream(<<~PDF, Subtype: :Form, Matrix: [2, 0, 0, 2, 0, 0])
      q BT /F1 9 Tf 7 Tr 1 2 Td (A) Tj 3 4 Td (B) Tj ET Q
      BT (ordinary) Tj ET BT 7 Tr () Tj [10 ()] TJ ET
    PDF
    page[:Resources] = { Font: { F1: { BaseFont: :Helvetica } }, XObject: { Stamp: form } }
    page[:Contents] = stream("/Stamp Do")
    clips = page.fidelity[:clipping_paths]
    expect(clips.size).to eq(1)
    expect(clips.first).to include(resource: [:Stamp], rule: :nonzero, kind: :text)
    runs = clips.first.fetch(:runs)
    expect(runs.map { |run| run[:text_matrix] }).to eq([[1, 0, 0, 1, 1, 2], [1, 0, 0, 1, 4, 6]])
    expect(runs.first).to include(font_name: :F1, font_size: 9, ctm: [2, 0, 0, 2, 0, 0])
  end

  it "carries a numeric-only TJ adjustment into the next text clip without adding a glyph run" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = stream("BT /F1 12 Tf 7 Tr [500] TJ (A) Tj ET")
    shifted = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    page[:Contents] = stream("BT /F1 12 Tf 7 Tr (A) Tj ET")
    expect(shifted).not_to eq(page.fidelity)
    runs = shifted[:clipping_paths].first[:runs]
    expect(runs).to contain_exactly(include(items: ["41"], text_matrix: [1, 0, 0, 1, -6, 0]))
  end

  it "applies scaled TJ adjustments in text space until a new line position is set" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = stream("BT /F1 12 Tf 50 Tz 7 Tr 0 1 -1 0 10 20 Tm [600 () -100] TJ (B) Tj 0 0 Td (C) Tj ET")
    runs = page.fidelity[:clipping_paths].first[:runs]
    expect(runs.map { |run| run[:text_matrix].last(2) }).to eq([[10, 17], [10, 20]])
  end

  it "records equivalent text clips for a scaled Tm followed by Td and a single Tm" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = stream("BT /F1 1 Tf 7 Tr 12 0 0 12 0 0 Tm 10 0 Td (A) Tj ET")
    moved = page.fidelity
    page[:Contents] = stream("BT /F1 1 Tf 7 Tr 12 0 0 12 120 0 Tm (A) Tj ET")
    expect(moved).to eq(page.fidelity)
    expect(moved[:clipping_paths].first[:runs].first[:text_matrix]).to eq([12, 0, 0, 12, 120, 0])
  end

  it "applies Td and T* along the rotated text line axes" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, BaseFont: :Helvetica } } }
    page[:Contents] = stream("BT /F1 1 Tf 7 Tr 3 TL 0 1 -1 0 10 20 Tm 5 0 Td (A) Tj T* (B) Tj ET")
    runs = page.fidelity[:clipping_paths].first[:runs]
    expect(runs.map { |run| run[:text_matrix].last(2) }).to eq([[10, 25], [13, 25]])
  end

  it "records equivalent Type 3 glyph clips for scaled Td and a single Tm" do
    font = type3_font({ a: stream("10 0 d0 0 0 1 1 re W n") })
    page[:Resources] = { Font: { T3: font.ref } }
    page[:Contents] = stream("BT /T3 1 Tf 12 0 0 12 0 0 Tm 10 0 Td (a) Tj ET")
    moved = page.fidelity
    page[:Contents] = stream("BT /T3 1 Tf 12 0 0 12 120 0 Tm (a) Tj ET")
    expect(moved).to eq(page.fidelity)
    expect(moved[:clipping_paths].first[:path].first.last.last(2)).to eq([120, 0])
  end

  it "moves a vertical text clip along the text y axis without horizontal scaling" do
    page[:Resources] = { Font: { F1: { Subtype: :Type0, Encoding: :"Identity-V" } } }
    page[:Contents] = stream("BT /F1 12 Tf 50 Tz 7 Tr [500] TJ <0041> Tj ET")
    runs = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity[:clipping_paths].first[:runs]
    expect(runs).to contain_exactly(include(items: ["0041"], text_matrix: [1, 0, 0, 1, 0, -6]))
  end

  it "uses an embedded CMap's WMode for TJ adjustments in rotated text" do
    cmap = stream("/WMode 1 def", Type: :CMap, WMode: 1)
    page[:Resources] = { Font: { Vertical: { Subtype: :Type0, Encoding: cmap },
                                 Horizontal: { Subtype: :Type0, Encoding: :"Identity-H" } } }
    page[:Contents] = stream(<<~PDF)
      BT 7 Tr 50 Tz /Vertical 10 Tf 0 1 -1 0 10 20 Tm [-200] TJ <0041> Tj
      /Horizontal 10 Tf 0 1 -1 0 10 20 Tm [-200] TJ <0041> Tj ET
    PDF
    runs = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity[:clipping_paths].first[:runs]
    expect(runs.map { |run| run[:text_matrix].last(2) }).to eq([[8, 20], [10, 21]])
  end

  it "scopes form resources and captures the form group, bounding box and explicit clip" do
    form = stream(
      "custom BT /F1 10 Tf (inner) Tj ET 1 2 m 3 4 l W S",
      Subtype: :Form, BBox: [0, 0, 8, 9], Group: { S: :Transparency, K: true },
      Resources: { Font: { F1: { BaseFont: :Courier } } }
    )
    page[:Resources] = { Font: { F1: { BaseFont: :Helvetica } }, XObject: { Stamp: form } }
    page[:Contents] = stream("/Stamp Do BT /F1 12 Tf (outer) Tj ET")
    result = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    identity = [1, 0, 0, 1, 0, 0]
    expect(result).to eq(
      fonts: [
        { resource: [:F1], base_font: "Helvetica", embedded: false },
        { resource: %i[Stamp F1], base_font: "Courier", embedded: false },
      ],
      color_spaces: [{ family: :DeviceGray, components: 1 }],
      transparency_groups: [
        { resource: [:Stamp], kind: :Group, isolated: false, knockout: true, color_space: nil },
      ],
      clipping_paths: [
        { resource: [:Stamp], rule: :nonzero, path: [["re", [0, 0, 8, 9], identity]] },
        { resource: [:Stamp], rule: :nonzero, path: [["m", [1, 2], identity], ["l", [3, 4], identity]] },
      ],
      unsupported_operators: [{ resource: [:Stamp], operator: "custom", offset: 0 }]
    )
  end

  it "records the applied graphics state's font and soft mask, ignoring /None and unused masks" do
    group = stream("0 1 1 0 k", Subtype: :Form, Group: { S: :Transparency, CS: :DeviceGray })
    state = { Font: [{ BaseFont: :Courier, Subtype: :Type1 }, 10], SMask: { S: :Alpha, G: group } }
    page[:Resources] = { ExtGState: { Fade: state, Reset: { SMask: :None }, Unused: state } }
    page[:Contents] = stream("/Fade gs BT (masked) Tj ET /Reset gs")
    result = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    expect(result[:fonts]).to eq([{ resource: [:Fade], base_font: "Courier", subtype: :Type1, embedded: false }])
    expect(result[:color_spaces]).to eq([{ family: :DeviceCMYK, components: 4 }, { family: :DeviceGray, components: 1 }])
    groups = [
      { resource: [:Fade], kind: :Group, isolated: false, knockout: false, color_space: :DeviceGray },
      { resource: [:Fade], kind: :SMask, subtype: :Alpha },
    ]
    expect(result[:transparency_groups]).to eq(groups)
  end

  it "keeps each unsupported operator and its byte offset, excluding unrelated warnings" do
    content = "42 privateOp /Missing gs privateOp 1 0 0 rg"
    page[:Contents] = stream(content)
    warnings = [
      { resource: [], operator: "privateOp", offset: content.index("privateOp") },
      { resource: [], operator: "privateOp", offset: content.rindex("privateOp") },
    ]
    result = page.fidelity
    expect(result[:unsupported_operators]).to eq(warnings)
    expect(result[:color_spaces]).to eq([{ family: :DeviceRGB, components: 3 }])
  end

  it "includes the colour spaces of images, image masks, inline images and shadings" do
    mask = stream("x", Subtype: :Image, ColorSpace: :DeviceGray, Width: 1, Height: 1, BitsPerComponent: 8)
    image = stream("abcd", Subtype: :Image, ColorSpace: :DeviceCMYK, SMask: mask, Width: 1, Height: 1,
                           BitsPerComponent: 8)
    page[:Resources] = { XObject: { Im: image }, Shading: { Sh: { ShadingType: 2, ColorSpace: [:CalRGB, {}] } } }
    page[:Contents] = stream("/Im Do /Sh sh BI /W 1 /H 1 /BPC 8 /CS /RGB ID abc\nEI\n")
    result = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    expect(result[:color_spaces].map { |entry| entry[:family] }).to eq(%i[CalRGB DeviceCMYK DeviceGray DeviceRGB])
    expect(result[:transparency_groups]).to eq([{ resource: [:Im], kind: :SMask, subtype: :Image }])
  end

  it "detects drawing channels lost when a tiling pattern cell is replaced" do
    content = "/Sp cs 1 scn 0 0 5 5 re W n BT /F1 9 Tf (x) Tj ET badop"
    resources = { ColorSpace: { Sp: color_spaces[:Spot] }, Font: { F1: { BaseFont: :Helvetica, Subtype: :Type1 } } }
    fields = { Type: :Pattern, PatternType: 1, PaintType: 1, TilingType: 1, BBox: [0, 0, 10, 10],
               XStep: 10, YStep: 10, Resources: document.add(resources).ref }
    before = pattern_inventory(stream(content, **fields))
    after = pattern_inventory(stream("0 g 0 0 5 5 re f", **fields))

    expect(before).not_to eq(after)
    expect(before[:fonts]).to eq([{ resource: %i[P1 F1], base_font: "Helvetica", subtype: :Type1, embedded: false }])
    expect(before[:color_spaces]).to include(
      { resource: [:P1], family: :Pattern, pattern_type: 1 },
      { resource: %i[P1 Sp], family: :Separation, components: 1, alternate: :DeviceRGB, colorant_names: ["Vermilion"] }
    )
    expect(before[:clipping_paths]).to include(
      { resource: [:P1], rule: :nonzero, path: [["re", [0, 0, 5, 5], [1, 0, 0, 1, 0, 0]]] }
    )
    expect(before[:unsupported_operators]).to eq([{ resource: [:P1], operator: "badop", offset: content.index("badop") }])
    expect(after[:fonts]).to be_empty
    expect(after[:unsupported_operators]).to be_empty
  end

  it "records a shading's Separation through a pattern just as it does through sh" do
    shading = document.add({ ShadingType: 2, ColorSpace: color_spaces[:Spot] })
    page[:Resources] = { Shading: { Gradient: shading.ref } }
    page[:Contents] = stream("/Gradient sh")
    direct = page.fidelity[:color_spaces]
    before = pattern_inventory({ PatternType: 2, Shading: shading.ref })
    after = pattern_inventory({ PatternType: 2, Shading: { ShadingType: 2, ColorSpace: :DeviceRGB } })

    expect(before).not_to eq(after)
    expect(direct.first[:family]).to eq(:Separation)
    expect(before[:color_spaces]).to include(*direct, { resource: [:P1], family: :Pattern, pattern_type: 2 })
    expect(after[:color_spaces]).to include({ family: :DeviceRGB, components: 3 })
  end

  it "keeps cell clips in the initial page space regardless of when cm is applied" do
    cell = stream("0 0 5 5 re W n", PatternType: 1, BBox: [0, 0, 10, 10])
    page[:Resources] = { Pattern: { P1: cell } }
    page[:Contents] = stream("/Pattern cs /P1 scn 2 0 0 2 7 7 cm 0 0 9 9 re f")
    first = page.fidelity
    page[:Contents] = stream("2 0 0 2 7 7 cm /Pattern cs /P1 scn 0 0 9 9 re f")
    expect(page.fidelity).to eq(first)
    expect(first[:clipping_paths].map { |clip| clip[:path].first.last }).to eq([[1, 0, 0, 1, 0, 0]] * 2)
  end

  it "distinguishes genuine DeviceGray paint from an uncoloured cell using the caller's RGB" do
    cell = stream(
      "0 0 5 5 re B",
      Type: :Pattern, PatternType: 1, PaintType: 2, TilingType: 1,
      BBox: [0, 0, 10, 10], XStep: 10, YStep: 10, Resources: {}
    )
    page[:Resources] = { Pattern: { P1: cell }, ColorSpace: { Tint: [:Pattern, :DeviceRGB] } }
    drawing = "/Tint cs 1 0 0 /P1 scn 0 0 50 50 re f"
    page[:Contents] = stream(drawing)
    pattern_only = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity[:color_spaces]
    page[:Contents] = stream("#{drawing} 0 g 0 0 1 1 re f")
    with_gray = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity[:color_spaces]

    expect(with_gray - pattern_only).to eq([{ family: :DeviceGray, components: 1 }])
    expect(pattern_only).to contain_exactly(
      { resource: [:Tint], family: :Pattern, base: :DeviceRGB, components: 3 },
      { resource: [:P1], family: :Pattern, pattern_type: 1 }
    )
  end

  it "keeps the supplied stroke pattern colour inside the cell and restores the page's initial fill" do
    cell = stream(
      "0 0 5 5 re f",
      Type: :Pattern, PatternType: 1, PaintType: 2, TilingType: 1,
      BBox: [0, 0, 10, 10], XStep: 10, YStep: 10, Resources: { ColorSpace: { DefaultGray: [:CalGray, {}] } }
    )
    page[:Resources] = { Pattern: { P1: cell }, ColorSpace: { Tint: [:Pattern, :DeviceRGB] } }
    page[:Contents] = stream("/Tint CS 1 0 0 /P1 SCN 0 0 50 50 re S 0 0 1 1 re f")
    families = page.fidelity[:color_spaces].map { |space| space[:family] }
    expect(families).to contain_exactly(:Pattern, :Pattern, :DeviceGray)
  end

  it "isolates the cell's text rendering mode and restores the caller's mode" do
    cell = stream("BT /F1 9 Tf (x) Tj ET", PatternType: 1, Resources: { Font: { F1: { BaseFont: :Courier } } })
    page[:Resources] = { Pattern: { P1: cell }, Font: { F1: { BaseFont: :Helvetica } } }
    page[:Contents] = stream("7 Tr /Pattern cs /P1 scn 0 0 9 9 re f BT /F1 12 Tf (y) Tj ET")
    clips = page.fidelity[:clipping_paths]
    expect(clips.map { |clip| clip[:resource] }).to eq([[]])
    expect(clips.first[:kind]).to eq(:text)
  end

  it "uses the enclosing form's entry matrix for the pattern and restores the form's current matrix" do
    cell = stream("0 0 1 1 re W n", PatternType: 1, Matrix: [1, 0, 0, 1, 3, 4])
    form = stream(
      "1 0 0 1 6 7 cm /Pattern cs /P1 scn 0 0 2 2 re W f",
      Subtype: :Form, Matrix: [2, 0, 0, 2, 0, 0], Resources: { Pattern: { P1: cell } }
    )
    page[:Resources] = { XObject: { Stamp: form } }
    page[:Contents] = stream("1 0 0 1 10 20 cm /Stamp Do")
    matrices = page.fidelity[:clipping_paths].map { |clip| clip[:path].first.last }
    expect(matrices).to eq([[2, 0, 0, 2, 16, 28], [2, 0, 0, 2, 22, 34]])
  end

  it "detects colour, clipping and unsupported operators lost from a shown Type 3 glyph" do
    content = "10 0 d0 /Sp cs 1 scn 0 0 5 5 re W n 0 0 9 9 re f badop"
    font = type3_font({ a: stream(content), unused: stream("10 0 d0 unusedOp") })
    page[:Resources] = { Font: { T3: font.ref } }
    page[:Contents] = stream("BT /T3 9 Tf (a) Tj ET")
    before = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    document.resolve(font.value[:CharProcs])[:a] = stream("10 0 d0 0 g 0 0 9 9 re f")
    after = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity

    expect(before).not_to eq(after)
    expect(before[:color_spaces].first).to include(resource: %i[T3 a Sp], family: :Separation)
    expect(before[:clipping_paths]).to eq(
      [{ resource: %i[T3 a], rule: :nonzero, path: [["re", [0, 0, 5, 5], [0.9, 0, 0, 0.9, 0, 0]]] }]
    )
    expect(before[:unsupported_operators]).to eq(
      [{ resource: %i[T3 a], operator: "badop", offset: content.index("badop") }]
    )
    expect(after[:unsupported_operators]).to be_empty
    expect(after[:clipping_paths]).to be_empty
  end

  it "uses Type 3 encoding differences and advances across TJ strings and Tj" do
    glyph = stream("10 0 d0 0 0 1 1 re W n")
    font = type3_font({ a: glyph, logo: glyph }, Encoding: { BaseEncoding: :WinAnsiEncoding, Differences: [98, :logo] })
    page[:Resources] = { Font: { T3: font.ref } }
    page[:Contents] = stream("BT /T3 10 Tf 1 2 Td [(a) 100 (b)] TJ (a) Tj ET")
    clips = page.fidelity[:clipping_paths]
    expect(clips.map { |clip| clip[:resource] }).to eq([%i[T3 a], %i[T3 logo], %i[T3 a]])
    expect(clips.map { |clip| clip[:path].first.last.last(2) }).to eq([[1, 2], [10, 2], [20, 2]])
  end

  it "positions a Type 3 glyph clip after a preceding TrueType glyph's advance" do
    font = type3_font({ a: stream("1000 0 d0 0 0 1 1 re W n") },
                      FontMatrix: [0.001, 0, 0, 0.001, 0, 0], Widths: [1000, 1000])
    regular = { Subtype: :TrueType, FirstChar: 65, LastChar: 65, Widths: [1000] }
    page[:Resources] = { Font: { F1: regular, T: font.ref } }
    page[:Contents] = stream("BT /F1 10 Tf (A) Tj /T 10 Tf (a) Tj ET")
    clip = Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity[:clipping_paths].fetch(0)
    expect(clip[:resource]).to eq(%i[T a])
    expect(clip[:path].first.last).to eq([0.01, 0, 0, 0.01, 10, 0])
  end

  it "combines simple font widths, character and word spacing and TJ adjustments before scaling" do
    page[:Resources] = { Font: { F1: { Subtype: :Type1, FirstChar: 32, LastChar: 33, Widths: [300, 500] } } }
    page[:Contents] = stream("BT /F1 10 Tf 1 Tc 2 Tw 50 Tz 7 Tr [(!) 200 ( )] TJ (!) Tj ET")
    runs = page.fidelity[:clipping_paths].first[:runs]
    expect(runs.map { |run| run[:text_matrix].last(2) }).to eq([[0, 0], [5, 0]])
  end

  context "when a form shows text with the page's selected font" do
    def inherited_font_inventory(resources)
      glyph = stream("10 0 d0 /Sp cs 1 scn 0 0 5 5 re W n badop")
      font = type3_font({ a: glyph })
      form = stream("BT (a) Tj ET", Subtype: :Form, BBox: [0, 0, 10, 10], Resources: resources)
      page[:Resources] = { Font: { T3: font.ref }, XObject: { Stamp: form } }
      page[:Contents] = stream("/T3 9 Tf /Stamp Do")
      Eikogram::Pdf.parse(pdf_bytes).pages.first.fidelity
    end

    it "walks the inherited Type 3 glyph without a form font resource" do
      result = inherited_font_inventory({})
      expect(result[:color_spaces]).to contain_exactly(include(resource: %i[Stamp T3 a Sp], family: :Separation))
      expect(result[:clipping_paths]).to include(include(resource: %i[Stamp T3 a], rule: :nonzero))
      expect(result[:unsupported_operators]).to contain_exactly(include(resource: %i[Stamp T3 a], operator: "badop"))
      expect(result[:fonts]).to contain_exactly(include(resource: [:T3], subtype: :Type3))
    end

    it "keeps the page's font when the form defines the same name" do
      other = type3_font({ a: stream("10 0 d0 0 g otherOp") })
      result = inherited_font_inventory({ Font: { T3: other.ref } })
      expect(result[:unsupported_operators]).to contain_exactly(include(resource: %i[Stamp T3 a], operator: "badop"))
      expect(result[:color_spaces]).to contain_exactly(include(family: :Separation))
      expect(result[:clipping_paths]).to include(include(resource: %i[Stamp T3 a], rule: :nonzero))
      expect(result[:fonts]).to contain_exactly(include(resource: [:T3], subtype: :Type3))
    end
  end

  it "applies the recursion guard to Type 3 glyph procedures" do
    font = type3_font({ a: stream("10 0 d0 BT /T3 9 Tf (a) Tj ET") })
    font[:Resources] = { Font: { T3: font.ref } }
    page[:Resources] = { Font: { T3: font.ref } }
    page[:Contents] = stream("BT /T3 9 Tf (a) Tj ET")
    expect { page.fidelity }.to raise_error(Eikogram::Pdf::FormRecursionError, /invokes itself/)
  end

  it "follows the final name in uncoloured stroke patterns and guards cyclic cells" do
    cell = stream("/Pattern cs /Loop scn 0 0 1 1 re f", PatternType: 1)
    document.resolve(cell)[:Resources] = { Pattern: { Loop: cell } }
    page[:Resources] = { Pattern: { P: cell }, ColorSpace: { Uncolored: [:Pattern, :DeviceRGB] } }
    page[:Contents] = stream("/Uncolored CS 1 0 0 /P SCN 0 0 5 5 re S")
    expect { page.fidelity }.to raise_error(Eikogram::Pdf::FormRecursionError, /invokes itself/)
  end

  it "reports the same Indexed family and base for abbreviated and full inline image arrays" do
    page[:Contents] = stream("BI /W 1 /H 1 /BPC 8 /CS [/I /RGB 0 <000000>] ID a\nEI")
    abbreviated = page.fidelity[:color_spaces]
    page[:Contents] = stream("BI /W 1 /H 1 /BPC 8 /CS [/Indexed /DeviceRGB 0 <000000>] ID a\nEI")
    expect(abbreviated).to eq([{ family: :Indexed, components: 1, base: :DeviceRGB }])
    expect(abbreviated).to eq(page.fidelity[:color_spaces])
  end

  it "returns all five empty channels for a blank page" do
    expect(page.fidelity).to eq(fonts: [], color_spaces: [], transparency_groups: [],
                                clipping_paths: [], unsupported_operators: [])
  end
end
