# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Eikogram::Pdf::Writer do
  let(:doc) { Eikogram::Pdf::Document.new }
  let(:io) { StringIO.new }

  def round_trip(document)
    output = StringIO.new
    document.write(io: output)
    Eikogram::Pdf.parse(output.string)
  end

  it "writes explicit empty resources without pinning them on the live page" do
    page = doc.pages.add
    expect(round_trip(doc).pages.first.value[:Resources]).to eq({})
    expect(page.value).not_to have_key(:Resources)

    font = doc.fonts.add("Helvetica")
    page.canvas.text("Hi", at: [8, 8], font: font, size: 16)
    expect(round_trip(doc).pages.first.value[:Resources][:Font]).to include(font)
  end

  it "keeps graphics-only siblings free of new tree bindings across writes without reopening" do
    target = doc.pages.add
    sibling = doc.pages.add
    sibling.canvas.rectangle(1, 2, 3, 4).fill
    original = sibling.decoded_content
    expect(round_trip(doc).pages[1].resources).to eq({})

    font = doc.fonts.add("Helvetica")
    target.canvas.text("Hi", at: [8, 8], font: font, size: 16)
    second = round_trip(doc)
    expect(second.pages.first.resources[:Font]).to include(font)
    expect(second.pages[1].resources).to eq({})

    logo = doc.create_form_xobject(name: "Logo")
    doc.pages.attach_resource(:XObject, logo.name, logo.stream.ref)
    target.canvas.draw_form_xobject(logo.name)
    third = round_trip(doc)
    expect(third.pages.first.resources[:Font]).to include(font)
    expect(third.pages.first.resources[:XObject]).to eq(Logo: logo.stream.ref)
    expect(third.pages[1].resources).to eq({})
    expect(third.pages[1].decoded_content).to eq(original)
    expect(sibling.value).not_to have_key(:Resources)
  end

  context "when editing pages after a write" do
    let(:reopened) do
      doc.pages.add
      doc.pages.add.canvas.rectangle(1, 2, 3, 4).fill
      round_trip(doc)
    end
    let(:page) { reopened.pages.first }
    let(:stream) { reopened.resolve(page.value[:Contents]) }

    it "resolves a new Canvas font only on the edited page" do
      canvas = page.canvas
      font = reopened.fonts.add("Helvetica")
      canvas.text("Hi", at: [8, 8], font: font, size: 16)

      result = round_trip(reopened)
      ref = result.pages.first.resources.fetch(:Font).fetch(font)
      expect(result.resolve(ref).value).to include(BaseFont: :Helvetica)
      expect(result.pages[1].resources).to eq({})
      expect(reopened.pages[1].resources).to eq({})
    end

    it "binds only the font selected by raw content and leaves graphics alone" do
      font = reopened.fonts.add("Helvetica")
      other = reopened.fonts.add("Courier")
      content = "BT /#{font} 12 Tf (/#{other} 20 Tf) Tj ET\n"
      stream.stream = content

      result = round_trip(reopened)
      fonts = result.pages.first.resources.fetch(:Font)
      expect(fonts.keys).to eq([font])
      expect(result.resolve(fonts.fetch(font)).value).to include(BaseFont: :Helvetica)
      expect(result.pages.first.decoded_content).to eq(content)
      expect(result.pages[1].resources).to eq({})
    end

    it "retains local and inherited font bindings when registering another font" do
      original = doc.fonts.add("Helvetica")
      doc.pages.add.canvas.text("Hi", at: [8, 8], font: original, size: 16)
      edited = round_trip(doc)
      added = edited.fonts.add("Courier")
      edited.pages.first.canvas.text("Bye", at: [8, 32], font: added, size: 16)

      result = round_trip(edited)
      fonts = result.pages.first.resources.fetch(:Font)
      expect(result.resolve(fonts.fetch(original)).value).to include(BaseFont: :Helvetica)
      expect(result.resolve(fonts.fetch(added)).value).to include(BaseFont: :Courier)
    end

    it "adds a font without modifying a shared indirect resource dictionary" do
      original = doc.add({ Type: :Font, Subtype: :Type1, BaseFont: :Courier })
      fonts = doc.add({ F1: original.ref })
      resources = doc.add({ Font: fonts.ref })
      doc.pages.pages_root[:Resources] = resources.ref
      target = doc.pages.add
      sibling = doc.pages.add
      target[:Resources] = sibling[:Resources] = resources.ref
      font = doc.fonts.add("Helvetica")
      target.canvas.text("Hi", at: [8, 8], font: font, size: 16)

      result = round_trip(doc)
      expect(result.pages.first.resources[:Font]).to include(:F1, font)
      expect(result.pages[1].resources).to eq(resources.ref)
      expect(result.resolve(fonts.ref).value).to eq(F1: original.ref)
      expect(resources.value).to eq(Font: fonts.ref)
      expect(fonts.value).to eq(F1: original.ref)
    end

    it "binds a new tree XObject on a reopened page with raw Contents" do
      logo = reopened.create_form_xobject(name: "Logo")
      reopened.pages.attach_resource(:XObject, logo.name, logo.stream.ref)
      stream.stream = "/Logo Do\n"
      result = round_trip(reopened)
      expect(result.pages.first.resources).to eq(XObject: { Logo: logo.stream.ref })
      expect(result.pages[1].resources).to eq({})
    end

    ["BT (unterminated /F1 12 Tf\n", "/F1 )", "BT /F1 (trailing\\"].each do |content|
      it "passes malformed content #{content.inspect} through byte-for-byte after registering a font" do
        reopened.fonts.add("Helvetica")
        stream.stream = content
        result = round_trip(reopened)
        expect(result.pages.first.resources).to eq({})
        expect(result.resolve(result.pages.first.value[:Contents]).stream).to eq(content)
      end
    end

    it "preserves the filter and encoded bytes when content cannot be decoded" do
      reopened.fonts.add("Helvetica")
      stream[:Filter] = :FlateDecode
      stream.stream = "invalid compressed data"
      result = round_trip(reopened)
      written = result.resolve(result.pages.first.value[:Contents])
      expect(written.value[:Filter]).to eq(:FlateDecode)
      expect(written.stream).to eq("invalid compressed data")
    end
  end

  it "writes a valid PDF header" do
    described_class.write(doc, io)
    io.rewind
    header = io.gets
    expect(header).to start_with("%PDF-1.4")
    binary_marker = io.gets
    expect(binary_marker).to start_with("%\xE2\xE3\xCF\xD3".b)
  end

  it "writes a trailer with %%EOF" do
    described_class.write(doc, io)
    io.rewind
    body = io.read
    expect(body).to end_with("%%EOF\n")
    expect(body).to include("startxref")
    expect(body).to include("/Root")
  end

  it "writes an xref section with the Catalog object" do
    described_class.write(doc, io)
    io.rewind
    body = io.read
    expect(body).to include("xref")
    expect(body).to include("/Type /Catalog")
    expect(body).to include("/Type /Pages")
  end

  describe ".serializer_for encryption handling" do
    def encrypted_doc
      Eikogram::Pdf::Document.new.tap do |d|
        d.pages.add
        handler = Eikogram::Pdf::Encryption::StandardSecurityHandler
          .for_v5(user_password: "s3cret", owner_password: "s3cret")
        encrypt_dict = d.add(handler.encrypt_dict,
                             type: Eikogram::Pdf::Model::Cos::Dictionary)
        d.trailer[:Encrypt] = encrypt_dict.ref
        d.trailer[:ID] = ["id0id0id0id0id0".b, "id0id0id0id0id0".b]
        d.metadata[:Title] = "topsecret title"
        d
      end
    end

    it "encrypts string payloads when the password verifies" do
      doc = encrypted_doc
      doc.config["encryption.password"] = "s3cret"
      out = StringIO.new
      described_class.write(doc, out)

      body = out.string
      expect(body).not_to include("topsecret title")
      expect(body).to include("/Encrypt")
    end

    it "raises EncryptionError when the password does not verify" do
      doc = encrypted_doc
      doc.config["encryption.password"] = "wrong"
      out = StringIO.new

      expect { described_class.write(doc, out) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /password/)
    end
  end
end

RSpec.describe "end-to-end Document write/read" do
  it "round-trips an empty doc through write -> read" do
    src = Eikogram::Pdf::Document.new
    out = StringIO.new
    Eikogram::Pdf::Writer.write(src, out)

    out.rewind
    dest = Eikogram::Pdf::Document.new(io: StringIO.new(out.string.b))
    expect(dest.catalog[:Type]).to eq(:Catalog)
    pages_ref = dest.catalog.value[:Pages]
    pages = dest.object(pages_ref)
    expect(pages[:Count]).to eq(0)
  end
end
