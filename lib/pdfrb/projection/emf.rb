# frozen_string_literal: true

module Eikogram
  module Pdf
    module Projection
      # Draw a parsed Eikogram::Emf::Model::Metafile in device coordinates.
      # One device unit is one point unless the caller supplies a scale.
      class Emf < Base
        Projection.require_optional("eikogram-emf")

        autoload :Path, "pdfrb/projection/emf/path"
        autoload :Text, "pdfrb/projection/emf/text"
        autoload :DeviceContext, "pdfrb/projection/emf/device_context"
        include Text

        Records = Eikogram::Emf::Emr::Binary::Records
        UnsupportedRecord = Data.define(:type_id, :offset)
        attr_reader :warnings

        def initialize(model, scale: 1)
          @bounds = model.header.bounds
          super(bbox: [@bounds.left, @bounds.top, @bounds.right, @bounds.bottom], scale: scale)
          @warnings = []
          @dc = DeviceContext.new
          @saved = []
          @objects = DeviceContext.stock_objects
          model.records.each do |record|
            @record = record
            project(record.wire)
          end
          @record = nil
          @warnings.freeze
        end

        private

        def unsupported
          @warnings << UnsupportedRecord.new(@record.type_id.to_i, @record.offset)
          nil
        end

        def project(wire)
          case wire
          when Records::Eof then nil
          when Records::SaveDc then @saved << @dc.dup
          when Records::RestoreDc then restore(wire.saved_dc.to_i)
          when Records::CreatePen, Records::ExtCreatePen
            @objects[wire.ih_pen.to_i] = DeviceContext.pen(wire) || unsupported
          when Records::CreateBrushIndirect
            @objects[wire.ih_brush.to_i] = DeviceContext.brush(wire) || unsupported
          when Records::CreateFontIndirectW
            @objects[wire.ih_object.to_i] = font_for(wire.elw)
          when Records::SelectObject then @dc.select(@objects[wire.ih_object.to_i]) || unsupported
          when Records::DeleteObject
            handle = wire.ih_object.to_i
            @objects.delete(handle) if handle.nobits?(0x80000000) # Stock objects are permanent.
          when Records::SetPolyFillMode then @dc.rule = wire.poly_fill_mode == 2 ? :nonzero : :even_odd
          when Records::SetMiterLimit then @dc.miter_limit = wire.miter_limit.to_f
          when Records::SetTextColor then @dc.text_color = DeviceContext.rgb(wire.color)
          when Records::SetBkColor then @dc.background = DeviceContext.rgb(wire.color)
          when Records::SetBkMode then @dc.opaque = wire.bk_mode == 2
          when Records::SetTextAlign then @dc.align = wire.text_align_mode.to_i
          when Records::ExtTextOutA, Records::ExtTextOutW then draw_text(wire)
          else
            project_path(wire) unless @dc.map(wire)
          end
        end

        def restore(level)
          index = level.negative? ? @saved.size + level : level - 1
          return unsupported unless index.between?(0, @saved.size - 1)

          @dc = @saved.slice!(index..).first
        end

        def project_path(wire)
          case wire
          when Records::BeginPath
            @path = nil
            @building = Path.new
          when Records::EndPath
            @path = @building
            @building = nil
          when Records::AbortPath then @path = @building = nil
          when Records::FillPath, Records::StrokePath, Records::StrokeAndFillPath
            paint(@path, fill: !wire.is_a?(Records::StrokePath), stroke: !wire.is_a?(Records::FillPath))
            @path = nil
          when Records::SelectClipPath
            clip(@path, wire.region_mode.to_i, @dc.rule)
            @path = nil
          when Records::IntersectClipRect
            clip(Path.rectangle(wire.rcl_clip, @dc.transform), 1, :nonzero)
          when Records::ExcludeClipRect
            outside = Path.rectangle(@bounds, Model::Matrix.identity)
            clip(outside.rectangle(wire.rcl_clip, @dc.transform), 1, :even_odd)
          when Records::ExtSelectClipRgn then clip_region(wire)
          else
            geometry(wire)
          end
        end

        def geometry(wire)
          path = @building || Path.new
          mode = path.append(wire, @dc)
          return unsupported unless mode
          return if @building || mode == :move

          paint(path, fill: mode == :closed, stroke: true)
        end

        def clip_region(wire)
          if wire.cb_rgn_data.zero?
            return unsupported unless wire.dw_mode == 5

            @dc.clips = []
          else
            region = Path.new
            wire.rgn_data.rectangles.each { |rect| region.rectangle(rect, Model::Matrix.identity) }
            clip(region, wire.dw_mode.to_i, :nonzero)
          end
        end

        # EMF regions can replace a clip (RGN_COPY) or intersect it (RGN_AND).
        # Keep device-space paths so later changes of CTM do not move the clip.
        def clip(path, mode, rule)
          return unsupported unless path && [1, 5].include?(mode)

          previous = mode == 5 ? [] : @dc.clips
          @dc.clips = previous + [[path, rule]]
        end

        def drawing(transform)
          canvas.save_graphics_state do
            @dc.clips.each do |path, rule|
              path.draw(canvas, Model::Matrix.identity)
              rule == :even_odd ? canvas.clip_even_odd : canvas.clip
            end
            canvas.concat(*transform.to_a) unless transform.identity?
            yield
          end
        end

        def paint(path, fill:, stroke:)
          close = fill && stroke
          fill &&= @dc.brush.color
          stroke &&= @dc.pen.color
          return unless path && (fill || stroke)

          # Cosmetic widths and dashes are in device units. Map only the
          # geometry so nonuniform scaling and shear cannot distort the pen.
          transform = stroke && @dc.pen.cosmetic? ? Model::Matrix.identity : path.transform
          drawing(transform) do
            @dc.apply_pen(canvas) if stroke
            canvas.fill_color(fill) if fill
            path.draw(canvas, transform, close: close)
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
