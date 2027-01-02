# frozen_string_literal: true

require "spec_helper"
require "base64"
require "stringio"
require "open3"
require "tmpdir"
require "fileutils"
require "json"
require "yaml"

RSpec.describe "eikogram-pdf CLI" do
  let(:eikogram_pdf_exe) { File.expand_path("../../../exe/eikogram-pdf", __dir__) }
  let(:tmpdir) { Dir.mktmpdir("eikogram-pdf-cli-") }

  after { FileUtils.remove_entry(tmpdir) }

  def make_pdf(text: "Hello, CLI!", path:, password: nil)
    doc = Eikogram::Pdf::Document.new
    doc.metadata.title = "Test PDF"
    doc.metadata.author = "RSpec"
    font = doc.fonts.add("Helvetica")
    doc.pages.add.canvas.text(text, at: [72, 720], font: font, size: 24)
    doc.encrypt!(user_password: password) if password
    doc.write(path)
  end

  def run_cli(*args)
    stdout, status = Open3.capture2("bundle", "exec", "ruby", eikogram_pdf_exe, *args)
    [stdout, status]
  end

  it "prints version" do
    out, status = run_cli("version")
    expect(status.success?).to be(true)
    expect(out).to match(/\Aeikogram-pdf \d+\.\d+\.\d+/)
  end

  describe "decrypt" do
    let(:input) { File.join(tmpdir, "protected.pdf") }
    let(:output) { File.join(tmpdir, "plain.pdf") }

    before { make_pdf(path: input, password: "reader") }

    it "writes a readable plaintext title and page with the supplied password" do
      _, status = run_cli("decrypt", input, output, "--password", "reader")

      expect(status).to be_success
      Eikogram::Pdf.open(output) do |document|
        expect(document.encryption).not_to be_encrypted
        expect(document.metadata[:Title]).to eq("Test PDF")
        expect(document.pages.first.decoded_content).to include("Hello, CLI!")
      end
    end

    it "rejects a wrong password without creating the output file" do
      _, err, status = Open3.capture3(
        "bundle", "exec", "ruby", eikogram_pdf_exe, "decrypt", input, output, "--password", "wrong"
      )

      expect(status).not_to be_success
      expect(err).to include("password does not verify")
      expect(File.exist?(output)).to be(false)
    end
  end

  describe "re-encryption" do
    let(:input) { File.join(tmpdir, "protected.pdf") }
    let(:output) { File.join(tmpdir, "replacement.pdf") }

    it "declares AESV3 for both strings and streams in AES-256 output" do
      make_pdf(path: input)
      _, status = run_cli("encrypt", input, output, "--password", "reader", "--bits", "256")
      expect(status).to be_success

      Eikogram::Pdf.open(output, config: { "encryption.password" => "reader" }) do |document|
        dict = document.resolve(document.trailer[:Encrypt]).value
        expect(dict).to include(StmF: :StdCF, StrF: :StdCF)
        expect(dict.dig(:CF, :StdCF)).to include(CFM: :AESV3, Length: 32)
      end
    end

    def expect_reencrypted(password, bits)
      Eikogram::Pdf.open(output, config: { "encryption.password" => password }) do |document|
        expect(document.resolve(document.trailer[:Encrypt])[:Length]).to eq(bits)
        expect(document.metadata[:Title]).to eq("Test PDF")
        expect(document.pages.first.decoded_content).to include("Hello, CLI!")
      end
    end

    it "uses the output password when it also opens the source" do
      make_pdf(path: input, password: "reader")
      _, status = run_cli("encrypt", input, output, "--password", "reader", "--bits", "40")

      expect(status).to be_success
      expect_reencrypted("reader", 40)
    end

    it "accepts a separate source password when changing the password and cipher" do
      make_pdf(path: input, password: "original")
      _, status = run_cli("encrypt", input, output, "--source-password", "original",
                          "--password", "replacement", "--bits", "256")

      expect(status).to be_success
      expect_reencrypted("replacement", 256)
      old = Eikogram::Pdf.open(output, config: { "encryption.password" => "original" })
      expect { old.metadata[:Title] }.to raise_error(Eikogram::Pdf::EncryptionError, /password/)
    end

    it "still accepts a source with an empty user password" do
      make_pdf(path: input, password: "")
      _, status = run_cli("encrypt", input, output, "--password", "replacement")

      expect(status).to be_success
      expect_reencrypted("replacement", 128)
    end

    it "rejects an explicit wrong source password even when the output password matches" do
      make_pdf(path: input, password: "reader")
      _, err, status = Open3.capture3(
        "bundle", "exec", "ruby", eikogram_pdf_exe, "encrypt", input, output,
        "--source-password", "wrong", "--password", "reader"
      )

      expect(status).not_to be_success
      expect(err).to include("password does not verify")
      expect(File.exist?(output)).to be(false)
    end
  end

  it "refuses to re-encrypt a legacy file before creating an output file" do
    input = File.join(tmpdir, "legacy.pdf")
    output = File.join(tmpdir, "encrypted.pdf")
    File.binwrite(input, Base64.decode64(read_fixture("pdfs", "encryption", "legacy-cli-40.pdf.b64")))

    _, err, status = Open3.capture3(
      "bundle", "exec", "ruby", eikogram_pdf_exe, "encrypt", input, output, "--bits", "40", "--password", "replacement"
    )

    expect(status).not_to be_success
    expect(err).to include("unsupported legacy eikogram-pdf encryption")
    expect(File.exist?(output)).to be(false)
  end

  it "reads the title of a newly encrypted 40-bit CLI file without a legacy warning" do
    input = File.join(tmpdir, "input.pdf")
    output = File.join(tmpdir, "encrypted.pdf")
    make_pdf(path: input)
    _, status = run_cli("encrypt", input, output, "--bits", "40", "--password", "reader")
    expect(status).to be_success

    Eikogram::Pdf.open(output, config: { "encryption.password" => "reader" }) do |document|
      expect(document.metadata[:Title]).to eq("Test PDF")
    end
  end

  it "info prints metadata and page count" do
    path = File.join(tmpdir, "a.pdf")
    make_pdf(path: path)
    out, status = run_cli("info", path)
    expect(status.success?).to be(true)
    expect(out).to include("Pages: 1")
    expect(out).to include("Title: Test PDF")
    expect(out).to include("Author: RSpec")
  end

  describe "lint" do
    let(:path) { File.join(tmpdir, "lint.pdf") }

    it "explains shared PDF/A rules in --help" do
      out, status = run_cli("lint", "--help")

      expect(status.exitstatus).to eq(0)
      expect(out).to include("a1a/a2a/a3a use the same rules as their b levels")
    end

    def break_xref(path)
      make_pdf(path: path)
      File.binwrite(path, File.binread(path).sub("\nxref\n", "\nxrof\n"))
    end

    {
      "json" => ->(output) { JSON.parse(output) },
      "yaml" => ->(output) { YAML.safe_load(output) },
    }.each do |format, parse|
      it "reports a valid PDF as #{format} and exits 0" do
        make_pdf(path: path)
        out, status = run_cli("lint", path, "--format", format)

        expect(status.exitstatus).to eq(0)
        expect(parse.call(out)).to include("valid" => true, "diagnostics" => [])
      end

      it "reports a broken PDF as #{format} and exits 1" do
        break_xref(path)
        out, status = run_cli("lint", path, "--format", format, "--profile", "A2A")
        report = parse.call(out)

        expect(status.exitstatus).to eq(1)
        expect(report).to include("valid" => false, "profile" => include("id" => "A2A (PDF/A-2)"))
        expect(report.fetch("diagnostics")).to include(include("severity" => "error", "kind" => "pdf.parse"))
      end
    end

    it "reports a valid PDF in human format by default and exits 0" do
      make_pdf(path: path)
      out, status = run_cli("lint", path)

      expect(status.exitstatus).to eq(0)
      expect(out).to match(/^VALID:/)
    end

    it "accepts a page that inherits /MediaBox from /Pages" do
      doc = Eikogram::Pdf::Document.new
      page = doc.pages.add
      page.value.delete(:MediaBox)
      doc.pages.pages_root.value[:MediaBox] = [0, 0, 100, 100]
      doc.write(path)

      out, status = run_cli("lint", path)

      expect(status.exitstatus).to eq(0)
      expect(out).to match(/^VALID:/)
    end

    it "reports a broken PDF in human format and exits 1" do
      break_xref(path)
      out, status = run_cli("lint", path, "--format", "human", "--profile", "ua")

      expect(status.exitstatus).to eq(1)
      expect(out).to include("profile ua (PDF/UA-1)", "pdf.parse")
      expect(out).to match(/^INVALID:/)
    end

    it "runs the selected conformance rules on a structurally valid PDF" do
      # The writer can add XMP automatically to a titled document.
      doc = Eikogram::Pdf::Document.new
      doc.pages.add
      doc.write(path)
      out, status = run_cli("lint", path, "--profile", "a2b", "--format", "json")

      expect(status.exitstatus).to eq(1)
      expect(JSON.parse(out).fetch("diagnostics")).to include(include("kind" => "6.1-2"))
    end

    it "rejects an unknown profile and lists the supported keys" do
      out, err, status = Open3.capture3(
        "bundle", "exec", "ruby", eikogram_pdf_exe, "lint", path, "--profile", "PDF/A-2b"
      )

      expect(status.exitstatus).to eq(1)
      expect(out).to be_empty
      expect(err).to include('Unknown profile "PDF/A-2b"')
      expect(err.split("Valid keys: ").last.strip.split(", ")).to contain_exactly(
        "a1a", "a1b", "a2a", "a2b", "a2u", "a3a", "a3b", "a3u",
        "a4", "a4e", "a4f", "x1a", "x3", "x4", "x6", "vt1", "vt2",
        "ua", "ua1", "ua2", "wt1a", "wt1r"
      )
    end
  end

  it "extract-text prints per-page text" do
    path = File.join(tmpdir, "a.pdf")
    make_pdf(text: "Hello, CLI!", path: path)
    out, status = run_cli("extract-text", path)
    expect(status.success?).to be(true)
    expect(out).to include("Hello, CLI!")
  end

  it "merge concatenates two PDFs" do
    a = File.join(tmpdir, "a.pdf")
    b = File.join(tmpdir, "b.pdf")
    out = File.join(tmpdir, "merged.pdf")
    make_pdf(text: "from A", path: a)
    make_pdf(text: "from B", path: b)

    _, status = run_cli("merge", out, a, b)
    expect(status.success?).to be(true)

    merged = Eikogram::Pdf::Document.open(out)
    expect(merged.pages.count).to eq(2)
  end

  it "fonts lists embedded and referenced fonts of a parsed document" do
    path = File.join(tmpdir, "fonts.pdf")
    name = "CliFontTest".encode(Encoding::UTF_16BE).b
    name_table = [0, 1, 18].pack("n3") +
      [3, 1, 0x409, 6, name.bytesize, 0].pack("n6") + name
    bytes = Eikogram::Pdf::Font::Sfnt.rebuild("\x00\x01\x00\x00".b, [["name", name_table]])
    doc = Eikogram::Pdf::Document.new
    doc.pages.add
    doc.fonts.add("Helvetica")
    doc.fonts.add(StringIO.new(bytes))
    doc.write(path)

    out, status = run_cli("fonts", path)
    rows = out.lines.map { |line| line.strip.split("\t") }

    expect(status.success?).to be(true)
    expect(rows.find { |row| row[0] == "Helvetica" }).to eq(
      ["Helvetica", "Type1", "referenced", "-", "pages 1"]
    )
    embedded = rows.find { |row| row[0].end_with?("+CliFontTest") }
    expect(embedded).to match([/\A[A-Z]{6}\+CliFontTest\z/, "TrueType", "embedded", "truetype", "pages 1"])
  end

  it "diff lists colour space changes" do
    paths = { "l.pdf" => :DeviceGray, "r.pdf" => :DeviceRGB }.map do |name, space|
      path = File.join(tmpdir, name)
      doc = Eikogram::Pdf::Document.new
      doc.pages.add[:Resources] = { ColorSpace: { Cs0: space } }
      doc.write(path)
      path
    end

    out, status = run_cli("diff", *paths)

    expect(status.success?).to be(false)
    expect(out).to include("color_space_changes=1", "Colour spaces changed: Cs0")
  end

  it "resources lists colour spaces and XObjects of a parsed document" do
    path = File.join(tmpdir, "resources.pdf")
    doc = Eikogram::Pdf::Document.new
    photo = doc.add({ Type: :XObject, Subtype: :Image, Width: 4, Height: 2,
                      ColorSpace: :DeviceRGB, BitsPerComponent: 8 },
                    type: Eikogram::Pdf::Model::Cos::Stream)
    photo.stream = "x" * 24
    doc.pages.add[:Resources] = { ColorSpace: { CS0: :DeviceRGB }, XObject: { Im1: photo.ref } }
    doc.write(path)

    out, status = run_cli("resources", path)
    rows = out.lines.map { |line| line.strip.split("\t") }

    expect(status.success?).to be(true)
    expect(rows).to include(["CS0", "DeviceRGB", "3 components", "pages 1"])
    expect(rows).to include([/\Aobj \d+\z/, "Image", "4x2", "pages 1"])
  end

  it "images lists nothing for a text-only doc" do
    path = File.join(tmpdir, "a.pdf")
    make_pdf(path: path)
    out, status = run_cli("images", path)
    expect(status.success?).to be(true)
    expect(out.strip).to eq("")
  end
end
