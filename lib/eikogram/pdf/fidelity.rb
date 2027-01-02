# frozen_string_literal: true

module Eikogram
  module Pdf
    # A page's lossiness ledger. Resource paths are PDF names from the
    # page through enclosing forms and patterns, so local /F1s stay distinct.
    # Selections are sets, while clips and unsupported operators are events
    # in drawing order (byte offsets are local to the containing stream).
    class Fidelity < Content::Processor
      autoload :Type3Glyphs, "eikogram/pdf/fidelity/type3_glyphs"
      include Type3Glyphs

      private_constant :Type3Glyphs

      DEVICE_SPACES = { gray: :DeviceGray, rgb: :DeviceRGB, cmyk: :DeviceCMYK }.freeze
      DEFAULT_SPACES = { DeviceGray: :DefaultGray, DeviceRGB: :DefaultRGB, DeviceCMYK: :DefaultCMYK }.freeze
      private_constant :DEVICE_SPACES, :DEFAULT_SPACES

      def self.for_page(page)
        new(page).process(page.decoded_content(separate_streams: true)).inventory
      end

      def initialize(page)
        super(config: page.document&.config || Configuration.new, document: page.document, resources: page.resources)
        @font_inventory = Task::FontInventory.new(document)
        @space_inventory = Task::ColorSpaceInventory.new(document)
        @glyph_encodings = {}.compare_by_identity
        @scope = []
        @fonts = Set.new
        @spaces = Set.new
        @groups = Set.new
        @clips = []
        @unsupported = []
        group = transparency_group(page.group)
        begin_transparency_group(group, graphics_state) if group
      end

      def inventory
        Ractor.make_shareable(
          { fonts: sorted(@fonts), color_spaces: sorted(@spaces), transparency_groups: sorted(@groups),
            clipping_paths: @clips.dup, unsupported_operators: @unsupported.dup }
        )
      end

      def unsupported_operator(warning)
        @unsupported << { resource: @scope, operator: warning.operator, offset: warning.offset }
      end

      def update_text_state(**overrides)
        super
        name = overrides[:font_name]
        return unless name

        # Tf binds the font before a form can replace the resource dictionary.
        font = dictionary(resource(:Font, name))
        record_font([*@scope, name], font)
        @graphics_state = @graphics_state.with(font: [font, @graphics_state.text_state.font_size].freeze) if font
      end

      # All clipping glyphs in one text object form a single intersection at ET.
      def begin_text
        @text_runs = []
      end

      def show_text(string)
        show_text_array([string])
      end

      def show_text_array(items)
        state = graphics_state.text_state
        font = graphics_state.font&.first || dictionary(resource(:Font, state.font_name))
        return show_type3_glyphs(font, state, items) if font && plain(font[:Subtype]) == :Type3

        # Record this run at its original matrix, but carry its advance
        # into later showing operators, even across a change of font.
        advance_text(font, state, items)
        return unless items.any? { |item| item.is_a?(String) && !item.empty? }

        mode = state.rendering_mode
        record_initial_color(fill: [0, 2, 4, 6].include?(mode), stroke: [1, 2, 5, 6].include?(mode))
        return unless @text_runs && mode.between?(4, 7)

        # Character codes are arbitrary bytes. Keep TJ adjustments between
        # the hex strings so a change in glyph placement remains visible.
        codes = items.map { |item| item.is_a?(String) ? item.unpack1("H*") : item }
        @text_runs << state.to_h.except(:line_matrix, :leading).merge(
          text_matrix: state.text_matrix.to_a, ctm: graphics_state.ctm.to_a, items: codes
        )
      end

      def end_text
        if @text_runs && !@text_runs.empty?
          @clips << { resource: @scope, rule: :nonzero, kind: :text, runs: @text_runs }
        end
        @text_runs = nil
      end

      def update_graphics_state(**overrides)
        previous = graphics_state
        super
        record_color(overrides[:fill_color], previous.fill_color) if overrides[:fill_color]
        record_color(overrides[:stroke_color], previous.stroke_color) if overrides[:stroke_color]
        record_clip(overrides[:clip_path].last) if overrides[:clip_path]
        record_font(@scope, overrides[:font].first) if overrides[:font]
        @applied_mask = overrides[:soft_mask] if overrides.key?(:soft_mask)
      end

      def paint_path(fill:, stroke:, **)
        record_initial_color(fill: fill, stroke: stroke)
      end

      def apply_extgstate(name)
        in_resource(name) do
          # Walk only a newly selected mask, after the processor has finished
          # applying gs, so form depth and decode errors propagate normally.
          @applied_mask = nil
          super
          record_mask(@applied_mask) if @applied_mask
        end
      end

      def paint_xobject(name)
        in_resource(name) { super }
      end

      def begin_transparency_group(group, _state)
        @groups << { resource: @scope, kind: :Group, isolated: group.isolated, knockout: group.knockout,
                     color_space: record_space(group.color_space) }
      end

      def draw_image(image, _state)
        fields = dictionary(image)
        record_initial_color(fill: true, stroke: false) if plain(fields[:ImageMask]) == true
        record_space(fields[:ColorSpace])
        mask = dictionary(fields[:SMask])
        return unless mask

        @groups << { resource: @scope, kind: :SMask, subtype: :Image }
        record_space(mask[:ColorSpace])
      end

      def inline_image(image)
        record_initial_color(fill: true, stroke: false) if image.image_mask?
        record_space(image.color_space)
      end

      def draw_shading(shading, _state)
        record_space(shading.value[:ColorSpace])
      end

      private

      # A tiling cell inherits the state at entry to its parent stream
      # (including a containing form's matrix), before any local cm or Tr.
      def walk(io_or_string)
        previous = @stream_start
        @stream_start = graphics_state
        super
      ensure
        @stream_start = previous
      end

      def sorted(entries)
        entries.sort_by { |entry| [entry.fetch(:resource, []).map(&:to_s), entry.values.map(&:to_s)] }
      end

      def in_resource(*names)
        previous = @scope
        previous_runs = @text_runs
        @scope = [*previous, *names]
        @text_runs = nil
        yield
      ensure
        @scope = previous
        @text_runs = previous_runs
      end

      def resource(category, name)
        fields = dictionary(resources) || {}
        table = dictionary(fields[category]) || {}
        table[name]
      end

      def record_font(path, font)
        entry = @font_inventory.describe_font(font)
        @fonts << entry.to_h.except(:page_indices).compact.merge(resource: path)
      end

      def advance_text(font, state, items)
        # Only simple fonts index /Widths by single-byte character codes.
        simple = font && plain(font[:Subtype]) != :Type0
        distance = items.sum do |item|
          next -item * state.font_size / 1000.0 if item.is_a?(Numeric)
          next 0 unless simple && item.is_a?(String)

          item.each_byte.sum { |code| glyph_advance(font, code, state, 0.001) }
        end
        return if distance.zero?

        shift = if vertical_writing?(font)
                  Model::Matrix.translate(0, distance)
                else
                  Model::Matrix.translate(distance * state.horizontal_scaling / 100.0, 0)
                end
        update_text_state(text_matrix: state.text_matrix * shift)
      end

      def glyph_advance(font, code, state, unit)
        widths = plain(font[:Widths])
        first = plain(font[:FirstChar])
        width = plain(widths[code - first]) if widths.is_a?(Array) && first.is_a?(Integer) && code >= first
        spacing = state.char_spacing + (code == 32 ? state.word_spacing : 0)
        width.is_a?(Numeric) ? (width * unit * state.font_size) + spacing : spacing
      end

      def vertical_writing?(font)
        return false unless font && plain(font[:Subtype]) == :Type0

        encoding = plain(font[:Encoding])
        return encoding == :V || encoding.to_s.end_with?("-V") if encoding.is_a?(Symbol)

        encoding.is_a?(Hash) && plain(encoding[:WMode]) == 1
      end

      # A nil colour slot still uses the initial DeviceGray space. Only
      # count it when the corresponding side actually paints.
      def record_initial_color(fill:, stroke:)
        return unless (fill && graphics_state.fill_color.nil?) || (stroke && graphics_state.stroke_color.nil?)

        record_space(:DeviceGray)
      end

      def record_color(color, previous)
        kind, value = color
        case kind
        when :color_space then record_space(value)
        when :components, :components_n
          if kind == :components_n && value.last.is_a?(Symbol)
            record_pattern(value)
          elsif previous.nil?
            record_space(:DeviceGray)
          end
        else record_space(DEVICE_SPACES[kind])
        end
      end

      # In scn/SCN the pattern name follows any base colour components.
      # Walk one cell per selection, using the form walk's resource scope,
      # graphics state, recursion guard and aggregate decoded byte limit.
      def record_pattern(operands)
        name = operands.last
        pattern = resolve(resource(:Pattern, name))
        fields = dictionary(pattern)
        return unless fields

        type = plain(fields[:PatternType])
        return unless type.is_a?(Integer)

        in_resource(name) do
          @spaces << { resource: @scope, family: :Pattern, pattern_type: type }
          case type
          when 1 then paint_form(name, pattern, fields, initial_state: cell_state(fields, operands))
          when 2
            shading = typed_shading(resolve(fields[:Shading]))
            draw_shading(shading, graphics_state) if shading
          end
        end
      end

      # An uncoloured cell is a stencil. Both fill and stroke use the
      # components supplied before the pattern name in scn or SCN.
      def cell_state(fields, operands)
        return @stream_start unless plain(fields[:PaintType]) == 2

        color = [:components, operands[0...-1].freeze].freeze
        @stream_start.with(fill_color: color, stroke_color: color)
      end

      def record_space(value)
        space = plain(value)
        return unless space.is_a?(Symbol) || space.is_a?(Array)

        if space.is_a?(Symbol)
          name = DEFAULT_SPACES.fetch(space, space)
          definition = resource(:ColorSpace, name)
        end
        entry = @space_inventory.describe(definition && name, definition || space)
        fields = entry.to_h.except(:name, :page_indices).compact
        fields[:resource] = [*@scope, name] if definition
        @spaces << fields
        entry.family
      end

      def record_mask(mask)
        subtype = plain(mask[:S])
        @groups << { resource: @scope, kind: :SMask, subtype: subtype.is_a?(Symbol) ? subtype : nil }
        form = resolve(mask[:G])
        fields = dictionary(form)
        paint_form(@scope.last, form, fields) if fields
      end

      def record_clip(clip)
        path = clip[:path].map { |op, operands, matrix| [op, operands, matrix.to_a] }
        @clips << { resource: @scope, rule: clip[:rule], path: path }
      end
    end
  end
end
