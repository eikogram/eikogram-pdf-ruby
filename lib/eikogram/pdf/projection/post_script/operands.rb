# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      class PostScript
        # The parser keeps the postfix expression in Program#body, but
        # substitutes zero in numeric operator fields for computed values.
        # Replay the supported expressions and let the model's factories
        # consume the results in the same order as literal operands.
        class Operands
          CONSUMERS = %w[
            moveto lineto curveto rmoveto rlineto rcurveto arc arcn
            translate scale rotate concat setmatrix
            rectfill rectstroke rectclip setrgbcolor setcmykcolor setgray
            setlinewidth setlinecap setlinejoin setmiterlimit setdash
            findfont scalefont setfont show
          ].freeze
          # The parser treats setflat as an unknown name and registers
          # sethsbcolor with zero inputs. Both setters leave no result.
          SETTER_INPUTS = { "setflat" => 1, "sethsbcolor" => 3 }.freeze
          private_constant :CONSUMERS, :SETTER_INPUTS

          attr_reader :names

          def initialize
            @values = []
            @names = {}
          end

          def push(value)
            @postfix = true
            @values << value
          end

          def push_font(name, scale)
            @values << [name, scale]
          end

          # A setter can consume operands without producing any. Keep the
          # saved state or matrix underneath its arguments for later use.
          def invalidate(op)
            @postfix = true
            if op.keyword == "clear"
              @values.clear
            elsif op.class.consumes
              @values.pop(op.class.consumes)
            else
              # Variable arity: discard uncertain arguments up to a save.
              @values.pop until @values.empty? || peek.is_a?(State) || peek.is_a?(Model::Matrix)
            end
            op.class.produces.to_i.times { @values << nil }
          end

          # Return a drawing operator, :consumed for an intermediate step,
          # or nil when the operator must be reported and skipped.
          def resolve(op)
            @invalid = false
            if (count = SETTER_INPUTS[op.keyword])
              @values.pop(count)
              return nil
            end

            case op.visit_name
            when "add", "sub", "mul", "div" then calculate(op.keyword)
            when "def" then define_value
            when "unknown" then result(@names[op.keyword])
            when *CONSUMERS
              # A hand-built body can contain just the populated operators.
              # Only font selection still has a result to pass along then.
              unless @postfix
                return op unless %w[scalefont setfont].include?(op.visit_name)

                @values << op.size if op.visit_name == "scalefont"
              end
              resolved = op.class.from_operands(self)
              resolved unless @invalid
            else op
            end
          end

          # Stack interface used by Model::Operator.from_operands. Finish
          # consuming the whole operator even if one operand is unresolved.
          def pop
            value = @values.pop
            @invalid = true if value.nil?
            value
          end

          def peek(offset = 0)
            @values[-1 - offset]
          end

          def pop_number
            value = pop
            value = value.value if value.is_a?(Literals::Number)
            return value.to_f if value.is_a?(Numeric) && value.to_f.finite?

            @invalid = true
            nil
          end

          private

          def define_value
            value = pop
            value = value.value if value.is_a?(Literals::Number)
            value = nil unless value.is_a?(State) || value.is_a?(Model::Matrix) || (value.is_a?(Numeric) && value.finite?)
            key = pop
            return unless key.is_a?(Literals::Name) && key.literal?

            @names[key.value] = value
            :consumed if value
          end

          def calculate(keyword)
            right = pop_number
            left = pop_number
            return result(nil) if @invalid

            value = case keyword
                    when "add" then left + right
                    when "sub" then left - right
                    when "mul" then left * right
                    when "div" then left / right
                    end
            result(value.finite? ? value : nil)
          end

          # An unresolved value still occupies a slot, so later consumers
          # cannot accidentally use a different operand from below it.
          def result(value)
            push(value)
            :consumed if value
          end
        end
      end
    end
  end
end
