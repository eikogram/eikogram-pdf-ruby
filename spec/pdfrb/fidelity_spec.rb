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
      color_spaces: [],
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

  it "returns all five empty channels for a blank page" do
    expect(page.fidelity).to eq(fonts: [], color_spaces: [], transparency_groups: [],
                                clipping_paths: [], unsupported_operators: [])
  end
end
