# frozen_string_literal: true

module Eikogram
  module Pdf
    module Conformance
      # Font-dictionary helpers shared by the PDF/A Unicode levels and the
      # PDF/UA and WTPDF text rules: locating font dictionaries, deciding
      # whether a font maps character codes to Unicode, and parsing
      # /ToUnicode CMap streams.
      module FontChecks
        STANDARD_ENCODINGS = %i[
          WinAnsiEncoding MacRomanEncoding MacExpertEncoding
          StandardEncoding PDFDocEncoding
        ].freeze

        # The standard fonts whose built-in encodings map every glyph to a
        # Unicode value without a /ToUnicode CMap.
        SYMBOLIC_FONTS = %i[Symbol ZapfDingbats].freeze

        # Subtypes that are CIDFont descendants, not font dictionaries
        # themselves; their parent Type 0 font carries /ToUnicode.
        CID_FONT_SUBTYPES = %i[CIDFontType0 CIDFontType2].freeze

        module_function

        # Every font dictionary in the document (excluding CIDFont
        # descendants, which delegate /ToUnicode to their Type 0 parent).
        def fonts(document)
          result = []
          document.each_indirect_object do |obj|
            next unless obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)

            value = obj.value
            next unless value[:Type] == :Font || value[:BaseFont]
            next if CID_FONT_SUBTYPES.include?(value[:Subtype])

            result << obj
          end
          result
        end

        # Whether the font defines a mapping from character codes to
        # Unicode: a /ToUnicode CMap, a standard base encoding whose glyph
        # names map through the Adobe Glyph List, or a standard symbolic
        # font.
        def unicode_mapped?(document, font)
          value = font.value
          return true if value[:ToUnicode]

          base = value[:BaseFont]
          return true if base && SYMBOLIC_FONTS.include?(base.to_sym)

          encoding = document.resolve(value[:Encoding])
          encoding = encoding.value if encoding.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
          case encoding
          when Symbol
            STANDARD_ENCODINGS.include?(encoding)
          when ::Hash
            base_encoding = encoding[:BaseEncoding]
            return true if base_encoding && STANDARD_ENCODINGS.include?(base_encoding.to_sym)

            differences = encoding[:Differences]
            differences = differences.value if differences.respond_to?(:value)
            differences.is_a?(::Array) && !differences.empty? &&
              named_glyphs_mapped?(differences.grep(::String))
          else
            false
          end
        end

        # True when every glyph name in a /Differences array maps to a
        # Unicode value (Adobe Glyph List, uniXXXX/uXXXX, or .notdef).
        def named_glyphs_mapped?(names)
          names.all? do |name|
            Eikogram::Pdf::Font::GlyphList.unicode_for(name) ||
              name.match?(/\A(?:uni|u)[0-9A-Fa-f]+\z/) ||
              name == ".notdef"
          end
        end

        # The decoded /ToUnicode CMap stream text of a font, or nil.
        def to_unicode_text(document, font)
          ref = font.value[:ToUnicode]
          return nil unless ref

          stream = document.resolve(ref)
          return nil unless stream.respond_to?(:decoded_stream)

          stream.decoded_stream.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        rescue StandardError
          nil
        end

        # The destination Unicode values of every bfchar and bfrange entry
        # in a /ToUnicode CMap.
        def to_unicode_values(cmap)
          return [] unless cmap

          values = []
          cmap.scan(/beginbfchar(.*?)endbfchar/m) do |block|
            block[0].scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/) do |_src, dst|
              values.concat(hex_to_code_units(dst))
            end
          end
          cmap.scan(/beginbfrange(.*?)endbfrange/m) do |block|
            body = block[0]
            body.scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*\[([^\]]*)\]/) do |_lo, _hi, list|
              list.scan(/<([0-9A-Fa-f]+)>/) do |dst|
                values.concat(hex_to_code_units(dst[0]))
              end
            end
            body.gsub(/<[0-9A-Fa-f]+>\s*<[0-9A-Fa-f]+>\s*\[[^\]]*\]/m, "")
              .scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/) do |_lo, _hi, dst|
              values.concat(hex_to_code_units(dst))
            end
          end
          values
        end

        # Whether any mapping for a used character code carries an
        # invalid Unicode value (0, U+FEFF or U+FFFE).
        def invalid_used_mapping?(cmap, used)
          return false if used.empty?

          to_unicode_mappings(cmap).any? do |src, dst, hi|
            matched = if hi
                        lo = src.first
                        high = hi.first
                        used.any? { |u| u.between?(lo, high) }
                      else
                        src.any? { |code| used.include?(code) }
                      end
            matched && dst.any? { |cp| cp.zero? || cp == 0xFEFF || cp == 0xFFFE }
          end
        end

        # [source codes, destination code units] pairs of a /ToUnicode CMap.
        def to_unicode_mappings(cmap)
          return [] unless cmap

          mappings = []
          cmap.scan(/beginbfchar(.*?)endbfchar/m) do |block|
            block[0].scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/) do |src, dst|
              mappings << [hex_to_code_units(src), hex_to_code_units(dst)]
            end
          end
          cmap.scan(/beginbfrange(.*?)endbfrange/m) do |block|
            body = block[0]
            body.scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*\[([^\]]*)\]/) do |lo, _hi, list|
              base = hex_to_code_units(lo).first.to_i
              list.scan(/<([0-9A-Fa-f]+)>/).each_with_index do |dst, idx|
                mappings << [[base + idx], hex_to_code_units(dst[0])]
              end
            end
            body.gsub(/<[0-9A-Fa-f]+>\s*<[0-9A-Fa-f]+>\s*\[[^\]]*\]/m, "")
              .scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/) do |lo, hi, dst|
              mappings << [hex_to_code_units(lo), hex_to_code_units(dst),
                           hex_to_code_units(hi)]
            end
          end
          mappings
        end

        # Character codes shown by the text operators of the document's
        # content streams (one byte per code), or an empty set when the
        # streams cannot be walked.
        def used_codes(document)
          codes = ::Set.new
          document.pages.each do |page|
            content = page.decoded_content
            next if content.nil? || content.empty?

            each_shown_string(content, document) do |str|
              str.each_byte { |byte| codes << byte }
            end
          rescue StandardError
            next
          end
          codes
        end

        def each_shown_string(content, document)
          parser = Eikogram::Pdf::Content::Parser.parse(content,
                                                        config: document.config)
          parser.each_invocation do |op_class, operands|
            case op_class.name
            when "Tj"
              yield operands.first if operands.first.is_a?(::String)
            when "TJ"
              Array(operands.first).each do |item|
                yield item if item.is_a?(::String)
              end
            when "'", "\""
              last = operands.reverse.find { |o| o.is_a?(::String) }
              yield last if last
            end
          end
        end

        # Decode a hex string of UTF-16BE code units to integers. Short
        # hex strings (one-byte character codes) are single code units.
        def hex_to_code_units(hex)
          padded = hex.length.odd? ? "0#{hex}" : hex
          return [padded.to_i(16)] if padded.length <= 4

          padded.scan(/.{4}/).map { |unit| unit.to_i(16) }
        end

        # Whether any code point of the string is in a Unicode Private Use
        # Area (BMP, Plane 15 or Plane 16).
        def private_use?(string)
          string.to_s.each_codepoint.any? do |cp|
            (0xE000..0xF8FF).cover?(cp) ||
              (0xF0000..0xFFFFD).cover?(cp) ||
              (0x100000..0x10FFFD).cover?(cp)
          end
        end

        # Decode a PDF text string (Alt, ActualText, ...) to UTF-8.
        def text_value(raw)
          Eikogram::Pdf::Model::Cos::TextString.decode(raw).to_s
        end
      end
    end
  end
end
