# frozen_string_literal: true

module Eikogram
  module Pdf
    module Font
      module Encoding
        # StandardEncoding (Adobe Standard, Appendix D.4).
        # Maps byte positions to glyph names and Unicode codepoints.
        module StandardEncoding
          # The bundled Helvetica AFM uses AdobeStandardEncoding. Its
          # numbered entries give the byte assignments, including the
          # curly quotes at 0x27 and 0x60 and the non-ASCII glyphs.
          metrics = AFMParser.from_file(DataDir.resolve("afm", "Helvetica.afm"))
          GLYPH_NAMES = Ractor.make_shareable(metrics.char_metrics.each_with_object({}) do |(code, metric), names|
            names[code] = metric[:name] if code.is_a?(Integer)
          end)

          TABLE = Ractor.make_shareable(Array.new(256) do |code|
            GlyphList[GLYPH_NAMES[code]]&.ord
          end)
        end
      end
    end
  end
end
