# frozen_string_literal: true

module Eikogram
  module Pdf
    module Model
      module Type
        # Page object (s7.7.3.3). Fields: /Type, /Parent, /LastModified,
        # /Resources, /MediaBox, /CropBox, /BleedBox, /TrimBox, /ArtBox,
        # /BoxColorInfo, /Contents, /Rotate, /Group, /Thumb, /B, /Dur,
        # /Trans, /Annots, /AA, /Metadata, /PieceInfo, /StructParents,
        # /ID, /PZ, /SeparationInfo, /Tabs, /TemplateInstantiated,
        # /PresSteps, /UserUnit, /VP, /AF, /OutputIntents, /DPart.
        class Page < Eikogram::Pdf::Model::Cos::Dictionary
          arlington_object "PageObject"
          register_type :Page

          # Reuse a writable stream or append one after filtered or
          # multi-stream contents. Pass create: false to inspect Canvas
          # usage without creating a Canvas or changing /Contents.
          def canvas(create: true)
            return @canvas unless create
            return @canvas if @canvas && !@canvas.stream.value[:Filter]

            stream = document.resolve(value[:Contents])
            return append_canvas unless stream.is_a?(Eikogram::Pdf::Model::Cos::Stream) && !stream.value[:Filter]

            @canvas = Eikogram::Pdf::Content::Canvas.new(stream, document: document)
          end

          # Draw after the current contents without editing a shared or
          # filtered stream. A newline separates the new operators even
          # when the preceding stream ends in a token or a comment.
          def append_canvas
            previous = content_streams
            stream = document.add({}, type: Eikogram::Pdf::Model::Cos::Stream)
            stream.stream = "\n" unless previous.empty?
            value[:Contents] = previous.empty? ? stream.ref : previous + [stream.ref]
            @canvas = Eikogram::Pdf::Content::Canvas.new(stream, document: document)
          end

          # Resolve and concatenate the page's content-stream bytes.
          # /Contents is either a single Stream or an array of Streams.
          # For token walks, separate tokens and end trailing comments at stream boundaries.
          # The default preserves the original decoded bytes.
          def decoded_content(separate_streams: false)
            contents = value[:Contents]
            return "".b if contents.nil? || document.nil?

            limit = document.config["filter.max_decoded_bytes"]
            unless limit.is_a?(Integer) && limit >= 0
              raise Eikogram::Pdf::FilterError, "Page content decoded byte limit must be a non-negative integer"
            end

            previous = nil
            content_streams.each_with_object(+"".b) do |ref_or_stream, buf|
              stream = document.resolve(ref_or_stream)
              next unless stream.is_a?(Eikogram::Pdf::Model::Cos::Stream)

              # Each occurrence contributes bytes, even for a cached reference.
              decoded = stream.decoded_stream
              next if decoded.empty?

              separate = separate_streams && previous && needs_token_separator?(previous, decoded)
              if decoded.bytesize + (separate ? 1 : 0) > limit - buf.bytesize
                raise Eikogram::Pdf::FilterError, "Page content decoded byte limit exceeded (#{limit})"
              end

              buf << "\n" if separate
              buf << decoded
              previous = decoded
            end
          end

          # Resolve inheritable /MediaBox by walking up the page tree.
          def media_box
            inheritable(:MediaBox)
          end

          def crop_box
            inheritable(:CropBox) || media_box
          end

          def resources
            inheritable(:Resources)
          end

          # Inventory the drawing channels used by this page and its forms.
          def fidelity
            Eikogram::Pdf::Fidelity.for_page(self)
          end

          def media_box=(box)
            value[:MediaBox] = box
          end

          def bleed_box=(box)
            value[:BleedBox] = box
          end

          def trim_box=(box)
            value[:TrimBox] = box
          end

          def art_box=(box)
            value[:ArtBox] = box
          end

          def crop_box=(box)
            value[:CropBox] = box
          end

          def bleed_box
            value[:BleedBox]
          end

          def trim_box
            value[:TrimBox]
          end

          def art_box
            value[:ArtBox]
          end

          def rotate
            inheritable(:Rotate) || 0
          end

          def parent
            ref = value[:Parent]
            return nil unless ref && document

            document.object(ref)
          end

          def annotations
            self[:Annots]
          end

          def has_annotations?
            !!annotations
          end

          def user_unit
            self[:UserUnit] || 1.0
          end

          def duration
            self[:Dur]
          end

          def transition
            self[:Trans]
          end

          def thumbnail
            self[:Thumb]
          end

          def tab_order
            self[:Tabs]&.to_sym
          end

          def structural_parent
            self[:StructParents]
          end

          def metadata
            self[:Metadata]
          end

          def associated_files
            self[:AF]
          end

          def output_intents
            self[:OutputIntents]
          end

          def group
            self[:Group]
          end

          def has_group?
            !!group
          end

          def rotated?
            rotate != 0
          end

          def landscape?
            mb = media_box
            return false unless mb.is_a?(Array) && mb.size >= 4

            width = mb[2].to_f - mb[0].to_f
            height = mb[3].to_f - mb[1].to_f
            width > height
          end

          def portrait?
            mb = media_box
            return false unless mb.is_a?(Array) && mb.size >= 4

            width = mb[2].to_f - mb[0].to_f
            height = mb[3].to_f - mb[1].to_f
            height > width
          end

          def each_annotation
            return enum_for(:each_annotation) unless block_given?
            return unless annotations && document

            arr = document.resolve(annotations)
            return unless arr.is_a?(Array) || arr.is_a?(Eikogram::Pdf::Model::PdfArray)

            arr.each do |entry|
              obj = document.resolve(entry)
              yield obj if obj
            end
          end

          private

          def needs_token_separator?(previous, following)
            return false if previous.end_with?("\n") || following.start_with?("\n")

            terminators = PdfConstants::TERMINATORS
            return true unless terminators.include?(previous[-1]) || terminators.include?(following[0])

            # A space or delimiter cannot end a comment. Check only the
            # preceding stream, so a long /Contents array stays linear.
            Content::Parser.trailing_comment?(previous, config: document.config)
          end

          def content_streams
            contents = value[:Contents]
            resolved = document.resolve(contents)
            case resolved
            when nil then []
            when ::Array then resolved
            when Eikogram::Pdf::Model::PdfArray then resolved.value
            else [contents]
            end
          end

          def inheritable(key)
            cur = self
            seen = Set.new
            while cur.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
              val = cur.value[key]
              return val unless val.nil?

              parent_ref = cur.value[:Parent]
              return nil unless parent_ref.is_a?(Eikogram::Pdf::Model::Reference)
              return nil unless document && seen.add?(parent_ref.oid)

              cur = document.object(parent_ref)
            end
          end
        end
      end
    end
  end
end
