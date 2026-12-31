# frozen_string_literal: true

module Eikogram
  module Pdf
    module Conformance
      # Detects page content that is neither tagged as real content nor
      # marked as an artifact (ISO 14289-1 7.1 / ISO 14289-2 8.2.2). A
      # content operator that paints or draws while no marked-content
      # sequence is open is untagged content.
      module ContentTagging
        module_function

        # True when any page paints content outside a marked-content
        # sequence.
        def untagged_content?(document)
          document.pages.any? do |page|
            content = page_content(page)
            next false if content.nil? || content.empty?

            checker = PageChecker.new(resources: page.value[:Resources],
                                      document: document)
            checker.process(content, page: page).untagged?
          rescue StandardError
            false
          end
        end

        def page_content(page)
          page.decoded_content
        rescue StandardError
          nil
        end

        # Content::Processor that records whether a paint or text operator
        # ran outside marked content.
        class PageChecker < Eikogram::Pdf::Content::Processor
          attr_reader :untagged

          def initialize(**)
            super
            @markers = []
            @untagged = false
          end

          def untagged?
            @untagged
          end

          def begin_marked_content(tag, _properties = nil)
            @markers << tag.to_s
          end

          def end_marked_content
            @markers.pop
          end

          def show_text(_str)
            mark
          end

          def show_text_array(_array)
            mark
          end

          def paint_path(fill:, stroke:, **)
            mark if fill || stroke
          end

          def draw_image(_image, _graphics_state)
            mark
          end

          def draw_shading(_shading, _graphics_state)
            mark
          end

          def inline_image(_image)
            mark
          end

          private

          def mark
            @untagged = true if @markers.empty?
          end
        end
      end
    end
  end
end
