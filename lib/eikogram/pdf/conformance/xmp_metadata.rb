# frozen_string_literal: true

module Eikogram
  module Pdf
    module Conformance
      # Reads the XMP metadata stream of a document: the identification
      # schemas (PDF/A, PDF/UA) and the PDF declarations (WTPDF) live
      # there as serialized XMP, not in the typed COS graph.
      module XmpMetadata
        module_function

        # The decoded XMP packet text of the document, or nil when there
        # is no /Catalog/Metadata stream.
        def text(document)
          bytes = stream_bytes(document)
          decode_bytes(bytes) if bytes
        rescue StandardError
          nil
        end

        # The raw XMP stream bytes. The catalog's typed field access can
        # replace the /Metadata reference with a stream-less view, so a
        # non-empty stream is also sought among the indirect objects.
        def stream_bytes(document)
          catalog = document.catalog
          if catalog
            raw = catalog.respond_to?(:value) ? catalog.value[:Metadata] : catalog[:Metadata]
            stream = document.resolve(raw)
            if stream.respond_to?(:decoded_stream)
              bytes = stream.decoded_stream
              return bytes if bytes && !bytes.empty?
            end
          end
          obj = document.each_indirect_object.find do |candidate|
            candidate.respond_to?(:decoded_stream) &&
              candidate.value[:Type] == :Metadata &&
              !candidate.decoded_stream.to_s.empty?
          end
          obj&.decoded_stream
        end

        # The value of a prefixed XMP property, in either the element
        # form (<prefix:name>value</prefix:name>) or the attribute form
        # (<rdf:Description prefix:name="value">).
        def property(text, prefix, name)
          return nil unless text

          element = /<#{prefix}:#{name}[^>]*>\s*([^<]*?)\s*<\/#{prefix}:#{name}>/
          if (match = text.match(element))
            return match[1]
          end

          attribute = /#{prefix}:#{name}\s*=\s*["']([^"']*)["']/
          match = text.match(attribute)
          match && match[1]
        end

        # The PDF/A identification triple (part, conformance, rev).
        def pdfa_identification(document)
          text = text(document)
          return nil unless text

          {
            part: property(text, "pdfaid", "part")&.to_i,
            conformance: property(text, "pdfaid", "conformance"),
            rev: property(text, "pdfaid", "rev"),
          }
        end

        def decode_bytes(bytes)
          return nil unless bytes

          if bytes.start_with?("\xFE\xFF".b)
            bytes.byteslice(2..).force_encoding(Encoding::UTF_16BE)
              .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
          elsif bytes.start_with?("\xFF\xFE".b)
            bytes.byteslice(2..).force_encoding(Encoding::UTF_16LE)
              .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
          else
            bytes.dup.force_encoding(Encoding::UTF_8).scrub
          end
        end
      end
    end
  end
end
