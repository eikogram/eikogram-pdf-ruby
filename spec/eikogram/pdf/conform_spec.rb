# frozen_string_literal: true

require "spec_helper"
require "pathname"
require "tempfile"

# The conformance-lens entry points on the base module
# (folded in from the eikogram-pdf-conform gem).
RSpec.describe "Eikogram::Pdf conformance lens entry points" do
  let(:document) do
    Eikogram::Pdf::Document.new.tap do |doc|
      doc.pages.add
    end
  end
  let(:bytes) do
    io = StringIO.new
    document.write(io: io)
    io.string
  end

  # Yields the path of a temporary PDF file holding +bytes+.
  def with_pdf_file(content)
    Tempfile.create(["eikogram-pdf-conform", ".pdf"], binmode: true) do |file|
      file.write(content)
      file.flush
      yield file.path
    end
  end

  describe ".validate" do
    it "returns the report of the embedded lens" do
      report = Eikogram::Pdf.validate(document, profile: :pdf_a)

      expect(report).to be_a(LensCore::Report)
      expect(report.to_h)
        .to eq(Eikogram::Pdf::Conform.validate(document, profile: :pdf_a).to_h)
    end

    it "accepts a document, a Pathname and PDF bytes alike" do
      with_pdf_file(bytes) do |path|
        from_document = Eikogram::Pdf.validate(document, profile: :pdf_a)
        from_bytes = Eikogram::Pdf.validate(bytes, profile: :pdf_a)
        from_path = Eikogram::Pdf.validate(Pathname.new(path), profile: :pdf_a)
        from_file = Eikogram::Pdf.validate_file(path, profile: :pdf_a)

        expect(from_bytes.to_h).to eq(from_document.to_h)
        expect(from_path.to_h).to eq(from_document.to_h)
        expect(from_file.to_h).to eq(from_document.to_h)
      end
    end

    it "passes the level and the caller timestamp through to the file entry point" do
      time = Time.utc(2026, 12, 29, 12, 0, 0)
      with_pdf_file(bytes) do |path|
        report = Eikogram::Pdf.validate_file(path, profile: :pdf_a, level: :a4,
                                                   timestamp: time)

        expect(report.profile.id).to eq("pdf-a-4")
        expect(report.timestamp).to eq(time)
      end
    end

    it "raises for a file that does not exist" do
      expect { Eikogram::Pdf.validate_file("/nonexistent/document.pdf", profile: :pdf_a) }
        .to raise_error(Errno::ENOENT)
    end

    it "rejects an unknown profile and a level for a profile without levels" do
      expect { Eikogram::Pdf.validate(document, profile: :nope) }
        .to raise_error(ArgumentError, /unknown profile/)
      expect { Eikogram::Pdf.validate(document, profile: :tagged_pdf, level: :ua1) }
        .to raise_error(ArgumentError, /takes no level/)
    end

    it "selects the PDF/UA and WTPDF levels" do
      ua2 = Eikogram::Pdf.validate(bytes, profile: :pdf_ua, level: :ua2)
      wt1r = Eikogram::Pdf.validate(bytes, profile: :wtpdf, level: :wt1r)

      expect(ua2.profile.id).to eq("pdf-ua-2")
      expect(wt1r.profile.id).to eq("wtpdf-1-0-reuse")
    end

    it "dispatches every profile family" do
      ids = Eikogram::Pdf::Conform::Validator::PROFILES.keys.map do |family|
        Eikogram::Pdf.validate(bytes, profile: family).profile.id
      end

      expected = %w[
        pdf-a-2 pdf-x-4 pdf-ua-1 pdf-vt-1 pdf-2-0-af pades-b-b ltv taggedpdf
        structure-elements pdf-a-4-deep pdf-ua-2-deep pdf-ua-tagging-deep
        wtpdf-1-0-accessibility
      ]

      expect(ids).to eq(expected)
    end

    it "validates inside a worker Ractor" do
      Eikogram::Pdf.validate(bytes, profile: :pdf_a)
      valid, profile_id = ractor_result(worker_ractor(bytes) do |source|
        report = Eikogram::Pdf.validate(source, profile: :pdf_a)
        [report.valid, report.profile.id]
      end)

      expect([valid, profile_id]).to eq([false, "pdf-a-2"])
    end
  end

  describe "the lens constants" do
    it "publishes the profile table and the citations frozen and shareable" do
      [Eikogram::Pdf::Conform::Validator::PROFILES,
       Eikogram::Pdf::Conform::LensCitations::STANDARDS].each do |table|
        expect(table).to be_frozen
        expect(table.values).to all(be_frozen)
        expect(Ractor.shareable?(table)).to be(true)
      end
    end
  end
end
