# frozen_string_literal: true

require "spec_helper"

RSpec.describe Eikogram::Pdf::Conform do
  let(:document) do
    doc = Eikogram::Pdf::Document.new
    doc.pages.add
    doc
  end

  describe ".validate" do
    it "returns a LensCore diagnostics v1 report" do
      report = described_class.validate(document, profile: :pdf_a)

      expect(report).to be_a(LensCore::Report)
      expect(report.valid).to be(false)
      expect(report.producer.name).to eq("eikogram-pdf-conform")
      expect(report.producer.version).to eq(described_class::VERSION)
      expect(report.profile.id).to eq("pdf-a-2")
      expect(report.profile.citations.first.uri).to eq("https://www.iso.org/obp/ui/#iso:std:iso:19005")
    end

    it "maps violations to lens_core diagnostics" do
      report = described_class.validate(document, profile: :pdf_a)
      diagnostic = report.diagnostics.first

      expect(diagnostic.severity).to eq("error")
      expect(diagnostic.kind).to eq(diagnostic.context["rule_id"])
      expect(diagnostic.requirement_id).to eq("pdf.#{diagnostic.context['rule_id']}")
      expect(diagnostic.message).to be_a(String)
      expect(diagnostic.context["spec_clause"]).to be_a(String)
    end

    it "accepts a level within a profile family" do
      a1 = described_class.validate(document, profile: :pdf_a, level: :a1b)
      a4 = described_class.validate(document, profile: :pdf_a, level: :a4)

      expect(a1.profile.id).to eq("pdf-a-1")
      expect(a4.profile.id).to eq("pdf-a-4")
    end

    it "rejects a level for a profile without levels" do
      expect { described_class.validate(document, profile: :pdf_ua, level: :ua1) }
        .to raise_error(ArgumentError, /takes no level/)
    end

    it "rejects an unknown profile" do
      expect { described_class.validate(document, profile: :nope) }
        .to raise_error(ArgumentError, /unknown profile/)
    end

    it "accepts PDF bytes" do
      io = StringIO.new
      document.write(io: io)
      report = described_class.validate(io.string, profile: :tagged_pdf)

      expect(report).to be_a(LensCore::Report)
      expect(report.profile.id).to eq("taggedpdf")
    end

    it "passes the caller timestamp through and never defaults it" do
      time = Time.utc(2026, 12, 29, 12, 0, 0)
      report = described_class.validate(document, profile: :ltv, timestamp: time)

      expect(report.timestamp).to eq(time)
      expect(described_class.validate(document, profile: :ltv).timestamp).to be_nil
    end

    it "round-trips the report through the lens_core v1 schema" do
      report = described_class.validate(document, profile: :pdf_a)
      parsed = LensCore::Report.from_h(JSON.parse(JSON.generate(report.to_h)))

      expect(parsed.to_h).to eq(report.to_h)
    end

    it "keeps the producer identity of the lens as first shipped" do
      expect(described_class::LensReport::PRODUCER).to eq("eikogram-pdf-conform")
      expect(described_class::VERSION).to eq("0.1.0")
    end
  end

  describe ".check" do
    it "returns the internal validation result" do
      result = described_class::Validator.check(document, profile: :pdf_a)

      expect(result).to be_a(Eikogram::Pdf::Conformance::ValidationResult)
    end

    it "is exposed on the module and never builds a lens_core report" do
      result = described_class.check(document, profile: :pdf_x, level: :x1a)

      expect(result).to be_a(Eikogram::Pdf::Conformance::ValidationResult)
      expect(result.profile).to eq("PDF/X-1a")
    end
  end
end
