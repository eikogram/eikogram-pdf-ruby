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
            # Keep unsupported fonts selectable so only the drawing record warns.
            return if font.char_set == Eikogram::Emf::Text::Ansi::SYMBOL_CHARSET
            return unless font.escapement.zero? && font.orientation.zero?

            style = +""
            style << "Bold" if font.weight >= 700
            style << "Oblique" unless font.italic.zero?
            style.empty? ? "Helvetica" : "Helvetica-#{style}".freeze
          end

          def decode_text(wire)
            return unless @dc.font.name
            return wire.text if wire.is_a?(Records::ExtTextOutW)

            bytes = wire.string_bytes
            return unless bytes

            result = Eikogram::Emf::Text::Ansi.decode(bytes, @dc.font.charset)
            result.string if result.diagnostics.empty?
          end

          # Font widths and PDF string operands both use WinAnsi byte indices.
          def win_ansi_text(wire)
            text = decode_text(wire)
            return unless text
            return unless text.each_codepoint.all? { |cp| Font::Encoding::WinAnsiEncoding.encodable?(cp) }

            Font::Encoding::WinAnsiEncoding.encode(text)
          end

          def draw_text(wire)
            # Outlines, glyph indices and paired x/y advances need more than horizontal text.
            return if @building || wire.f_options.anybits?(0x10 | 0x2000)
            return true if wire.n_chars.zero?

            # The reader exposes signed logical distances as unsigned DWORDs.
            dx = wire.dx&.map { |n| n >= 0x80000000 ? n - 0x100000000 : n }
            bytes = win_ansi_text(wire)
            unless bytes
              update_text_position(dx.sum) if dx
              return
            end

            resource = document.fonts.add(@dc.font.name)
            size = @dc.font.size
            advance = dx&.sum || document.fonts.measure_text(bytes, font: resource, size: size)
            x, y = text_origin(wire.ptl_reference, advance, resource)
            canvas.save_graphics_state do
              transform = @dc.transform
              canvas.concat(*transform.to_a) unless transform.identity?
              # Counter the page reflection so glyphs stay upright.
              canvas.concat(1, 0, 0, -1, x, y)
              canvas.fill_color(@dc.text_color)
              show_text(bytes, resource, size, dx)
            end
          end

          def show_text(bytes, resource, size, dx)
            return canvas.text(bytes, at: [0, 0], font: resource, size: size) unless dx

            offset = 0
            bytes.each_char.with_index do |char, i|
              canvas.text(char, at: [offset, 0], font: resource, size: size)
              offset += dx[i]
            end
          end

          def text_origin(reference, advance, resource)
            align = @dc.align
            x, y = align.odd? ? @dc.position : [reference.x.to_i, reference.y.to_i]
            update_text_position(advance)
            case align & 6
            when 2 then x -= advance
            when 6 then x -= advance / 2.0
            end
            metrics = document.fonts.metrics_for(resource) || {}
            case align & 24
            when 0 then y += metrics.fetch(:ascent, 800) * @dc.font.size / 1000.0
            when 8 then y += metrics.fetch(:descent, -200) * @dc.font.size / 1000.0
            end
            [x, y]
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
        end
      end
    end
  end
end
