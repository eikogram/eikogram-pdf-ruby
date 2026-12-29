# frozen_string_literal: true

require "spec_helper"

RSpec.describe Eikogram::Pdf::Document::Stamps do
  let(:doc) { Eikogram::Pdf::Document.new }

  it "keeps a stamped page editable through Canvas after another reopen" do
    page = doc.pages.add
    name = doc.stamps.stamp_page(page, doc.create_form_xobject.stream)
    output = StringIO.new
    doc.write(io: output)
    reopened = Eikogram::Pdf.parse(output.string)
    target = reopened.pages.first
    original = target.decoded_content
    expect(original).to include("/#{name} Do")

    target.canvas.rectangle(1, 2, 3, 4).fill
    expect(target.decoded_content).to start_with(original).and end_with("1 2 3 4 re\nf\n")
  end

  it "reserves a form name registered between stamps" do
    page = doc.pages.add
    first = doc.create_form_xobject
    first_name = doc.stamps.stamp_page(page, first.stream)
    logo = doc.create_form_xobject(name: "St2")
    logo.register_on_page(page)
    page.canvas.draw_form_xobject(logo.name)

    second = doc.create_form_xobject
    second_name = doc.stamps.stamp_page(page, second.stream)
    expect(second_name).not_to eq(logo.name)
    expect(page.resources[:XObject]).to eq(first_name => first.stream.ref, logo.name => logo.stream.ref,
                                           second_name => second.stream.ref)
    expect(page.decoded_content).to include("/St2 Do", "/#{second_name} Do")
  end

  it "appends to a private copy of an indirect Contents array shared with another page" do
    target = doc.pages.add
    sibling = doc.pages.add
    original = target.value[:Contents]
    doc.resolve(original).stream = "1 2 3 4 re f"
    contents = doc.add([original])
    target[:Contents] = sibling[:Contents] = contents.ref
    output = StringIO.new
    doc.write(io: output)
    reopened = Eikogram::Pdf.parse(output.string)

    name = reopened.stamps.stamp_page(reopened.pages.first, reopened.create_form_xobject.stream)
    expect(reopened.pages.first.decoded_content).to start_with("1 2 3 4 re f\n").and include("/#{name} Do")
    expect(reopened.pages[1].value[:Contents]).to eq(contents.ref)
    expect(reopened.resolve(contents.ref).value).to eq([original])
    expect(reopened.pages[1].decoded_content).to eq("1 2 3 4 re f")
  end
end
