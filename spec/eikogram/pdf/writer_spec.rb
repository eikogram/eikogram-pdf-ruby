# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Eikogram::Pdf::Writer do
  let(:doc) { Eikogram::Pdf::Document.new }
  let(:io) { StringIO.new }

  it "writes a valid PDF header" do
    described_class.write(doc, io)
    io.rewind
    header = io.gets
    expect(header).to start_with("%PDF-1.4")
    binary_marker = io.gets
    expect(binary_marker).to start_with("%\xE2\xE3\xCF\xD3".b)
  end

  it "writes empty page resources without masking fonts added on a later write" do
    page = doc.pages.add
    doc.write(io: io)
    expect(Eikogram::Pdf.parse(io.string).pages.first.value[:Resources]).to eq({})

    font = doc.fonts.add("Helvetica")
    page.canvas.text("Hi", at: [8, 8], font: font, size: 16)
    second = StringIO.new
    doc.write(io: second)
    expect(Eikogram::Pdf.parse(second.string).pages.first.value[:Resources][:Font]).to include(font)
  end

  it "resolves a new font only on the edited page after reopening two blank pages" do
    2.times { doc.pages.add }
    doc.write(io: io)
    reopened = Eikogram::Pdf.parse(io.string)
    canvas = reopened.pages.first.canvas
    font = reopened.fonts.add("Helvetica")
    canvas.text("Hi", at: [8, 8], font: font, size: 16)

    second = StringIO.new
    reopened.write(io: second)
    result = Eikogram::Pdf.parse(second.string)
    ref = result.pages.first.resources.dig(:Font, font)
    expect(result.resolve(ref).value).to include(Type: :Font, Subtype: :Type1, BaseFont: :Helvetica)
    expect(result.pages[1].resources).to eq({})
  end

  it "binds only the font used in raw content without changing a graphics-only page" do
    doc.pages.add
    doc.pages.add.canvas.rectangle(1, 2, 3, 4).fill
    doc.write(io: io)
    reopened = Eikogram::Pdf.parse(io.string)
    font = reopened.fonts.add("Helvetica")
    reopened.fonts.add("Courier")
    stream = reopened.resolve(reopened.pages.first.value[:Contents])
    stream.stream = "BT /#{font} 12 Tf 8 8 Td (Hi) Tj ET\n"

    second = StringIO.new
    reopened.write(io: second)
    result = Eikogram::Pdf.parse(second.string)
    fonts = result.pages.first.resources.fetch(:Font)
    expect(fonts.keys).to eq([font])
    expect(result.resolve(fonts.fetch(font)).value).to include(BaseFont: :Helvetica)
    expect(result.pages[1].resources).to eq({})
  end

  context "when discovering resources on a reopened page" do
    let(:reopened) do
      doc.pages.add
      doc.write(io: io)
      Eikogram::Pdf.parse(io.string)
    end
    let(:stream) { reopened.resolve(reopened.pages.first.value[:Contents]) }

    it "passes an unterminated string through unchanged after a font is registered" do
      reopened.fonts.add("Helvetica")
      stream.stream = "BT (unterminated \n"

      output = StringIO.new
      reopened.write(io: output)
      page = Eikogram::Pdf.parse(output.string).pages.first
      expect(page.decoded_content).to eq("BT (unterminated \n")
      expect(page.resources).to eq({})
    end

    it "preserves the encoded bytes and filter when content cannot be decoded" do
      reopened.fonts.add("Helvetica")
      stream.value[:Filter] = :FlateDecode
      stream.stream = "invalid compressed data"

      output = StringIO.new
      reopened.write(io: output)
      result = Eikogram::Pdf.parse(output.string)
      written = result.resolve(result.pages.first.value[:Contents])
      expect(written.value[:Filter]).to eq(:FlateDecode)
      expect(written.stream).to eq("invalid compressed data")
    end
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
