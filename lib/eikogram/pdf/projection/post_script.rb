# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      # Draw the painting operators of an Eikogram::Ps::Model::Program.
      # PostScript uses PDF points and an upward y axis. Without DSC bounds,
      # use the same Letter page as Document::Pages#add.
      class PostScript < Base
        Projection.require_optional("eikogram-ps")
        autoload :Operands, "eikogram/pdf/projection/post_script/operands"
        autoload :Path, "eikogram/pdf/projection/post_script/path"

        UnsupportedOperator = Data.define(:operator, :body_index)
        State = Data.define(:path, :font, :matrix, :dictionaries, :matrices)
        Checkpoint = Data.define(:path, :font, :matrix, :states, :operands, :content, :warning_count)
        Literals = Eikogram::Ps::Model::Literals
        private_constant :Literals, :Operands, :Path, :State, :Checkpoint

        attr_reader :warnings

        def initialize(program)
          header = program.header
          box = header.bounding_box || header.hires_bounding_box || [0, 0, 612, 792]
          super(bbox: box, scale: 1, y_down: false)
          @warnings = []
          @states = []
          @matrix = Model::Matrix.identity
          @path = Path.new
          @font = [:Helvetica, 12]
          @operands = Operands.new
          # Allow linear growth for large drawings that abbreviate every
          # operator. Limit expansion of compact, deeply branching programs.
          @remaining_steps = [100_000, program.body.size * 16].max
          program.body.each_with_index { |node, index| execute(node, index, 0) }
          restore_state until @states.empty?
          warnings.freeze
        end

        private

        # Operands and drawing state belong to the caller. Attribute failures
        # in a procedure to the call site in Program#body.
        def execute(node, index, depth)
          return if node.is_a?(Eikogram::Ps::Model::Program::DSCMarker)
          return @operands.push(node) unless node.is_a?(Eikogram::Ps::Model::Operator)

          project(node, index, depth)
        end

        def project(op, index, depth)
          return unsupported(op, index) if @page_finished

          # The parser represents save and restore as unknown names.
          case op.keyword
          when "save" then return @operands.push(save_state(include_vm: true))
          when "restore" then return restore_saved_state(op, index)
          when "setmatrix" then @operands.prepare_restore(Model::Matrix)
          end

          resolved = @operands.resolve(op)
          return unsupported(op, index) unless resolved
          return if resolved == :consumed
          if resolved.is_a?(Literals::Procedure)
            return invoke(resolved, index, depth) if depth.positive?

            return run_procedure(resolved, op, index)
          end

          draw(resolved, index)
        end

        def run_procedure(procedure, op, index)
          catch(:execution_limit) { return invoke(procedure, index, 0) }

          # Discard the interrupted call, including any unmatched gsave or
          # transform, but keep its work charged against the expansion limit.
          rollback(@checkpoint) if @checkpoint
          unsupported(op, index)
        ensure
          @checkpoint = nil
        end

        def invoke(procedure, index, depth)
          # Count the extra nodes introduced by replacing the call. A
          # single-operator alias adds no work beyond the original token.
          expansion = [procedure.body.size - 1, 0].max
          throw :execution_limit if depth >= 64 || expansion > @remaining_steps

          @remaining_steps -= expansion
          # A chain of single-token aliases cannot change state before
          # calling another procedure. Snapshot only at the first real expansion.
          @checkpoint ||= checkpoint if expansion.positive?
          procedure.body.each { |node| execute(node, index, depth + 1) }
        end

        def checkpoint
          Checkpoint.new(@path.dup, @font, @matrix, @states.dup, @operands.checkpoint,
                         canvas.stream.stream, warnings.size)
        end

        def rollback(saved)
          @path = saved.path
          @font = saved.font
          @matrix = saved.matrix
          @states = saved.states
          @operands.rollback(saved.operands)
          canvas.stream.stream = saved.content
          warnings.slice!(saved.warning_count..)
        end

        def draw(op, index)
          case op.visit_name
          when "newpath" then @path = Path.new
          when "moveto" then @path.move_to(op.x, op.y)
          when "lineto" then @path.line_to(op.x, op.y)
          when "curveto" then @path.curve_to(*op.operand_values)
          when "rmoveto" then @path.move_to(*@path.relative(op.dx, op.dy))
          when "rlineto" then @path.line_to(*@path.relative(op.dx, op.dy))
          when "rcurveto" then @path.curve_to(*@path.relative(*op.operand_values))
          when "arc", "arcn" then @path.arc(op)
          when "closepath" then @path.close
          when "fill", "eofill", "stroke", "clip", "eoclip" then paint(op.keyword)
          when "rectfill", "rectstroke", "rectclip" then rectangle(op, index)
          when "gsave" then save_state
          when "grestore" then @states.empty? ? unsupported(op, index) : restore_state(grestore: true)
          when "matrix" then @operands.push(Model::Matrix.identity)
          when "currentmatrix" then current_matrix(op, index)
          when "translate", "scale", "rotate", "concat", "setmatrix" then transform(op, index)
          when "setrgbcolor" then color(:rgb, op.red, op.green, op.blue)
          when "setcmykcolor" then color(:cmyk, op.cyan, op.magenta, op.yellow, op.key)
          when "setgray" then color(:gray, op.gray)
          when "setlinewidth" then canvas.line_width = op.width
          when "setlinecap" then canvas.line_cap = op.cap_code
          when "setlinejoin" then canvas.line_join = op.join_code
          when "setmiterlimit" then canvas.miter_limit = op.limit
          when "setdash" then dash(op, index)
          when "findfont", "scalefont", "setfont" then select_font(op, index)
          when "show" then show(op, index)
          when "showpage" then @page_finished = true
          else
            @operands.invalidate(op)
            unsupported(op, index)
          end
        end

        def unsupported(op, index)
          warnings << UnsupportedOperator.new(operator: op.keyword.dup.freeze, body_index: index)
        end

        def save_state(include_vm: false)
          # Only save/restore roll back definitions and writes to PostScript arrays.
          dictionaries = @operands.save_dictionaries if include_vm
          matrices = @operands.matrices.dup if include_vm
          state = State.new(@path.dup, @font, @matrix, dictionaries, matrices)
          @states << state
          canvas.save_graphics_state
          state
        end

        def restore_state(grestore: false)
          state = @states.last
          # grestore resets to a save boundary without consuming the save.
          keep = grestore && state.dictionaries
          @states.pop unless keep
          # A procedure checkpoint may still reference a popped state.
          @path = state.path.dup
          @font = state.font
          @matrix = state.matrix
          canvas.emit_op(Content::Operator::RestoreGraphicsState)
          canvas.save_graphics_state if keep
        end

        def restore_saved_state(op, index)
          @operands.prepare_restore(State)
          saved = @operands.pop
          depth = @states.rindex { |state| state.equal?(saved) }
          return unsupported(op, index) unless depth

          restore_state while @states.size > depth
          @operands.restore_dictionaries(saved.dictionaries)
          @operands.matrices.replace(saved.matrices)
        end

        def current_matrix(op, index)
          destination = @operands.pop
          if matrix_value(destination)
            @operands.matrices[destination] = @matrix
            @operands.push(destination)
          else
            @operands.push(nil)
            unsupported(op, index)
          end
        end

        def transform(op, index)
          matrix = case op.keyword
                   when "translate" then Model::Matrix.translate(op.tx, op.ty)
                   when "scale" then Model::Matrix.scale(op.sx, op.sy)
                   when "rotate" then Model::Matrix.rotate(op.angle * Math::PI / 180)
                   when "concat", "setmatrix" then matrix_value(op.matrix)
                   end
          return unsupported(op, index) unless matrix

          # PDF cm is relative. For an absolute PostScript setmatrix,
          # solve current * adjustment = target.
          if op.keyword == "setmatrix"
            target = matrix
            previous_inverse = inverse(@matrix)
            return unsupported(op, index) unless previous_inverse

            matrix = previous_inverse * target
          end

          unless @path.empty?
            backward = inverse(matrix)
            return unsupported(op, index) unless backward

            @path.rebase(backward)
          end

          canvas.concat(*matrix.to_a)
          @matrix = target || (@matrix * matrix)
        end

        def matrix_value(values)
          values = @operands.matrix_contents(values)
          return values if values.is_a?(Model::Matrix)

          values = values.map(&:value) if values.is_a?(Literals::ArrayLiteral) && values.all?(Literals::Number)
          return unless values.is_a?(Array) && values.size == 6 && values.all?(Numeric) && values.all?(&:finite?)

          Model::Matrix.new(*values)
        end

        def inverse(matrix)
          a, b, c, d, e, f = matrix.to_a
          determinant = (a * d) - (b * c)
          return if determinant.zero?

          Model::Matrix.new(d / determinant, -b / determinant, -c / determinant, a / determinant,
                            ((c * f) - (d * e)) / determinant, ((b * e) - (a * f)) / determinant)
        end

        def color(family, *components)
          value = [family, *components.map { |c| c.clamp(0, 1) }]
          canvas.fill_color(value)
          canvas.stroke_color(value)
        end

        def dash(op, index)
          pattern = op.pattern
          unless pattern.is_a?(Literals::ArrayLiteral) && pattern.all?(Literals::Number)
            return unsupported(op, index)
          end

          canvas.dash_pattern = [pattern.map(&:value), op.offset]
        end

        def paint(keyword)
          @path.draw(canvas)
          case keyword
          when "clip" then return canvas.clip
          when "eoclip" then return canvas.clip_even_odd
          when "stroke" then canvas.stroke
          when "fill" then canvas.fill
          when "eofill" then canvas.fill(rule: :even_odd)
          end
          @path = Path.new
        end

        def rectangle(op, index)
          return unsupported(op, index) unless op.numeric_form? && !op.matrix

          canvas.rectangle(op.x, op.y, op.width, op.height)
          case op.keyword
          when "rectfill" then canvas.fill
          when "rectstroke" then canvas.stroke
          when "rectclip"
            canvas.clip
            @path = Path.new
          end
        end

        # The parser represents the results of findfont and scalefont as
        # computed operands. Keep those results until setfont consumes them.
        def select_font(op, index)
          case op.keyword
          when "findfont"
            name = op.name.to_s
            unless Document::Fonts::STANDARDS.include?(name)
              unsupported(op, index)
              name = "Helvetica"
            end
            @operands.push_font(name.to_sym, 1)
          when "scalefont"
            return unsupported(op, index) unless op.font.is_a?(Array)

            name, scale = op.font
            @operands.push_font(name, scale * op.size)
          when "setfont"
            return unsupported(op, index) unless op.font.is_a?(Array)

            @font = op.font
          end
        end

        def show(op, index)
          unless op.text.is_a?(Literals::StringLiteral) || op.text.is_a?(Literals::HexLiteral)
            return unsupported(op, index)
          end

          name, size = @font
          font = document.fonts.add(name)
          text = encoded_text(op.text.bytes, font)
          return unsupported(op, index) unless text

          canvas.text(text, at: @path.point, font: font, size: size)
          width = document.fonts.measure_text(text, font: font, size: size)
          @path.move_to(*@path.relative(width, 0))
        end

        # Both Canvas and the width lookup need the destination font's
        # bytes. Fonts with their own encoding keep the original codes.
        def encoded_text(bytes, font)
          encoding = document.fonts.encoding_for(font)
          return bytes unless encoding

          source = Font::Encoding::StandardEncoding::TABLE
          destination = Font::Encoding.reverse_table_for(encoding)
          bytes.each_byte.with_object("".b) do |code, text|
            byte = destination[source[code]]
            return unless byte

            text << byte
          end
        end
      end
    end
  end
end
