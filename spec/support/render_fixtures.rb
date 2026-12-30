# frozen_string_literal: true

require "eikogram/pdf"
require "chunky_png"
require_relative "synthetic_fonts"

# Single-page documents built afresh so the check always exercises the writer.
module RenderFixtures
  extend SyntheticFonts

  module_function

  def documents
    {
      paths: drawing { |page| paths(page.canvas) },
      text: drawing { |page| text(page) },
      image: drawing { |page| image(page.canvas) },
      transparency: drawing { |page| transparency(page) },
      cgm: Pdfrb::Projection::Cgm.new(Eikogram::Cgm.parse(source("cgm/sample.cgm"))).document,
      emf: Pdfrb::Projection::Emf.new(Eikogram::Emf.parse(source("emf/test-023.emf"))).document,
      ps: postscript("outline.ps"),
      eps: postscript("label.eps"),
    }
  end

  def source(path)
    File.binread(File.expand_path("../fixtures/projection/#{path}", __dir__))
  end

  def postscript(name)
    Pdfrb::Projection::PostScript.new(Eikogram::Postscript.parse(source("ps/#{name}"))).document
  end

  def drawing
    doc = Eikogram::Pdf::Document.new
    yield doc.pages.add(width: 64, height: 48)
    doc
  end

  def paths(canvas)
    canvas.fill_color([:rgb, 1, 0, 0]).rectangle(8, 8, 32, 24).fill
    canvas.fill_color([:rgb, 0, 0, 1]).rectangle(24, 16, 32, 24).fill
  end

  def text(page)
    font = page.document.fonts.add(StringIO.new(outlined_ttf_bytes))
    page.canvas.text("H", at: [8, 8], font: font, size: 40)
  end

  def image(canvas)
    png = ChunkyPNG::Image.from_file(File.expand_path("../fixtures/images/test.png", __dir__))
    canvas.concat(32, 0, 0, 32, 16, 8) do
      canvas.inline_image(dict: { W: png.width, H: png.height, CS: :RGB, BPC: 8 }, data: png.to_rgb_stream)
    end
  end

  def transparency(page)
    form = page.document.create_form_xobject(bbox: [0, 0, 64, 48])
    form.stream[:Group] = { S: :Transparency, CS: :DeviceRGB, I: true, K: true }
    # Knockout makes the overlap the same blue as the rest of the top rectangle.
    form.canvas.with_transparency(opacity: 0.5) { |canvas| paths(canvas) }
    form.finalize!
    form.register_on_page(page)
    page.canvas.draw_form_xobject(form.name)
  end
end
