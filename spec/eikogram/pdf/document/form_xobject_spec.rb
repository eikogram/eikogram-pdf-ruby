# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Eikogram::Pdf::Document::FormXObject do
  let(:doc) { Eikogram::Pdf::Document.new }

  it "creates a Form XObject with a canvas" do
    form = doc.create_form_xobject(name: "Logo", bbox: [0, 0, 100, 50])
    font = doc.fonts.add("Helvetica")
    form.canvas.text("LOGO", at: [10, 10], font: font, size: 24)
    form.finalize!

    expect(form.stream[:Subtype]).to eq(:Form)
    expect(form.stream[:BBox]).to eq([0, 0, 100, 50])
    expect(form.stream.stream).to include("LOGO")
    expect(form.stream.value[:Resources].dig(:Font, font)).to eq(doc.pages.pages_root.value[:Resources][:Font][font])
  end

  it "registers on a page" do
    form = doc.create_form_xobject(name: "Header")
    page = doc.pages.add
    form.register_on_page(page)

    xobjects = page.value[:Resources][:XObject]
    expect(xobjects[:Header]).not_to be_nil
  end

  it "copies inherited indirect dictionaries without changing the sibling or the originals" do
    page = doc.pages.add
    sibling = doc.pages.add
    logo = doc.create_form_xobject(name: "Logo")
    xobjects = doc.add({ Logo: logo.stream.ref })
    resources = doc.add({ XObject: xobjects.ref, ColorSpace: { Ink: :DeviceGray } })
    doc.pages.pages_root[:Resources] = resources.ref
    stamp = doc.create_form_xobject(name: "Stamp")
    stamp.register_on_page(page)

    expect(page.resources).to eq(ColorSpace: { Ink: :DeviceGray },
                                 XObject: { Logo: logo.stream.ref, Stamp: stamp.stream.ref })
    expect(sibling.resources).to eq(resources.ref)
    expect(resources.value[:XObject]).to eq(xobjects.ref)
    expect(xobjects.value).to eq(Logo: logo.stream.ref)
  end

  it "detaches a shared direct XObject dictionary after a write" do
    page = doc.pages.add
    sibling = doc.pages.add
    logo = doc.create_form_xobject(name: "Logo")
    xobjects = { Logo: logo.stream.ref }
    page[:Resources] = { XObject: xobjects }
    sibling[:Resources] = { XObject: xobjects }
    doc.write(io: StringIO.new)

    stamp = doc.create_form_xobject(name: "Stamp")
    stamp.register_on_page(page)
    expect(page.resources[:XObject]).to include(Stamp: stamp.stream.ref)
    expect(sibling.resources).to eq(XObject: { Logo: logo.stream.ref })
    expect(xobjects).to eq(Logo: logo.stream.ref)
  end

  it "keeps a font used before malformed raw content when registering a form" do
    doc.pages.add
    output = StringIO.new
    doc.write(io: output)
    reopened = Eikogram::Pdf.parse(output.string)
    page = reopened.pages.first
    font = reopened.fonts.add("Helvetica")
    content = "BT /#{font} 12 Tf (Hi) Tj ET\n["
    reopened.resolve(page.value[:Contents]).stream = content
    stamp = reopened.create_form_xobject(name: "Stamp")
    stamp.register_on_page(page)

    expect(page.resources[:XObject]).to include(Stamp: stamp.stream.ref)
    expect(page.resources[:Font]).to include(font)
    expect(page.decoded_content).to eq(content)
  end

  it "allocates a fresh stamp name when stamping the same page after reopening" do
    page = doc.pages.add
    first = doc.create_form_xobject
    name = doc.stamps.stamp_page(page, first.stream)
    output = StringIO.new
    doc.write(io: output)
    reopened = Eikogram::Pdf.parse(output.string)

    second = reopened.create_form_xobject
    target = reopened.pages.first
    added = reopened.stamps.stamp_page(target, second.stream)
    expect(added).not_to eq(name)
    expect(target.resources[:XObject]).to eq(name => first.stream.ref, added => second.stream.ref)
  end

  it "round-trips through write + read" do
    form = doc.create_form_xobject(name: "Template", bbox: [0, 0, 200, 100])
    font = doc.fonts.add("Helvetica")
    form.canvas.text("Reusable", at: [10, 50], font: font, size: 12)
    form.finalize!

    page = doc.pages.add
    form.register_on_page(page)

    out = StringIO.new
    doc.write(io: out)

    reloaded = Eikogram::Pdf::Document.new(io: StringIO.new(out.string))
    page = reloaded.pages[0]
    xobjects = begin
      page[:Resources][:XObject]
    rescue StandardError
      nil
    end
    if xobjects.nil?
      xobjects = begin
        reloaded.object(page[:Resources])[:XObject]
      rescue StandardError
        nil
      end
    end

    expect(xobjects).not_to be_nil
  end
end
