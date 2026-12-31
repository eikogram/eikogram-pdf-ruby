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
          # [inputs, outputs] for unsupported operators whose stack effects
          # the parser leaves unspecified. Both coordinates need a slot so
          # a following pop pop cannot discard a saved state or matrix.
          STACK_EFFECTS = Ractor.make_shareable({
            "setflat" => [1, 0],
            "sethsbcolor" => [3, 0],
            "currentpoint" => [0, 2],
            "stringwidth" => [1, 2],
          })
          private_constant :CONSUMERS, :STACK_EFFECTS

          Checkpoint = Data.define(:values, :dictionary_stack, :dictionaries, :matrices, :bound_operators)
          private_constant :Checkpoint

          attr_reader :matrices

          def initialize
            @values = []
            # The three permanent dictionaries are themselves accessible by
            # name, including through load and where.
            system = { "globaldict" => {}, "userdict" => {} }
            system["systemdict"] = system
            @dictionaries = [system, system["globaldict"], system["userdict"]]
            @bound_operators = {}.compare_by_identity
            # currentmatrix writes into a shared PostScript array. Keep its
            # contents by identity without mutating the immutable source model.
            @matrices = {}.compare_by_identity
          end

          def matrix_contents(value)
            @matrices.fetch(value, value)
          end

          def checkpoint
            Checkpoint.new(@values.dup, @dictionaries.dup, save_dictionaries, @matrices.dup, @bound_operators.dup)
          end

          def rollback(saved)
            @values = saved.values
            @dictionaries = saved.dictionary_stack
            restore_dictionaries(saved.dictionaries)
            @matrices = saved.matrices
            @bound_operators = saved.bound_operators
          end

          # Closed dictionaries can still be reachable by name. Snapshot each
          # object once, even when several names or stack entries refer to it.
          def save_dictionaries
            contents = {}.compare_by_identity
            pending = @dictionaries + @values.grep(Hash)
            until pending.empty?
              dictionary = pending.pop
              next if contents.key?(dictionary)

              contents[dictionary] = dictionary.dup
              dictionary.each_value { |value| pending << value if value.is_a?(Hash) }
            end
            contents
          end

          # PostScript restore undoes dictionary writes. Only rolling back
          # an interrupted call also undoes its begin and end operations.
          def restore_dictionaries(contents)
            contents.each { |dictionary, entries| dictionary.replace(entries) }
          end

          def push(value)
            @postfix = true
            # The source literal is immutable. Each evaluation constructs a
            # new dictionary whose references can then be shared by dup or def.
            value = dictionary_value(value) if value.is_a?(Literals::Dictionary)
            @values << value
          end

          def push_font(name, scale)
            @values << [name, scale]
          end

          # An unknown name may be a procedure or a setter, so its placeholder
          # and unconsumed arguments can hide a save or currentmatrix result.
          # Only recover at a restoration operator, never for ordinary operands.
          def prepare_restore(type)
            return unless %i[unsupported unknown_depth].include?(peek)

            index = @values.rindex { |value| saved_value?(value) }
            @values.slice!((index + 1)..) if index && matrix_contents(@values[index]).is_a?(type)
          end

          # A setter can consume operands without producing any. Keep the
          # saved state or matrix underneath its arguments for later use.
          def invalidate(op)
            @postfix = true
            # Track dictionary identity and scope even though the full
            # dictionary operators are only partially supported.
            case op.keyword
            when "dict"
              size = pop_number
              return push(size && size >= 0 && size == size.to_i ? {} : :unsupported)
            when "begin"
              dictionary = pop
              @dictionaries << (dictionary.is_a?(Hash) ? dictionary : {})
              return
            when "end"
              @dictionaries.pop if @dictionaries.size > 3
              return
            end

            if op.keyword == "clear"
              @values.clear
            elsif op.class.consumes
              op.class.consumes.times { pop }
              # The procedure can consume or produce any number of operands.
              invalidate_stack if op.keyword == "forall"
            else
              # Variable arity: discard uncertain arguments up to a save.
              discard_arguments
            end
            op.class.produces.to_i.times { @values << :unsupported }
          end

          # Return an operator or procedure, :consumed for an intermediate step,
          # or nil when the operator must be reported and skipped.
          def resolve(op)
            @invalid = false
            # The parser also emits typed operators for executable names
            # inside unbound procedures, even when a definition shadows them.
            unless @bound_operators.key?(op)
              value = lookup(op.keyword)
              return value if value.is_a?(Literals::Procedure)
              return result(value) if value
            end

            if (effect = STACK_EFFECTS[op.keyword])
              inputs, outputs = effect
              inputs.times { pop }
              outputs.times { push(:unsupported) }
              return nil
            end

            # A local procedure can hide even an arithmetic operator. After
            # end or restore the parser may still call it an InvokeProcedure.
            case op.keyword
            when "add", "sub", "mul", "div" then calculate(op.keyword)
            when "neg" then result(pop_number&.-@)
            when "dup" then result(peek)
            when "exch" then exchange
            when "roll" then roll
            when "astore" then store_matrix
            when "currentdict" then result(@dictionaries.last)
            when "def", "put" then define_value(op.keyword)
            when "load" then load_value
            when "where" then find_dictionary
            when "ifelse" then select_branch
            when "readonly" then make_readonly
            else resolve_operator(op)
            end
          end

          # Stack interface used by Model::Operator.from_operands. Finish
          # consuming the whole operator even if one operand is unresolved.
          def pop
            value = @values.pop unless peek == :unknown_depth
            value = nil if value == :unsupported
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

          def resolve_operator(op)
            case op.visit_name
            when "invoke_procedure"
              builtin = Eikogram::Ps::Model::Operators[op.keyword]
              return resolve_name(op.keyword) unless builtin
            when "unknown" then return resolve_name(op.keyword)
            when *CONSUMERS
              # A hand-built body can contain just the populated operators.
              # Only font selection still has a result to pass along then.
              unless @postfix
                return op unless %w[scalefont setfont].include?(op.visit_name)

                @values << op.size if op.visit_name == "scalefont"
              end
              builtin = op.class
            else return op
            end

            resolved = builtin.from_operands(self)
            resolved unless @invalid
          end

          def discard_arguments
            @values.pop until @values.empty? || saved_value?(peek)
          end

          # Keep saves available to restore and setmatrix, but do not let a
          # dependent operator read past an unknown number of results.
          def invalidate_stack
            @postfix = true
            discard_arguments
            @values << :unknown_depth unless @values.empty?
            nil
          end

          def roll
            positions = pop_number
            count = pop_number
            return invalidate_stack if @invalid || !count.between?(0, @values.size)
            return invalidate_stack unless count == count.to_i && positions == positions.to_i
            return :consumed if count.zero?

            count = count.to_i
            operands = @values.last(count)
            return invalidate_stack if operands.include?(:unknown_depth)

            # PostScript rolls towards the top, Ruby rotates towards the front.
            @values[-count, count] = operands.rotate!(-positions.to_i % count)
            :consumed
          end

          def exchange
            top = pop
            below = pop
            push(top)
            push(below)
            :consumed unless @invalid
          end

          def saved_value?(value)
            value.is_a?(State) || matrix_contents(value).is_a?(Model::Matrix)
          end

          # Only built-in operators visible at bind time become fixed.
          # Keep the immutable parser nodes intact for subsequent projections.
          def bind_procedure
            procedure = peek
            return unless procedure.is_a?(Literals::Procedure)

            # Bind nested procedure literals now, before their enclosing
            # procedure runs and installs them in the dictionary.
            pending = procedure.body.dup
            until pending.empty?
              node = pending.pop
              if node.is_a?(Literals::Procedure)
                pending.concat(node.body)
                next
              end

              next unless node.is_a?(Eikogram::Ps::Model::Operator)
              next unless Eikogram::Ps::Model::Operators[node.keyword] == node.class
              next if lookup(node.keyword)

              @bound_operators[node] = true
            end
            :consumed
          end

          def containing_dictionary(name)
            @dictionaries.reverse_each do |dictionary|
              return dictionary if dictionary.key?(name)
            end
            nil
          end

          def lookup(name)
            value = containing_dictionary(name)&.fetch(name)
            # An unresolved assignment blocks older definitions. A built-in
            # such as /fill /fill load def can still use its typed operator.
            return if value == :unsupported && Eikogram::Ps::Model::Operators[name]

            value
          end

          def load_value
            key = pop
            value = lookup(key.value) if key.is_a?(Literals::Name)
            result(value || :unsupported)
          end

          # where returns the containing dictionary and true, or just false.
          def find_dictionary
            key = pop
            return result(:unsupported) unless key.is_a?(Literals::Name)

            dictionary = containing_dictionary(key.value)
            dictionary ||= @dictionaries.first if Eikogram::Ps::Model::Operators[key.value]
            push(dictionary) if dictionary
            push(!dictionary.nil?)
            :consumed
          end

          # PostScript name keys are strings. Store the access flag with the
          # entries so aliases and save/restore see the same permissions.
          def make_readonly
            return unless peek.is_a?(Hash)

            peek[:readonly] = true
            :consumed
          end

          def select_branch
            alternative = pop
            consequent = pop
            condition = pop
            return unless consequent.is_a?(Literals::Procedure) && alternative.is_a?(Literals::Procedure)

            case condition
            when true then consequent
            when false then alternative
            end
          end

          def resolve_name(name)
            case name
            when "bind" then bind_procedure
            when "array"
              result(pop_number == 6 ? Literals::ArrayLiteral.new(Array.new(6)) : nil)
            else result(:unsupported)
            end
          end

          # Cairo's cm builds a matrix from six numbers with 6 array astore.
          # As for currentmatrix, preserve the identity of the destination.
          def store_matrix
            destination = pop
            return invalidate_stack unless destination.is_a?(Literals::ArrayLiteral) && destination.length == 6

            entries = Array.new(6) { pop_number }.reverse
            return result(nil) if @invalid

            @matrices[destination] = Model::Matrix.new(*entries)
            result(destination)
          end

          def define_value(keyword)
            value = dictionary_value(pop)
            key = pop
            dictionary = keyword == "put" ? pop : @dictionaries.last
            return unless dictionary.is_a?(Hash) && key.is_a?(Literals::Name) && key.literal?
            return if dictionary[:readonly]

            dictionary[key.value] = value
            :consumed unless value == :unsupported
          end

          def dictionary_value(value)
            if value.is_a?(Literals::Dictionary)
              return value.entries.transform_values { |entry| dictionary_value(entry) }
            end

            value = value.value if value.is_a?(Literals::Number)
            return value if saved_value?(value) || value.is_a?(Hash) || value.is_a?(Literals::ArrayLiteral) ||
              value.is_a?(Literals::Procedure) || (value.is_a?(Numeric) && value.finite?)

            :unsupported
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
            :consumed if value && value != :unsupported
          end
        end
      end
    end
  end
end
