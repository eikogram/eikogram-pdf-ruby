# frozen_string_literal: true

module Eikogram
  module Pdf
    class Fidelity
      # Type 3 character codes select drawing streams. Walk only the shown
      # procedures, in text order and with the font's own resources.
      module Type3Glyphs
        private

        def show_type3_glyphs(font, state, items)
          procedures = dictionary(font[:CharProcs])
          return unless procedures

          names = @glyph_encodings[font] ||= glyph_encoding(font, procedures)
          matrix = form_matrix(font[:FontMatrix])
          scale = state.horizontal_scaling / 100.0
          size = state.font_size
          transform = Model::Matrix.new(size * scale, 0, 0, size, 0, state.rise) * matrix
          cursor = state.text_matrix
          items.each do |item|
            case item
            when Numeric
              cursor *= Model::Matrix.translate(-item * size * scale / 1000, 0)
            when String
              item.each_byte do |code|
                draw_type3_glyph(font, procedures, names[code], cursor * transform)
                spacing = state.char_spacing + (code == 32 ? state.word_spacing : 0)
                advance = (glyph_width_for(font, code) * matrix.a * size) + spacing
                cursor *= Model::Matrix.translate(advance * scale, 0)
              end
            end
          end
          update_text_state(text_matrix: cursor)
        end

        def draw_type3_glyph(font, procedures, name, matrix)
          name = :".notdef" unless procedures.key?(name)
          procedure = resolve(procedures[name])
          return unless procedure.is_a?(Model::Cos::Stream)

          fields = { Resources: font[:Resources] || procedure.value[:Resources], Matrix: matrix.to_a }
          path = [graphics_state.text_state.font_name, name].compact
          in_resource(*path) { paint_form(name, procedure, fields) }
        end

        def glyph_width_for(font, code)
          widths = plain(font[:Widths])
          first = plain(font[:FirstChar])
          return 0 unless widths.is_a?(Array) && first.is_a?(Integer) && code >= first

          width = plain(widths[code - first])
          width.is_a?(Numeric) ? width : 0
        end

        # Each integer in /Differences starts a new consecutive run of
        # character codes. Overrides take precedence over the base encoding.
        def glyph_encoding(font, procedures)
          encoding = plain(font[:Encoding])
          base = encoding.is_a?(Hash) ? plain(encoding[:BaseEncoding]) : encoding
          names = base_glyph_names(base, procedures)
          differences = plain(encoding[:Differences]) if encoding.is_a?(Hash)
          return names unless differences.is_a?(Array)

          code = nil
          differences.each do |item|
            value = plain(item)
            if value.is_a?(Integer)
              code = value
            elsif value.is_a?(Symbol) && code
              names[code] = value if code.between?(0, 255)
              code += 1
            end
          end
          names
        end

        def base_glyph_names(base, procedures)
          if base.nil? || base == :StandardEncoding
            return Font::Encoding::StandardEncoding::GLYPH_NAMES.transform_values(&:to_sym)
          end
          return {} unless base.is_a?(Symbol)

          table = Font::Encoding.table_for(base)
          return {} unless table

          by_unicode = {}
          procedures.each_key do |name|
            glyph = Font::GlyphList[name.to_s]
            by_unicode[glyph.ord] = name if glyph&.length == 1
          end
          table.each_with_index.with_object({}) do |(point, code), names|
            names[code] = by_unicode[point] if by_unicode.key?(point)
          end
        end
      end
    end
  end
end
