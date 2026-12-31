# frozen_string_literal: true

require "json"
require "open3"
require_relative "conformance_fixtures"

# Runs the installed veraPDF over PDF files (one JVM invocation per
# flavour, several files per invocation) and parses the JSON report into
# File.basename => compliant verdicts.
#
# Every invocation sets JAVA_TOOL_OPTIONS=-Djava.awt.headless=true: the
# owner's machine must never spawn java without the headless flag.
module VerapdfParity
  HEADLESS_ENV = { "JAVA_TOOL_OPTIONS" => "-Djava.awt.headless=true" }.freeze

  # veraPDF flavour => [embedded-lens profile, level].
  FLAVOURS = {
    "1b" => [:pdf_a, :a1b],
    "2b" => [:pdf_a, :a2b],
    "2u" => [:pdf_a, :a2u],
    "3b" => [:pdf_a, :a3b],
    "3u" => [:pdf_a, :a3u],
    "4" => [:pdf_a, :a4],
    "4e" => [:pdf_a, :a4e],
    "4f" => [:pdf_a, :a4f],
    "ua1" => [:pdf_ua, :ua1],
    "ua2" => [:pdf_ua, :ua2],
    "wt1a" => [:wtpdf, :wt1a],
    "wt1r" => [:wtpdf, :wt1r],
  }.freeze

  module_function

  def binary
    ENV.fetch("VERAPDF_BIN", "verapdf")
  end

  def available?(bin = binary)
    _out, _err, status = Open3.capture3(HEADLESS_ENV, bin, "--version")
    status.success?
  rescue Errno::ENOENT
    false
  end

  # { "file.pdf" => true/false } for every file in +paths+ under +flavour+.
  def verdicts(flavour:, paths:, bin: binary)
    out, err, status = Open3.capture3(
      HEADLESS_ENV, bin, "--flavour", flavour.to_s, "--format", "json",
      *paths.map(&:to_s),
    )
    raise "veraPDF #{flavour} failed (#{status.exitstatus}): #{err}" unless status

    parse_verdicts(out)
  end

  def parse_verdicts(json_output)
    data = JSON.parse(json_output)
    jobs = data.dig("report", "jobs") || []
    jobs.to_h do |job|
      name = File.basename(job.dig("itemDetails", "name").to_s)
      result = Array(job["validationResult"]).first || {}
      [name, result["compliant"] == true]
    end
  end

  # The parity fixture corpus, keyed by a stable file name.
  def fixture_bytes
    {
      "minimal.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.minimal_document),
      "pdfa1b.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa1_document),
      "pdfa2b.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa_document(part: 2, conformance: "B")),
      "pdfa2u.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa_document(part: 2, conformance: "U")),
      "pdfa3u.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa_document(part: 3, conformance: "U")),
      "pdfa4.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa4_document),
      "pdfa4e.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa4_document(conformance: "E")),
      "pdfa4f.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.pdfa4_document(conformance: "F", embedded: true)),
      "ua1.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.ua1_document),
      "ua2.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.ua2_document),
      "wtpdf_accessibility.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.wtpdf_document(level: :wt1a)),
      "wtpdf_reuse.pdf" =>
        PdfConformanceFixtures.bytes(PdfConformanceFixtures.wtpdf_document(level: :wt1r, display_title: false)),
    }
  end

  # The pinned corpus fixtures (real PDFs shipped in the repository),
  # resolved to their file bytes.
  def corpus_fixture_bytes
    corpus_dir = File.expand_path("../fixtures/pdfs/corpus",
                                  __dir__)
    %w[simple.bin tagged.bin with_form.bin].to_h do |name|
      ["corpus_#{File.basename(name, '.bin')}.pdf",
       File.binread(File.join(corpus_dir, name))]
    end
  end

  def all_fixture_bytes
    corpus_fixture_bytes.merge(fixture_bytes)
  end

  # Write the fixture bytes into +dir+ and return the file paths.
  def materialise(dir, fixtures = all_fixture_bytes)
    fixtures.keys.sort.map do |name|
      path = File.join(dir, name)
      File.binwrite(path, fixtures.fetch(name))
      path
    end
  end
end
