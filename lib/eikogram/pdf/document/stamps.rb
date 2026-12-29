# frozen_string_literal: true

module Eikogram
  module Pdf
    class Document
      # Page stamping facade. Stamps a Form XObject (logo, watermark,
      # page number) onto every page of the document by emitting the
      # Do operator in each page's content stream.
      class Stamps
        attr_reader :document

        def initialize(document)
          @document = document
        end

        # Stamp a Form XObject on every page.
        #
        # @param form_xobject [Eikogram::Pdf::Model::Cos::Stream] the Form XObject.
        # @param at [Array<Numeric>] x, y position in points.
        # @return [Symbol] the resource name (e.g., :St1).
        def stamp_everywhere(form_xobject, at: [0, 0])
          name = next_stamp_name
          ref = form_xobject.ref

          document.pages.each do |page|
            document.pages.register_xobject(page, name, ref)
            page.canvas.draw_form_xobject(name, at: at)
          end
          name
        end

        # Stamp a Form XObject on a single page.
        def stamp_page(page, form_xobject, at: [0, 0])
          name = next_stamp_name
          ref = form_xobject.ref
          document.pages.register_xobject(page, name, ref)
          page.canvas.draw_form_xobject(name, at: at)
          name
        end

        private

        def next_stamp_name
          @existing_names ||= document.pages.resource_names(:XObject)
          @stamp_counter ||= 0
          loop do
            @stamp_counter += 1
            name = :"St#{@stamp_counter}"
            return name unless @existing_names.include?(name)
          end
        end
      end
    end
  end
end
