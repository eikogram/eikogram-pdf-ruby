# frozen_string_literal: true

require "eikogram/emf/text/ansi"

module Eikogram
  module Pdf
    module Projection
      class Emf
        # Standard PDF fonts keep output independent of local font discovery.
        module Text
          private

          def font_for(font)
            font = font.log_font unless font.is_a?(Eikogram::Emf::Emr::Binary::LogFont)
            size = font.height.to_i.abs
            DeviceContext::Font.new(standard_font_name(font), size.zero? ? 12 : size, font.char_set.to_i)
          end

          def standard_font_name(font)
            # Keep the selection even when no standard font can reproduce
            # the run. Both ExtTextOut variants then warn at the drawing record.
            return if font.char_set == Eikogram::Emf::Text::Ansi::SYMBOL_CHARSET
            return unless font.escapement.zero? && font.orientation.zero?

            # Report lossy font substitutions once at CreateFontIndirectW.
            face = font.facename.to_binary_s.encode("UTF-8", "UTF-16LE", invalid: :replace).partition("\0").first
            unsupported unless supported_font?(font, face)
            style = +""
            style << "Bold" if font.weight >= 700
            style << "Oblique" unless font.italic.zero?
            style.empty? ? "Helvetica" : "Helvetica-#{style}"
          end

          def supported_font?(font, face)
            (face.empty? || face.casecmp?("Arial") || face.casecmp?("Helvetica")) &&
              font.width.zero? && font.underline.zero? && font.strike_out.zero? &&
              font.out_precision.zero? && font.clip_precision.zero? && font.quality.zero? && font.pitch_and_family.zero?
          end

          def decode_text(wire)
            return "" if wire.n_chars.zero?
            return unless @dc.font.name
            return wire.text unless wire.is_a?(Records::ExtTextOutA)

            bytes = wire.string_bytes
            return unless bytes

            result = Eikogram::Emf::Text::Ansi.decode(bytes, @dc.font.charset)
            # An unknown charset would silently fall back to Windows-1252.
            result.string if result.diagnostics.empty?
          end

          def draw_text(wire)
            # A path bracket collects glyph outlines, which Canvas text cannot supply.
            return unsupported if @building

            options = wire.f_options.to_i
            # ETO_GLYPH_INDEX needs the original font's glyph mapping.
            return unsupported if options.anybits?(0x10 | 0x2000)

            # The reader exposes signed logical distances as unsigned DWORDs.
            dx = wire.dx&.map { |n| n >= 0x80000000 ? n - 0x100000000 : n }
            text = decode_text(wire)
            unless text&.each_codepoint&.all? { |cp| Pdf::Font::Encoding::WinAnsiEncoding.encodable?(cp) }
              # TA_UPDATECP still consumes the explicit advance of a skipped run.
              update_text_position(dx.sum) if dx
              return unsupported
            end

            drawing(@dc.transform) do
              text_rectangle(wire.rcl, options) if options.nobits?(0x100) && options.anybits?(6)
              show_text(text, wire.ptl_reference, dx) unless text.empty?
            end
          end

          def text_rectangle(rect, options)
            box = [rect.left.to_i, rect.top.to_i, rect.right - rect.left, rect.bottom - rect.top]
            canvas.fill_color(@dc.background).rectangle(*box).fill if options.anybits?(2)
            canvas.rectangle(*box).clip if options.anybits?(4)
          end

          def show_text(text, reference, dx)
            resource = document.fonts.add(@dc.font.name)
            size = @dc.font.size
            advance = dx&.sum || document.fonts.measure_text(text, font: resource, size: size)
            metrics = document.fonts.metrics_for(resource) || {}
            ascent = metrics.fetch(:ascent, 800) * size / 1000.0
            descent = metrics.fetch(:descent, -200) * size / 1000.0
            x, y = text_origin(reference, advance, ascent, descent)
            if @dc.opaque
              canvas.fill_color(@dc.background).rectangle(x, y - ascent, advance, ascent - descent).fill
            end
            # Counter the page reflection without scaling glyphs to the run width.
            canvas.concat(1, 0, 0, -1, x, y)
            canvas.fill_color(@dc.text_color)
            return canvas.text(text, at: [0, 0], font: resource, size: size) unless dx

            offset = 0
            text.each_char.with_index do |char, i|
              canvas.text(char, at: [offset, 0], font: resource, size: size)
              offset += dx[i]
            end
          end

          # TA_UPDATECP moves to the opposite edge of the run. Centered
          # text leaves the anchor unchanged, as does the vertical alignment.
          def update_text_position(advance)
            return unless @dc.align.odd?

            x, y = @dc.position
            case @dc.align & 6
            when 0 then @dc.position = [x + advance, y]
            when 2 then @dc.position = [x - advance, y]
            end
          end

          def text_origin(reference, advance, ascent, descent)
            align = @dc.align
            x, y = align.odd? ? @dc.position : [reference.x.to_i, reference.y.to_i]
            update_text_position(advance)
            case align & 6
            when 2 then x -= advance
            when 6 then x -= advance / 2.0
            end
            case align & 24
            when 0 then y += ascent
            when 8 then y += descent
            end
            [x, y]
          end
        end
      end
    end
  end
end
