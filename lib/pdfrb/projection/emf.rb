# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      # Draw a parsed Eikogram::Emf::Model::Metafile in device coordinates.
      # One device unit is one point unless the caller supplies a scale.
      class Emf < Base
        Projection.require_optional("eikogram-emf")

        autoload :DeviceContext, "pdfrb/projection/emf/device_context"

        Records = Eikogram::Emf::Emr::Binary::Records
        UnsupportedRecord = Data.define(:type_id, :offset)
        attr_reader :warnings

        def initialize(model, scale: 1)
          bounds = model.header.bounds
          super(bbox: [bounds.left, bounds.top, bounds.right, bounds.bottom], scale: scale)
          @warnings = []
          @dc = DeviceContext.new
          @saved = []
          @objects = DeviceContext.stock_objects
          model.records.each do |record|
            next if project(record.wire)

            @warnings << UnsupportedRecord.new(record.type_id.to_i, record.offset)
          end
          restore(1) unless @saved.empty?
          @warnings.freeze
        end

        private

        # Return false or nil for a record we cannot project.
        def project(wire)
          case wire
          when Records::Eof then true
          when Records::SaveDc
            @saved << @dc.dup
            canvas.save_graphics_state
          when Records::RestoreDc then restore(wire.saved_dc.to_i)
          when Records::CreatePen, Records::ExtCreatePen
            @objects[wire.ih_pen.to_i] = DeviceContext.pen(wire)
          when Records::CreateBrushIndirect
            @objects[wire.ih_brush.to_i] = DeviceContext.brush(wire)
          when Records::SelectObject then @dc.select(@objects[wire.ih_object.to_i])
          when Records::DeleteObject
            handle = wire.ih_object.to_i
            handle.anybits?(0x80000000) || @objects.delete(handle)
          when Records::SetPolyFillMode then @dc.rule = wire.poly_fill_mode == 2 ? :nonzero : :even_odd
          when Records::MoveToEx then @dc.position = point(wire.origin)
          when Records::Rectangle then rectangle(wire.rcl_box)
          when Records::Polygon, Records::Polygon16 then polyline(points(wire), closed: true)
          when Records::Polyline, Records::Polyline16 then polyline(points(wire))
          when Records::PolyBezier, Records::PolyBezier16
            bezier(points(wire))
          when Records::PolyBezierTo, Records::PolyBezierTo16
            bezier(points(wire), continuing: true)
          else @dc.map(wire)
          end
        end

        def restore(level)
          index = level.negative? ? @saved.size + level : level - 1
          return unless index.between?(0, @saved.size - 1)

          states = @saved.slice!(index..)
          states.size.times { canvas.emit_op(Content::Operator::RestoreGraphicsState) }
          @dc = states.first
        end

        def point(p)
          [p.x.to_i, p.y.to_i]
        end

        def points(wire)
          (wire[:aptl] || wire[:apts]).map { |p| point(p) }
        end

        def mapped(points, matrix)
          return points unless matrix

          points.map { |x, y| matrix.transform_point(x, y) }
        end

        def polyline(points, closed: false)
          return true if points.empty?

          paint(closed: closed) { |matrix| canvas.polyline(mapped(points, matrix), close: closed) }
        end

        def rectangle(box)
          x = box.left.to_i
          y = box.top.to_i
          right = box.right.to_i
          bottom = box.bottom.to_i
          paint(closed: true) do |matrix|
            if matrix
              canvas.polygon(mapped([[x, y], [right, y], [right, bottom], [x, bottom]], matrix))
            else
              canvas.rectangle(x, y, right - x, bottom - y)
            end
          end
        end

        def bezier(points, continuing: false)
          points.unshift(@dc.position) if continuing
          return if points.size < 4 || points.size % 3 != 1

          @dc.position = points.last if continuing
          paint do |matrix|
            curve = mapped(points, matrix)
            canvas.move_to(*curve.shift)
            curve.each_slice(3) { |a, b, c| canvas.curve_to(*a, *b, *c) }
          end
        end

        # A cosmetic stroke and its dashes are measured in device units.
        # Map only its vertices, even for shear and nonuniform scaling.
        def geometry_transform(stroke)
          matrix = @dc.transform
          return if matrix.identity?
          return matrix if stroke && @dc.pen.cosmetic

          canvas.concat(*matrix.to_a)
          nil
        end

        def paint(closed: false)
          fill = closed && @dc.brush.color
          stroke = @dc.pen.color
          return true unless fill || stroke

          # PDF concatenates matrices. Scope the current absolute mapping to
          # one figure so a later SetWorldTransform can replace it.
          canvas.save_graphics_state do
            matrix = geometry_transform(stroke)
            @dc.apply_pen(canvas) if stroke
            canvas.fill_color(fill) if fill
            yield matrix
            if fill && stroke
              canvas.fill_stroke(rule: @dc.rule)
            elsif fill
              canvas.fill(rule: @dc.rule)
            else
              canvas.stroke
            end
          end
        end
      end
    end
  end
end
