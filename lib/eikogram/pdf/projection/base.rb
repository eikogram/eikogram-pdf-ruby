# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      # Adapters draw on +canvas+ in source units and write +document+.
      # +bbox+ is [left, top, right, bottom] in source coordinates. For a
      # downward y axis this is [x_min, y_min, x_max, y_max].
      # +scale+ is the number of PDF points per source unit.
      class Base
        DATE = "D:19700101000000Z"
        FILE_ID = ("\0".b * 16).freeze
        private_constant :DATE, :FILE_ID

        attr_reader :document, :canvas

        def initialize(bbox:, scale:)
          @document = Document.new
          set_metadata
          add_page(bbox:, scale:)
        end

        private

        def add_page(bbox:, scale:)
          left, top, right, bottom = bbox.map { |coordinate| coordinate * scale }
          xmin, xmax = [left, right].minmax
          ymin, ymax = [top, bottom].minmax
          box = [xmin, ymin, xmax, ymax]
          page = document.pages.add(media_box: box, trim_box: box.dup)
          @canvas = page.canvas
          # Reflect reversed axes about the scaled box's midline.
          sx = left > right ? -scale : scale
          sy = top < bottom ? -scale : scale
          canvas.concat(sx, 0, 0, sy, sx.negative? ? xmin + xmax : 0, sy.negative? ? ymin + ymax : 0)
        end

        def set_metadata
          document.metadata.creation_date = DATE
          document.metadata.mod_date = DATE
          document.metadata.producer = "eikogram-pdf"
          document.trailer[:ID] = [FILE_ID, FILE_ID]
        end
      end
    end
  end
end
