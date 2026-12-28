# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      # Adapters draw on +canvas+ in source units and write +document+.
      # +bbox+ is [x_min, y_min, x_max, y_max] with y increasing downwards.
      # +scale+ is the number of PDF points per source unit.
      class Base
        DATE = "D:19700101000000Z"
        FILE_ID = ("\0".b * 16).freeze
        private_constant :DATE, :FILE_ID

        attr_reader :document, :canvas

        def initialize(bbox:, scale:)
          @document = Document.new
          set_metadata
          box = bbox.map { |coordinate| coordinate * scale }
          page = document.pages.add(media_box: box, trim_box: box.dup)
          @canvas = page.canvas
          # Reflect about the scaled box's midline, even for a nonzero origin.
          canvas.concat(scale, 0, 0, -scale, 0, box[1] + box[3])
        end

        private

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
