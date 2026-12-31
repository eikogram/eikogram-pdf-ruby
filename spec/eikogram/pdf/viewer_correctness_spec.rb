# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require_relative "../../support/qpdf_check"
require_relative "../../support/render_fixtures"

RSpec.describe "PDF viewer correctness" do
  include SyntheticFonts

  let(:document) { Eikogram::Pdf::Document.new }
  let(:page) { document.pages.add(width: 64, height: 48) }

  def reopen(doc)
    output = StringIO.new
    doc.write(io: output)
    Eikogram::Pdf.parse(output.string)
  end

  def stamp(doc)
    form = doc.create_form_xobject(name: "Stamp", bbox: [0, 0, 12, 8])
    form.canvas.rectangle(0, 0, 12, 8).fill
    form.finalize!
    form
  end

  def capture_tool(tool, *args)
    override = ENV.fetch("#{tool.upcase}_BIN", nil)
    Open3.capture2e(override || tool, *args)
  rescue Errno::ENOENT
    raise if ENV["CI"] || override

    local = File.expand_path("../../../tmp/scratch/bin/#{tool}", __dir__)
    return Open3.capture2e(local, *args) if File.executable?(local)
    raise unless tool == "qpdf"

    QpdfCheck.wasm(*args)
  end

  def run_tool(tool, *args)
    output, status = capture_tool(tool, *args)
    expect(status).to be_success, "#{tool} exited with #{status.exitstatus}\n#{output}"
    output
  rescue Errno::ENOENT
    raise "Cannot find #{tool}. Install qpdf and MuPDF (see README.adoc, Running the specs) " \
          "or set #{tool.upcase}_BIN to the executable path."
  end

  it "accepts a valid single-page PDF with qpdf --check" do
    Dir.mktmpdir do |dir|
      pdf = File.join(dir, "page.pdf")
      document.pages.add
      document.write(pdf)
      output = run_tool("qpdf", "--check", pdf)
      expect(output).to match(%r{checking (?:.*[/\\])?page\.pdf})
    end
  end

  it "reports a missing startxref in a damaged PDF with qpdf --check" do
    Dir.mktmpdir do |dir|
      pdf = File.join(dir, "broken.pdf")
      # A header alone makes some qpdf versions seek to offset -1.
      # Truncate after the catalog so the reader reaches the startxref check.
      File.binwrite(pdf, "%PDF-1.7\n1 0 obj\n<< /Type /Catalog >>\nendobj\n")
      output, status = capture_tool("qpdf", "--check", pdf)
      expect(status.exitstatus).to eq(2)
      expect(output).to include("can't find startxref")
    end
  end

  # MuPDF's -s 5 hashes the rendered RGB samples before PNG compression.
  # At 72 dpi each point is one pixel. Integer edges, no antialiasing and
  # no ICC transforms keep the expected pixels independent of the host.
  def expect_rendering(doc, checksum)
    Dir.mktmpdir do |dir|
      pdf = File.join(dir, "page.pdf")
      png = File.join(dir, "page.png")
      doc.write(pdf)
      run_tool("qpdf", "--check", pdf)
      report = run_tool("mutool", "draw", "-N", "-A", "0", "-r", "72",
                        "-c", "rgb", "-s", "5", "-o", png, pdf)
      expect(report).not_to match(/\b(?:warning|error|repair(?:ing|ed)?)\b/i)
      expect(report.scan(/\b[0-9a-f]{32}\b/)).to eq([checksum])
      expect(File.binread(png, 24)).to eq("\x89PNG\r\n\x1a\n".b + [13, "IHDR", 64, 48].pack("Na4NN"))
      yield pdf if block_given?
    end
  end

  # Path-only pages still need /Resources. No font or XObject registration
  # creates the dictionary for these fixtures.
  it "renders a raw content stream through the classic writer" do
    document.resolve(page.value[:Contents]).stream = "4 6 16 10 re f\n"
    expect_rendering(document, "439058e504ae43bf0f8c2b24f526ef14")
  end

  it "renders the same pixels with packed objects and an xref stream" do
    document.version = "1.5"
    document.config["writer.use_xref_stream"] = true
    document.config["writer.pack_object_streams"] = true
    document.resolve(page.value[:Contents]).stream = "4 6 16 10 re f\n"
    expect_rendering(document, "439058e504ae43bf0f8c2b24f526ef14")
  end

  it "paints overlapping red and blue Canvas paths in order" do
    RenderFixtures.paths(page.canvas)
    expect_rendering(document, "a85b97089f444024a6c4df8df6e0808f")
  end

  it "renders the embedded subset's H with two 4 by 28 stems and a 12 by 4 crossbar" do
    RenderFixtures.text(page)
    expect_rendering(document, "1037b28dcde35f6dc8aa2b2daf6c1897") do |pdf|
      streams = Eikogram::Pdf.parse(File.binread(pdf)).each_indirect_of(Eikogram::Pdf::Model::Cos::Stream)
      subset = streams.find { |stream| stream.value[:Length1] }
      expect(Eikogram::Pdf::Font::TrueType::File.new(subset.decoded_stream).num_glyphs).to eq(2)
    end
  end

  it "renders a Canvas font registered after reopening an empty page" do
    document.pages.add(width: 64, height: 48)
    reopened = reopen(document)
    font = reopened.fonts.add(StringIO.new(outlined_ttf_bytes))
    reopened.pages.first.canvas.text("H", at: [8, 8], font: font, size: 40)

    expect_rendering(reopened, "1037b28dcde35f6dc8aa2b2daf6c1897")
  end

  it "renders a new font in raw Contents on a reopened page, then adds a stamp" do
    document.pages.add(width: 64, height: 48)
    reopened = reopen(document)
    font = reopened.fonts.add(StringIO.new(outlined_ttf_bytes))
    target = reopened.pages.first
    reopened.resolve(target.value[:Contents]).stream = "BT /#{font} 40 Tf 8 8 Td (H) Tj ET\n"
    expect_rendering(reopened, "1037b28dcde35f6dc8aa2b2daf6c1897")

    reopened.stamps.stamp_page(target, stamp(reopened).stream, at: [40, 8])
    expect_rendering(reopened, "b804cfc208c5773cd5f394f2dbedb8bf")
  end

  it "keeps the H visible when a Form XObject is added after the first write" do
    font = document.fonts.add(StringIO.new(outlined_ttf_bytes))
    page.canvas.text("H", at: [8, 8], font: font, size: 40)
    document.write(io: StringIO.new)

    form = stamp(document)
    form.register_on_page(page)
    page.canvas.draw_form_xobject(form.name, at: [40, 8])
    expect_rendering(document, "b804cfc208c5773cd5f394f2dbedb8bf")
  end

  it "renders a stamp after a reopened compressed stream without changing its bytes" do
    font = document.fonts.add(StringIO.new(outlined_ttf_bytes))
    page.canvas.text("H", at: [8, 8], font: font, size: 40)
    document.config["writer.compress_streams"] = true
    document.config["writer.compress_min_size"] = 1
    reopened = reopen(document)
    target = reopened.pages.first
    original = reopened.resolve(target.value[:Contents])
    expect(original.value[:Filter]).to eq(:FlateDecode)
    bytes = original.stream.dup

    reopened.stamps.stamp_page(target, stamp(reopened).stream, at: [40, 8])
    expect_rendering(reopened, "b804cfc208c5773cd5f394f2dbedb8bf") do |pdf|
      result = Eikogram::Pdf.parse(File.binread(pdf))
      expect(result.pages.first.value[:Contents].first).to eq(original.ref)
      expect(result.resolve(original.ref).stream).to eq(bytes)
    end
  end

  it "renders a stamp after every stream in a reopened Contents array" do
    font = document.fonts.add(StringIO.new(outlined_ttf_bytes))
    first = document.resolve(page.value[:Contents])
    first.stream = "BT /#{font} 40 Tf\n"
    last = document.add({}, type: Eikogram::Pdf::Model::Cos::Stream)
    last.stream = "8 8 Td (H) Tj ET"
    page[:Contents] = [first.ref, last.ref]
    reopened = reopen(document)

    reopened.stamps.stamp_everywhere(stamp(reopened).stream, at: [40, 8])
    expect_rendering(reopened, "b804cfc208c5773cd5f394f2dbedb8bf") do |pdf|
      result = Eikogram::Pdf.parse(File.binread(pdf))
      expect(result.pages.first.value[:Contents].first(2)).to eq([first.ref, last.ref])
      expect(result.resolve(first.ref).stream).to eq(first.stream)
      expect(result.resolve(last.ref).stream).to eq(last.stream)
    end
  end

  it "clips a reusable Form XObject to its bounds at two scales" do
    form = document.create_form_xobject(name: "Stamp", bbox: [0, 0, 12, 8])
    form.canvas.rectangle(0, 0, 16, 8).fill
    form.finalize!
    form.register_on_page(page)
    page.canvas.draw_form_xobject(form.name, at: [6, 8])
    page.canvas.draw_form_xobject(form.name, matrix: [2, 0, 0, 2, 32, 24])
    expect_rendering(document, "ee5d84a92cc693fcaf64c4ac11fc369b")
  end

  it "projects a 20 by 12 rectangle six pixels from the left and eight from the top" do
    projection = Eikogram::Pdf::Projection::Base.new(bbox: [-4, 6, 28, 30], scale: 2)
    projection.canvas.rectangle(-1, 10, 10, 6).fill
    expect_rendering(projection.document, "678214b919ad992e2b23351fefc79e48")
  end
end
