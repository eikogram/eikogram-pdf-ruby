# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "pathname"
require "tmpdir"
require_relative "../../../support/conformance_fixtures"
require_relative "../../../support/verapdf_parity"

RSpec.describe "PDF standards conformance profiles" do
  def validate(bytes_or_doc, profile:, level: nil)
    Eikogram::Pdf.validate(bytes_or_doc, profile: profile, level: level)
  end

  def kinds(report)
    report.diagnostics.select { |d| d.severity == "error" }.map(&:kind)
  end

  def document_element(doc)
    doc.structure.each_element.find { |e| e.value[:S] == :Document }
  end

  def add_math(doc)
    node = doc.structure.add_child(document_element(doc), :math)
    ns = doc.add({ Type: :Namespace, NS: "http://www.w3.org/1998/Math/MathML" },
                 type: Eikogram::Pdf::Model::Cos::Dictionary)
    node.value[:NS] = ns.ref
    node
  end

  describe "PDF/A levels" do
    it "expresses every PDF/A flavour" do
      expect(Eikogram::Pdf::Conformance::PdfA.profiles.keys)
        .to include(:a1a, :a1b, :a2a, :a2b, :a2u,
                    :a3a, :a3b, :a3u, :a4, :a4e, :a4f)
    end

    it "accepts a conforming PDF/A-2u and flags a nonconforming one" do
      conforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U"),
      )
      report = validate(conforming, profile: :pdf_a, level: :a2u)

      expect(report.profile.id).to eq("pdf-a-2u")
      expect(report.valid).to be(true)

      nonconforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa_document(part: 2, conformance: "B"),
      )
      bad = validate(nonconforming, profile: :pdf_a, level: :a2u)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("pdfa-id")
    end

    it "accepts a conforming PDF/A-3u and flags a nonconforming one" do
      conforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa_document(part: 3, conformance: "U"),
      )
      report = validate(conforming, profile: :pdf_a, level: :a3u)

      expect(report.profile.id).to eq("pdf-a-3u")
      expect(report.valid).to be(true)

      nonconforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa_document(part: 3, conformance: "B"),
      )
      bad = validate(nonconforming, profile: :pdf_a, level: :a3u)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("pdfa-id")
    end

    it "flags a font without a Unicode mapping in PDF/A-2u" do
      doc = PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U")
      doc.add({ Type: :Font, Subtype: :Type0, BaseFont: :F1,
                Encoding: :"Identity-H" },
              type: Eikogram::Pdf::Model::Cos::Dictionary)

      report = validate(PdfConformanceFixtures.bytes(doc),
                        profile: :pdf_a, level: :a2u)
      expect(report.valid).to be(false)
      expect(kinds(report)).to include("unicode-1")
    end

    it "flags an invalid ToUnicode mapping for a used character code" do
      doc = PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U")
      cmap = doc.add({}, type: Eikogram::Pdf::Model::Cos::Stream)
      cmap.stream = "beginbfchar\n<41> <0000>\nendbfchar\n"
      doc.add({ Type: :Font, Subtype: :TrueType, BaseFont: :F1,
                Encoding: :WinAnsiEncoding, ToUnicode: cmap.ref },
              type: Eikogram::Pdf::Model::Cos::Dictionary)
      content = doc.add({}, type: Eikogram::Pdf::Model::Cos::Stream)
      content.stream = "BT /F1 12 Tf (A) Tj ET\n"
      doc.pages.first.value[:Contents] = content.ref

      report = validate(PdfConformanceFixtures.bytes(doc),
                        profile: :pdf_a, level: :a2u)
      expect(report.valid).to be(false)
      expect(kinds(report)).to include("unicode-2")
    end

    it "accepts a conforming PDF/A-4e and flags a PDF 2.0 violation" do
      conforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa4_document(conformance: "E"),
      )
      report = validate(conforming, profile: :pdf_a, level: :a4e)

      expect(report.profile.id).to eq("pdf-a-4e")
      expect(report.valid).to be(true)

      doc = PdfConformanceFixtures.pdfa4_document(conformance: "E")
      doc.version = "1.7"
      bad = validate(PdfConformanceFixtures.bytes(doc),
                     profile: :pdf_a, level: :a4e)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("a4-1")
    end

    it "flags a 3D stream whose subtype is not U3D or PRC in PDF/A-4e" do
      doc = PdfConformanceFixtures.pdfa4_document(conformance: "E")
      stream = doc.add({ Type: :"3D", Subtype: :glTF },
                       type: Eikogram::Pdf::Model::Cos::Stream)
      stream.stream = "not-a-u3d"

      report = validate(PdfConformanceFixtures.bytes(doc),
                        profile: :pdf_a, level: :a4e)
      expect(report.valid).to be(false)
      expect(kinds(report)).to include("a4e-1")
    end

    it "accepts a conforming PDF/A-4f and requires the EmbeddedFiles tree" do
      conforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa4_document(conformance: "F", embedded: true),
      )
      report = validate(conforming, profile: :pdf_a, level: :a4f)

      expect(report.profile.id).to eq("pdf-a-4f")
      expect(report.valid).to be(true)

      nonconforming = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.pdfa4_document(conformance: "F"),
      )
      bad = validate(nonconforming, profile: :pdf_a, level: :a4f)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("a4f-1")
    end

    it "flags an embedded FileSpec without AFRelationship in PDF/A-4f" do
      doc = PdfConformanceFixtures.pdfa4_document(conformance: "F")
      stream = doc.add({ Type: :EmbeddedFile, Subtype: :"application/pdf" },
                       type: Eikogram::Pdf::Model::Cos::Stream)
      stream.stream = "embedded"
      filespec = doc.add(
        { Type: :Filespec, F: "sample.pdf", UF: "sample.pdf",
          EF: { F: stream.ref, UF: stream.ref } },
        type: Eikogram::Pdf::Model::Cos::Dictionary,
      )
      names = doc.add(
        { EmbeddedFiles: { Names: ["sample.pdf", filespec.ref] } },
        type: Eikogram::Pdf::Model::Cos::Dictionary,
      )
      doc.catalog.value[:Names] = names.ref

      report = validate(PdfConformanceFixtures.bytes(doc),
                        profile: :pdf_a, level: :a4f)
      expect(report.valid).to be(false)
      expect(kinds(report)).to include("a4-embed-2")
    end
  end

  describe "PDF/UA-2" do
    it "accepts a conforming PDF/UA-2 document" do
      bytes = PdfConformanceFixtures.bytes(PdfConformanceFixtures.ua2_document)
      report = validate(bytes, profile: :pdf_ua, level: :ua2)

      expect(report.profile.id).to eq("pdf-ua-2")
      expect(report.valid).to be(true)
    end

    it "flags a PDF/UA-2 document without the pdfuaid identification" do
      bytes = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a),
      )
      report = validate(bytes, profile: :pdf_ua, level: :ua2)

      expect(report.valid).to be(false)
      expect(kinds(report)).to include("ua2-id-1")
    end

    it "flags missing DisplayDocTitle, namespace and PDF 2.0" do
      no_title = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.ua2_document(display_title: false),
      )
      expect(kinds(validate(no_title, profile: :pdf_ua, level: :ua2)))
        .to include("ua2-vp-1")

      no_namespace = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.ua2_document(parent_namespace: false),
      )
      expect(kinds(validate(no_namespace, profile: :pdf_ua, level: :ua2)))
        .to include("ua2-common-4")

      pdf17 = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.ua2_document(version: "1.7"),
      )
      expect(kinds(validate(pdf17, profile: :pdf_ua, level: :ua2)))
        .to include("ua2-1")
    end

    it "flags accessibility and structure violations" do
      figure = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.ua2_document(element: :Figure),
      )
      expect(kinds(validate(figure, profile: :pdf_ua, level: :ua2)))
        .to include("ua-5")

      h_type = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.ua2_document(element: :H),
      )
      expect(kinds(validate(h_type, profile: :pdf_ua, level: :ua2)))
        .to include("ua2-common-5")

      maths = PdfConformanceFixtures.ua2_document
      add_math(maths)
      expect(kinds(validate(PdfConformanceFixtures.bytes(maths),
                            profile: :pdf_ua, level: :ua2)))
        .to include("ua2-math-1")

      xfa = PdfConformanceFixtures.ua2_document
      acro = xfa.add({ Fields: [], XFA: "xfa" },
                     type: Eikogram::Pdf::Model::Cos::Dictionary)
      xfa.catalog.value[:AcroForm] = acro.ref
      expect(kinds(validate(PdfConformanceFixtures.bytes(xfa),
                            profile: :pdf_ua, level: :ua2)))
        .to include("ua2-common-10")
    end

    it "flags a table header cell without Scope or Headers" do
      doc = PdfConformanceFixtures.ua2_document
      table = doc.structure.add_child(document_element(doc), :Table)
      row = doc.structure.add_child(table, :TR)
      header = doc.structure.add_child(row, :TH)

      bad = validate(PdfConformanceFixtures.bytes(doc),
                     profile: :pdf_ua, level: :ua2)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("ua2-common-13")

      header.value[:Scope] = :Column
      good = validate(PdfConformanceFixtures.bytes(doc),
                      profile: :pdf_ua, level: :ua2)
      expect(good.valid).to be(true)
    end

    it "flags a font without a ToUnicode CMap" do
      doc = PdfConformanceFixtures.ua2_document
      doc.add({ Type: :Font, Subtype: :TrueType, BaseFont: :F1 },
              type: Eikogram::Pdf::Model::Cos::Dictionary)

      report = validate(PdfConformanceFixtures.bytes(doc),
                        profile: :pdf_ua, level: :ua2)
      expect(report.valid).to be(false)
      expect(kinds(report)).to include("ua2-common-17")
    end

    it "flags a widget annotation outside a Form structure element" do
      doc = PdfConformanceFixtures.ua2_document
      annot = doc.add({ Type: :Annot, Subtype: :Widget, Rect: [0, 0, 10, 10] },
                      type: Eikogram::Pdf::Model::Cos::Dictionary)
      page = doc.pages.first
      page.value[:Annots] = [annot.ref]
      page.value[:Tabs] = :S
      parent = doc.structure.add_child(document_element(doc), :P)
      parent.value[:K] = [annot.ref]

      bad = validate(PdfConformanceFixtures.bytes(doc),
                     profile: :pdf_ua, level: :ua2)
      expect(bad.valid).to be(false)
      expect(kinds(bad)).to include("ua2-common-14")

      parent.value[:S] = :Form
      good = validate(PdfConformanceFixtures.bytes(doc),
                      profile: :pdf_ua, level: :ua2)
      expect(good.valid).to be(true)
    end
  end

  describe "WTPDF 1.0" do
    it "accepts conforming wt1a and wt1r documents" do
      wt1a = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a),
      )
      report_a = validate(wt1a, profile: :wtpdf, level: :wt1a)
      expect(report_a.profile.id).to eq("wtpdf-1-0-accessibility")
      expect(report_a.valid).to be(true)

      wt1r = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1r,
                                              display_title: false),
      )
      report_r = validate(wt1r, profile: :wtpdf, level: :wt1r)
      expect(report_r.profile.id).to eq("wtpdf-1-0-reuse")
      expect(report_r.valid).to be(true)
    end

    it "requires the conformance-level declaration URI" do
      wt1a = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a),
      )
      wrong = validate(wt1a, profile: :wtpdf, level: :wt1r)
      expect(wrong.valid).to be(false)
      expect(kinds(wrong)).to include("wtpdf-decl-2")

      wt1r = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1r,
                                              display_title: false),
      )
      wrong_r = validate(wt1r, profile: :wtpdf, level: :wt1a)
      expect(wrong_r.valid).to be(false)
      expect(kinds(wrong_r)).to include("wtpdf-decl-1")
    end

    it "relaxes the figure and DisplayDocTitle rules for wt1r" do
      figure_a = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a,
                                              element: :Figure),
      )
      expect(kinds(validate(figure_a, profile: :wtpdf, level: :wt1a)))
        .to include("ua-5")

      figure_r = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1r,
                                              element: :Figure,
                                              display_title: false),
      )
      expect(validate(figure_r, profile: :wtpdf, level: :wt1r).valid)
        .to be(true)

      no_title_a = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a,
                                              display_title: false),
      )
      expect(kinds(validate(no_title_a, profile: :wtpdf, level: :wt1a)))
        .to include("ua2-vp-1")
      no_title_r = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1r,
                                              display_title: false),
      )
      expect(validate(no_title_r, profile: :wtpdf, level: :wt1r).valid)
        .to be(true)
    end

    it "relaxes the math-under-Formula rule for wt1r" do
      maths_a = PdfConformanceFixtures.wtpdf_document(level: :wt1a)
      add_math(maths_a)
      expect(kinds(validate(PdfConformanceFixtures.bytes(maths_a),
                            profile: :wtpdf, level: :wt1a)))
        .to include("ua2-math-1")

      maths_r = PdfConformanceFixtures.wtpdf_document(level: :wt1r,
                                                      display_title: false)
      add_math(maths_r)
      expect(validate(PdfConformanceFixtures.bytes(maths_r),
                      profile: :wtpdf, level: :wt1r).valid)
        .to be(true)
    end

    it "requires PDF 2.0 and the WTPDF structure" do
      pdf17 = PdfConformanceFixtures.bytes(
        PdfConformanceFixtures.wtpdf_document(level: :wt1a, version: "1.7"),
      )
      expect(kinds(validate(pdf17, profile: :wtpdf, level: :wt1a)))
        .to include("ua2-1")

      doc = PdfConformanceFixtures.wtpdf_document(level: :wt1a)
      doc.add({ Type: :Font, Subtype: :TrueType, BaseFont: :F1 },
              type: Eikogram::Pdf::Model::Cos::Dictionary)
      expect(kinds(validate(PdfConformanceFixtures.bytes(doc),
                            profile: :wtpdf, level: :wt1a)))
        .to include("ua2-common-17")
    end
  end

  describe "level dispatch, citations and CLI adapter" do
    let(:minimal) do
      PdfConformanceFixtures.bytes(PdfConformanceFixtures.minimal_document)
    end

    it "dispatches every new level to its profile id" do
      [
        [[:pdf_a, :a2u], "pdf-a-2u"],
        [[:pdf_a, :a3u], "pdf-a-3u"],
        [[:pdf_a, :a4e], "pdf-a-4e"],
        [[:pdf_a, :a4f], "pdf-a-4f"],
        [[:pdf_ua, :ua2], "pdf-ua-2"],
        [[:wtpdf, :wt1a], "wtpdf-1-0-accessibility"],
        [[:wtpdf, :wt1r], "wtpdf-1-0-reuse"],
      ].each do |(profile, level), expected_id|
        report = validate(minimal, profile: profile, level: level)
        expect(report.profile.id).to eq(expected_id)
      end
    end

    it "keeps the default levels" do
      expect(validate(minimal, profile: :pdf_a).profile.id).to eq("pdf-a-2")
      expect(validate(minimal, profile: :pdf_ua).profile.id).to eq("pdf-ua-1")
      expect(validate(minimal, profile: :wtpdf).profile.id)
        .to eq("wtpdf-1-0-accessibility")
    end

    it "rejects unknown levels consistently and levels on levelless profiles" do
      %i[pdf_a pdf_x pdf_ua pdf_vt pades wtpdf].each do |profile|
        expect { validate(minimal, profile: profile, level: :bogus) }
          .to raise_error(ArgumentError, /unknown level/)
      end
      expect { validate(minimal, profile: :ltv, level: :bogus) }
        .to raise_error(ArgumentError, /takes no level/)
    end

    it "cites the standard of each new profile family" do
      lens = Eikogram::Pdf::Conform::LensCitations
      expect(lens.profile("PDF/A-2u").first.uri)
        .to eq("https://www.iso.org/obp/ui/#iso:std:iso:19005")
      expect(lens.profile("PDF/A-4f").first.uri)
        .to eq("https://www.iso.org/obp/ui/#iso:std:iso:19005")
      expect(lens.profile("PDF/UA-2").first.uri)
        .to eq("https://www.iso.org/obp/ui/#iso:std:iso:14289")
      expect(lens.profile("WTPDF 1.0 Accessibility").first.uri)
        .to eq("https://pdfa.org/resource/wtpdf-1-0/")
      expect(lens.profile("WTPDF 1.0 Accessibility").first.label)
        .to eq("WTPDF 1.0: Well-Tagged PDF")
    end

    it "reports the same result through Conform.validate, check and validate_file" do
      with_temp_pdf(
        PdfConformanceFixtures.bytes(
          PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U"),
        )
      ) do |path|
        from_file = Eikogram::Pdf.validate_file(path, profile: :pdf_a,
                                                      level: :a2u)
        from_conform = Eikogram::Pdf::Conform.validate_file(path,
                                                            profile: :pdf_a,
                                                            level: :a2u)
        checked = Eikogram::Pdf::Conform.check(Pathname.new(path),
                                               profile: :pdf_a, level: :a2u)

        expect(from_conform.to_h).to eq(from_file.to_h)
        expect(from_file.valid).to be(true)
        expect(checked).to be_passed
      end
    end

    it "runs a new level through the CLI lint adapter" do
      exe = File.expand_path("../../../../exe/eikogram-pdf", __dir__)
      with_temp_pdf(
        PdfConformanceFixtures.bytes(
          PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U"),
        )
      ) do |path|
        out, err, status = Open3.capture3(
          "bundle", "exec", "ruby", exe, "lint", path,
          "--profile", "a2u", "--format", "json"
        )
        report = JSON.parse(out)

        expect(status.exitstatus).to eq(0), err
        expect(report).to include("valid" => true)
        expect(report.dig("profile", "id")).to eq("a2u (PDF/A-2u)")
      end
    end
  end

  def with_temp_pdf(bytes)
    Dir.mktmpdir("eikogram-conformance") do |dir|
      path = File.join(dir, "fixture.pdf")
      File.binwrite(path, bytes)
      yield path
    end
  end
end
