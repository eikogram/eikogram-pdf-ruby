# frozen_string_literal: true

module Eikogram
  module Pdf
    class Document
      class Pages
        # /Resources is inherited as a whole. When a page already has
        # its own dictionary, keep its bindings and supply only missing
        # names registered by this builder and used on this page.
        module Resources
          def attach_resource(category, name, ref)
            root = pages_root
            root[:Resources] = with_resource(root.value[:Resources], category, name, ref)
            @registered ||= {}
            (@registered[category] ||= Set.new) << name
            ref
          end

          def register_xobject(page, name, ref)
            page[:Resources] = with_resource(resources_for(page), :XObject, name, ref)
          end

          # Builder counters restart on reopen. Reserve names in both
          # the tree and page-local dictionaries before allocating more.
          def resource_names(category)
            names = entries(pages_root.value[:Resources], category).keys.to_set
            each { |page| names.merge(entries(page.resources, category).keys) }
            names
          end

          def resources_for(page)
            resources = page.resources || {}
            return resources unless @registered

            root = pages_root.value[:Resources]
            return resources if resources.equal?(root)

            missing = missing_resources(resources, root)
            return resources if missing.empty?

            each_page_resource(page) do |category, name|
              ref = missing.delete([category, name])
              next unless ref

              resources = with_resource(resources, category, name, ref)
              break if missing.empty?
            end
            resources
          end

          def form_resources(canvas)
            resources = canvas.stream.value[:Resources] || {}
            root = pages_root.value[:Resources]
            each_canvas_resource(canvas) do |category, name|
              next if entries(resources, category).key?(name)

              ref = entries(root, category)[name]
              resources = with_resource(resources, category, name, ref) if ref
            end
            resources
          end

          private

          def dictionary(value)
            obj = document.resolve(value)
            obj = obj.value if obj.is_a?(Model::Cos::Dictionary)
            obj.is_a?(Hash) ? obj : {}
          end

          def entries(resources, category)
            dictionary(dictionary(resources)[category])
          end

          # Either level may be shared, directly or via an indirect reference.
          def with_resource(resources, category, name, ref)
            current = dictionary(resources)
            current.merge(category => dictionary(current[category]).merge(name => ref))
          end

          def missing_resources(resources, root)
            missing = {}
            @registered.each do |category, names|
              present = entries(resources, category)
              available = entries(root, category)
              names.each do |name|
                next if present.key?(name)

                missing[[category, name]] = available[name] if available.key?(name)
              end
            end
            missing
          end

          def each_canvas_resource(canvas)
            canvas.used_fonts.each_key { |name| yield :Font, name }
            canvas.used_xobjects.each_key { |name| yield :XObject, name }
          end

          def each_page_resource(page, &)
            canvas = page.canvas(create: false)
            each_canvas_resource(canvas, &) if canvas

            # Direct /Contents edits bypass Canvas. Read operators only when
            # newly registered names are still hidden, without rewriting bytes.
            content = page.decoded_content
            return unless content.include?("/")

            Content::Parser.parse(content, config: document.config).each_invocation do |op, args|
              next unless args.first.is_a?(Symbol)

              case op.name
              when "Tf" then yield :Font, args.first
              when "Do" then yield :XObject, args.first
              when "sh" then yield :Shading, args.first
              end
            end
          rescue ParseError, FilterError, ObjectReferenceError
            # Keep any bindings seen before a malformed operand or stream.
            nil
          end
        end
      end
    end
  end
end
