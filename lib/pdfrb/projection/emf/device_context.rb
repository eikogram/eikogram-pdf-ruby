# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      class Emf
        # SaveDC copies selections and mapping state. The handle table itself
        # belongs to the metafile and survives RestoreDC.
        class DeviceContext
          PS_GEOMETRIC = 0x10000
          Pen = Data.define(:color, :width, :style, :dash) do
            def cosmetic?
              style.nobits?(PS_GEOMETRIC)
            end
          end
          Brush = Data.define(:color)
          Font = Data.define(:name, :size, :charset)
          DASHES = Ractor.make_shareable([[], [3, 1], [1, 1], [3, 1, 1, 1], [3, 1, 1, 1, 1, 1]])

          attr_accessor :position, :rule, :clips, :miter_limit, :text_color, :background, :opaque, :align
          attr_reader :pen, :brush, :font

          def initialize
            @pen = Pen.new(0, 1, 0, [])
            @brush = Brush.new(1)
            @font = Font.new("Helvetica", 12, 0)
            @text_color = @align = 0
            @background = 1
            @opaque = true
            @rule = :even_odd
            @miter_limit = 10
            @clips = []
            @position = @window = @viewport = [0, 0]
            @window_size = @viewport_size = [1, 1]
            @world = Model::Matrix.identity
          end

          def self.stock_objects
            objects = {}
            [1, 0.75, 0.5, 0.25, 0, nil].each_with_index { |color, i| objects[0x80000000 + i] = Brush.new(color) }
            [1, 0, nil].each_with_index { |color, i| objects[0x80000006 + i] = Pen.new(color, 1, 0, []) }
            fixed = [10, 11, 16]
            [10, 11, 12, 13, 14, 16, 17].each do |i|
              charset = i == 10 ? 255 : 0 # OEM_FIXED_FONT uses the OEM code page.
              objects[0x80000000 + i] = Font.new(fixed.include?(i) ? "Courier" : "Helvetica", 12, charset)
            end
            objects
          end

          def self.rgb(color)
            [:rgb, color.red / 255.0, color.green / 255.0, color.blue / 255.0]
          end

          def self.brush(wire)
            case wire.brush_style.to_i
            when 0 then Brush.new(rgb(wire.color))
            when 1 then Brush.new(nil)
            end
          end

          def self.pen(wire)
            style = wire.pen_style.to_i
            kind = style & 15
            return Pen.new(nil, 0, style, []) if kind == 5

            extended = wire.is_a?(Records::ExtCreatePen)
            return if extended && !wire.brush_style.zero?

            width = (extended ? wire.width : wire.width.x).to_i.abs
            width = 1 if width.zero? && style.nobits?(PS_GEOMETRIC)
            dash = if extended && kind == 7
                     wire.style_entries.map(&:to_i)
                   else
                     DASHES[kind]&.map { |n| n * [width, 1].max }
                   end
            Pen.new(rgb(wire.color), width, style, dash) if dash
          end

          def select(object)
            case object
            when Pen then @pen = object
            when Brush then @brush = object
            when Font then @font = object
            end
          end

          def apply_pen(canvas)
            canvas.stroke_color(pen.color)
            canvas.line_width = pen.width
            # A PDF dash pattern must contain a positive length. Each stroke
            # starts with the solid default in its own graphics state.
            canvas.dash = pen.dash if pen.dash.any?(&:positive?)
            canvas.line_cap = [1, 2, 0].fetch((pen.style >> 8) & 15, 1)
            canvas.line_join = [1, 2, 0].fetch((pen.style >> 12) & 15, 1)
            canvas.miter_limit = miter_limit if miter_limit.finite? && miter_limit >= 1
          end

          def map(wire)
            case wire
            when Records::SetWorldTransform then return modify(wire.xform, 4)
            when Records::ModifyWorldTransform then return modify(wire.xform, wire.modify_mode.to_i)
            when Records::SetWindowOrgEx then @window = [wire.origin.x.to_i, wire.origin.y.to_i]
            when Records::SetViewportOrgEx then @viewport = [wire.origin.x.to_i, wire.origin.y.to_i]
            when Records::SetMapMode
              return false unless [1, 7, 8].include?(wire.map_mode.to_i)

              @map_mode = wire.map_mode.to_i
            when Records::SetWindowExtEx, Records::SetViewportExtEx
              size = [wire.extent.cx.to_i, wire.extent.cy.to_i]
              return false if size.include?(0)

              if wire.is_a?(Records::SetWindowExtEx)
                @window_size = size
              else
                @viewport_size = size
              end
            else return false
            end
            true
          end

          def transform
            sx, sy = if [7, 8].include?(@map_mode)
                       @viewport_size.zip(@window_size).map { |v, w| v.fdiv(w) }
                     else
                       [1, 1]
                     end
            if @map_mode == 7
              magnitude = [sx.abs, sy.abs].min
              sx = sx.negative? ? -magnitude : magnitude
              sy = sy.negative? ? -magnitude : magnitude
            end
            Model::Matrix.new(sx, 0, 0, sy, @viewport[0] - (@window[0] * sx), @viewport[1] - (@window[1] * sy)) * @world
          end

          private

          def modify(xform, mode)
            matrix = Model::Matrix.new(xform.m11, xform.m12, xform.m21, xform.m22, xform.dx, xform.dy)
            # GDI multiplies row vectors. Model::Matrix uses column vectors.
            result = case mode
                     when 1 then Model::Matrix.identity
                     when 2 then @world * matrix
                     when 3 then matrix * @world
                     when 4 then matrix
                     end
            @world = result if result&.to_a&.all?(&:finite?)
          end
        end
      end
    end
  end
end
