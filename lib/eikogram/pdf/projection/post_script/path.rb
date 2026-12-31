# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      class PostScript
        # PostScript saves the current path with gsave and retains it after
        # clip. PDF does neither, so replay the path at each paint or clip.
        class Path
          attr_reader :point

          def initialize
            @segments = []
            @point = [0, 0]
          end

          def initialize_copy(other)
            super
            @segments = @segments.dup
          end

          def move_to(x, y)
            @start = @point = [x, y]
            @segments << [:move_to, x, y]
          end

          def line_to(x, y)
            @point = [x, y]
            @segments << [:line_to, x, y]
          end

          def curve_to(*coordinates)
            @point = coordinates.last(2)
            @segments << [:curve_to, *coordinates]
          end

          def close
            return unless @start

            @point = @start
            @segments << [:close_path]
          end

          def relative(*offsets)
            offsets.each_slice(2).flat_map { |dx, dy| [point[0] + dx, point[1] + dy] }
          end

          def draw(canvas)
            @segments.each { |method, *args| canvas.public_send(method, *args) }
          end

          # Buffered points are already fixed in page space. Express them
          # in the new user space so the PDF cm only affects future points.
          def rebase(matrix)
            return self if @segments.empty?

            a, b, c, d, e, f = matrix.to_a
            determinant = (a * d) - (b * c)
            return if determinant.zero?

            inverse = Model::Matrix.new(d / determinant, -b / determinant, -c / determinant, a / determinant,
                                        ((c * f) - (d * e)) / determinant, ((b * e) - (a * f)) / determinant)
            @segments.map! do |method, *args|
              [method, *args.each_slice(2).flat_map { |x, y| inverse.transform_point(x, y) }]
            end
            @point = inverse.transform_point(*@point)
            @start = inverse.transform_point(*@start) if @start
            self
          end

          # Connect to the start of the arc, then approximate each span of
          # at most 90 degrees with a cubic tangent to the circle at both ends.
          def arc(op)
            direction = op.keyword == "arc" ? 1 : -1
            span = direction * (op.angle2 - op.angle1)
            span %= 360 if span.negative?
            span = [span, 360].min
            angle = op.angle1 * Math::PI / 180
            start = circle_point(op, angle)
            @segments.empty? ? move_to(*start) : line_to(*start)
            return if span.zero?

            count = (span / 90.0).ceil
            step = direction * span * Math::PI / (180 * count)
            tangent = 4 * op.radius * Math.tan(step / 4) / 3
            count.times do
              x, y = point
              x1 = x - (tangent * Math.sin(angle))
              y1 = y + (tangent * Math.cos(angle))
              angle += step
              x, y = circle_point(op, angle)
              curve_to(x1, y1, x + (tangent * Math.sin(angle)), y - (tangent * Math.cos(angle)), x, y)
            end
          end

          private

          def circle_point(op, angle)
            [op.x + (op.radius * Math.cos(angle)), op.y + (op.radius * Math.sin(angle))]
          end
        end
      end
    end
  end
end
