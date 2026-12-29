# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      class Emf
        # A bracketed path can be painted, clipped or discarded after EndPath.
        # Preserve the transform at construction, but select paint at consumption.
        class Path
          FIGURE_STARTS = Ractor.make_shareable(%i[move rectangle])

          def initialize
            @commands = []
          end

          def empty?
            @commands.empty?
          end

          def transform
            @transform || Model::Matrix.identity
          end

          def self.rectangle(rect, matrix)
            new.rectangle(rect, matrix)
          end

          def rectangle(rect, matrix)
            add(:rectangle, [[rect.left.to_i, rect.top.to_i], [rect.right.to_i, rect.bottom.to_i]], matrix)
            @connected = false
            self
          end

          def append(wire, dc)
            matrix = dc.transform
            case wire
            when Records::LineTo
              continue([point(wire.origin)], dc, matrix, false)
            when Records::CloseFigure then close_figure(matrix)
            when Records::PolyPolygon, Records::PolyPolygon16 then figures(wire, matrix, closed: true)
            when Records::PolyPolyline, Records::PolyPolyline16 then figures(wire, matrix, closed: false)
            when Records::PolylineTo, Records::PolylineTo16 then continue(points(wire), dc, matrix, false)
            when Records::PolyDraw, Records::PolyDraw16 then poly_draw(wire, dc, matrix)
            else shape(wire, dc, matrix)
            end
          end

          # Shapes may also be painted immediately outside a path bracket.
          def shape(wire, dc, matrix = dc.transform)
            case wire
            when Records::MoveToEx
              dc.position = point(wire.origin)
              move(dc.position, matrix)
              :move
            when Records::Rectangle
              rectangle(wire.rcl_box, matrix)
              :closed
            when Records::Polygon, Records::Polygon16 then figure(points(wire), matrix, closed: true)
            when Records::Polyline, Records::Polyline16 then figure(points(wire), matrix)
            when Records::PolyBezier, Records::PolyBezier16 then figure(points(wire), matrix, curve: true)
            when Records::PolyBezierTo, Records::PolyBezierTo16 then continue(points(wire), dc, matrix, true)
            end
          end

          # A single cm keeps ordinary drawing in source units. For a clip or
          # a path spanning transforms, map the points into device space.
          def draw(canvas, ctm, close: false)
            open = false
            @commands.each do |op, points, matrix|
              canvas.close_path if close && open && FIGURE_STARTS.include?(op)
              open = op != :close && op != :rectangle
              if op == :rectangle
                draw_rectangle(canvas, points, matrix, ctm)
                next
              end
              points = points.map { |p| matrix.transform_point(*p) } unless matrix == ctm
              case op
              when :move then canvas.move_to(*points.first)
              when :line then canvas.line_to(*points.first)
              when :curve then canvas.curve_to(*points.flatten)
              when :close then canvas.close_path
              end
            end
            canvas.close_path if close && open
          end

          private

          def draw_rectangle(canvas, corners, matrix, ctm)
            (x, y), (right, bottom) = corners
            if matrix == ctm
              canvas.rectangle(x, y, right - x, bottom - y)
            else
              box = [[x, y], [right, y], [right, bottom], [x, bottom]]
              canvas.polygon(box.map { |p| matrix.transform_point(*p) })
            end
          end

          def add(op, points, matrix)
            @open = op != :close && op != :rectangle
            @transform = matrix if @commands.empty?
            @transform = nil unless op == :close || @transform == matrix
            @commands << [op, points, matrix]
          end

          def point(p)
            [p.x.to_i, p.y.to_i]
          end

          def points(wire)
            (wire[:aptl] || wire[:apts]).map { |p| point(p) }
          end

          def move(position, matrix)
            add(:move, [position], matrix)
            @connected = true
          end

          def close_figure(matrix)
            return unless @open

            add(:close, [], matrix)
            @connected = false
            true
          end

          def segments(points, matrix, curve)
            if curve
              points.each_slice(3) { |triple| add(:curve, triple, matrix) }
            else
              points.each { |p| add(:line, [p], matrix) }
            end
          end

          def continue(points, dc, matrix, curve)
            return if points.empty? || (curve && points.size % 3 != 0)

            move(dc.position, matrix) unless @connected
            segments(points, matrix, curve)
            dc.position = points.last
            :open
          end

          def figure(points, matrix, closed: false, curve: false)
            return if curve && (points.size < 4 || points.size % 3 != 1)
            return :move if points.empty?

            move(points.first, matrix)
            segments(points.drop(1), matrix, curve)
            add(:close, [], matrix) if closed
            @connected = false
            closed ? :closed : :open
          end

          def figures(wire, matrix, closed:)
            all = points(wire)
            return unless wire.a_poly_counts.sum(&:to_i) == all.size

            start = 0
            wire.a_poly_counts.each do |count|
              figure(all.slice(start, count.to_i), matrix, closed: closed)
              start += count.to_i
            end
            closed ? :closed : :open
          end

          # PT_MOVETO, PT_LINETO and triples of PT_BEZIERTO. The low bit
          # closes the figure on the last point of a segment.
          def poly_draw(wire, dc, matrix)
            all = points(wire)
            types = wire.ab_types.map(&:to_i)
            return unless types.size == all.size

            # Validate the entire record before changing the path or position.
            segments = []
            i = 0
            while i < all.size
              case types[i]
              when 2, 3, 6 then segments << [types[i], [all[i]]]
              when 4
                return unless types[i + 1] == 4 && types[i + 2]&.between?(4, 5)

                segments << [types[i + 2], all.slice(i, 3)]
                i += 2
              else return
              end
              i += 1
            end
            segments.each do |type, vertices|
              if type == 6
                dc.position = vertices.first
                move(dc.position, matrix)
              else
                continue(vertices, dc, matrix, type >= 4)
                close_figure(matrix) if type.odd?
              end
            end
            :open
          end
        end
      end
    end
  end
end
