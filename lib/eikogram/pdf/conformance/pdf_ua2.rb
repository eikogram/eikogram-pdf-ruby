# frozen_string_literal: true

# rubocop:disable Metrics/BlockLength
module Eikogram
  module Pdf
    module Conformance
      # Rule sets shared by PDF/UA-2 (ISO 14289-2) and WTPDF 1.0. The
      # WTPDF 1.0 Accessibility profile is the same requirement set as
      # PDF/UA-2 except for the identification schema (pdfd:conformsTo
      # instead of pdfuaid); WTPDF 1.0 Reuse drops the accessibility-only
      # rules (Figure alternate descriptions, math nesting, Private Use
      # Area text, optional-content names, annotation descriptions and
      # ViewerPreferences DisplayDocTitle).
      module PdfUA2
        STRUCTURE_NAMESPACES = Ractor.make_shareable([
          "http://iso.org/pdf/ssn",
          "http://iso.org/pdf2/ssn",
          "http://www.w3.org/1998/Math/MathML",
        ].freeze)
        PDF2_NAMESPACE = "http://iso.org/pdf2/ssn"
        TAB_VALUES = Ractor.make_shareable(%i[A W S].freeze)
        PROHIBITED_ANNOTATIONS = Ractor.make_shareable(%i[Sound Movie TrapNet].freeze)
        DESCRIBED_ANNOTATIONS = Ractor.make_shareable(%i[Stamp Ink RichMedia].freeze)
        WTPDF_ACCESSIBILITY_URI =
          "http://pdfa.org/declarations/wtpdf#accessibility1.0"
        WTPDF_REUSE_URI = "http://pdfa.org/declarations/wtpdf#reuse1.0"

        module_function

        # Structure elements reachable from a structure element.
        def structure_kids(document, element)
          kids = element[:K]
          kids = kids.value if kids.is_a?(Eikogram::Pdf::Model::PdfArray)
          kids = [kids] unless kids.is_a?(::Array)
          kids.filter_map do |kid|
            obj = document.resolve(kid)
            next nil unless obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
            next nil if obj.value[:Type] == :StructTreeRoot

            obj
          end
        end

        # Depth-first walk of the structure tree, yielding (element, parent).
        def walk_structure(document)
          return enum_for(:walk_structure, document) unless block_given?

          root = document.resolve(document.catalog[:StructTreeRoot])
          return unless root.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)

          seen = ::Set.new
          stack = structure_kids(document, root).reverse.map { |kid| [kid, nil] }
          until stack.empty?
            elem, parent = stack.pop
            next if seen.include?(elem.object_id)

            seen << elem.object_id
            yield elem, parent
            structure_kids(document, elem).reverse_each do |kid|
              stack << [kid, elem]
            end
          end
        end

        # Every structure element below +element+ (excluding itself).
        def descendants(document, element)
          out = []
          stack = structure_kids(document, element)
          seen = ::Set.new
          until stack.empty?
            elem = stack.pop
            next if seen.include?(elem.object_id)

            seen << elem.object_id
            out << elem
            stack.concat(structure_kids(document, elem))
          end
          out
        end

        # The root of the structure tree, or nil.
        def structure_root(document)
          root = document.resolve(catalog_value(document, :StructTreeRoot))
          root.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) ? root : nil
        end

        # A raw value of the document catalog (avoids the typed field
        # conversion).
        def catalog_value(document, key)
          catalog = document.catalog
          return nil unless catalog

          catalog.respond_to?(:value) ? catalog.value[key] : catalog[key]
        end

        # The URL of a structure element's namespace dictionary, or nil.
        def namespace_url(document, element)
          ns = element[:NS]
          return nil unless ns

          obj = document.resolve(ns)
          obj = obj.value if obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
          return nil unless obj.is_a?(::Hash)

          url = obj[:NS]
          url = Eikogram::Pdf::Model::Cos::TextString.decode(url) if url.is_a?(::String)
          url&.to_s
        end

        def role_map(document)
          root = structure_root(document)
          return {} unless root

          raw = document.resolve(root[:RoleMap])
          raw = raw.value if raw.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
          raw.is_a?(::Hash) ? raw : {}
        end

        def annotations(document)
          result = []
          document.pages.each do |page|
            list = document.resolve(page.value[:Annots])
            list = list.value if list.respond_to?(:value)
            next unless list.is_a?(::Array)

            list.each do |ref|
              obj = document.resolve(ref)
              result << obj if obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
            end
          end
          result
        end

        def annot_subtype?(annot, subtype)
          (annot.value[:Type] == :Annot && annot.value[:Subtype] == subtype) ||
            (annot.value[:Subtype] == subtype && annot.value[:Type].nil?)
        end

        def widget?(obj)
          obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) &&
            obj.value[:Subtype] == :Widget &&
            [nil, :Annot].include?(obj.value[:Type])
        end

        # Map annotation oid => immediate parent structure element, for
        # annotations referenced from the structure tree (directly or via
        # an object reference dictionary).
        def annotation_parents(document)
          parents = {}
          walk_structure(document) do |elem, _parent|
            static_kids(elem).each do |kid|
              obj = document.resolve(kid)
              if widget?(obj)
                parents[obj.oid] = elem
              elsif obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) &&
                  obj.value[:Type] == :OBJR
                obj_ref = document.resolve(obj.value[:Obj])
                parents[obj_ref.oid] = elem if widget?(obj_ref)
              end
            end
          end
          parents
        end

        # The raw /K entries (references and dictionaries) of an element.
        def static_kids(element)
          kids = element[:K]
          kids = kids.value if kids.is_a?(Eikogram::Pdf::Model::PdfArray)
          kids = [kids] unless kids.is_a?(::Array)
          kids
        end

        def viewer_preferences(document)
          vp = document.resolve(catalog_value(document, :ViewerPreferences))
          vp.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) ? vp.value : nil
        end

        def optional_content_configs(document)
          ocp = document.resolve(catalog_value(document, :OCProperties))
          return [] unless ocp.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)

          value = ocp.value
          configs = []
          default = document.resolve(value[:D])
          configs << default if default.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
          list = document.resolve(value[:Configs])
          list = list.value if list.respond_to?(:value)
          Array(list).each do |entry|
            obj = document.resolve(entry)
            configs << obj if obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
          end
          configs
        end

        def text_of(value)
          FontChecks.text_value(value)
        end

        def text_value?(value)
          !value.nil? && !value.to_s.empty?
        end

        def metadata_present?(document)
          !structure_root(document).nil? && !XmpMetadata.text(document).nil?
        end

        # -- CORE: structural requirements shared by PDF/UA-2 and both
        # WTPDF conformance levels (everything except the accessibility-only
        # requirements and the identification schema).
        CORE = RuleSet.build("PDF/UA-2-core") do |rs|
          rs.register(Rule.new(
                        id: "ua-1",
                        description: "StructTreeRoot required",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.1.1",
                        check: ->(doc) {
                          next nil if doc.catalog[:StructTreeRoot]

                          Violation.new(
                            rule_id: "ua-1",
                            message: "requires /Catalog/StructTreeRoot",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.2.1.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-2",
                        description: "MarkInfo /Marked true required",
                        severity: :error,
                        spec_clause: "ISO 14289-2 6.2.1",
                        check: ->(doc) {
                          mark = doc.resolve(doc.catalog[:MarkInfo])
                          mark = mark.value if mark.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
                          next nil if mark.is_a?(::Hash) && mark[:Marked] == true

                          Violation.new(
                            rule_id: "ua-2",
                            message: "requires /MarkInfo /Marked true",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-2 6.2.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-3",
                        description: "Document language required",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.4.4.1",
                        check: ->(doc) {
                          next nil if doc.catalog[:Lang]

                          Violation.new(
                            rule_id: "ua-3",
                            message: "requires /Catalog/Lang",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.4.4.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-6",
                        description: "Heading levels must not skip",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.12",
                        check: ->(doc) {
                          prev = nil
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            s = elem[:S]&.to_s
                            next unless s&.match?(/\AH[1-6]\z/)

                            level = s[1].to_i
                            if prev && level > prev + 1
                              return Violation.new(
                                rule_id: "ua-6",
                                message: "Heading H#{level} skips from H#{prev}",
                                object: "StructElem/H#{level}",
                                severity: :error,
                                spec_clause: "ISO 14289-2 8.2.5.12"
                              )
                            end
                            prev = level
                          end
                          nil
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-9",
                        description: "Non-standard structure types need role mapping",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.4",
                        check: ->(doc) {
                          StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-9" }
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-10",
                        description: "List elements must contain LI children",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.25",
                        check: ->(doc) {
                          StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-10" }
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua-11",
                        description: "Table elements must contain TR children",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.26",
                        check: ->(doc) {
                          StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-11" }
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-1",
                        description: "XMP metadata stream required",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.11.1",
                        check: ->(doc) {
                          next nil if XmpMetadata.text(doc)

                          Violation.new(
                            rule_id: "ua2-common-1",
                            message: "requires /Catalog/Metadata XMP stream",
                            object: "Catalog/Metadata",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.11.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-2",
                        description: "XMP metadata must contain dc:title",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.11.1",
                        check: ->(doc) {
                          text = XmpMetadata.text(doc)
                          next nil unless text
                          next nil if text.match?(/<dc:title[\s>\/]/)

                          Violation.new(
                            rule_id: "ua2-common-2",
                            message: "XMP metadata must contain a dc:title entry",
                            object: "Catalog/Metadata",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.11.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-3",
                        description: "StructTreeRoot must have a single Document child",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.2",
                        check: ->(doc) {
                          root = PdfUA2.structure_root(doc)
                          next nil unless root

                          kids = PdfUA2.structure_kids(doc, root)
                          types = kids.filter_map { |k| k[:S]&.to_sym }
                          next nil if types == [:Document]

                          Violation.new(
                            rule_id: "ua2-common-3",
                            message: "StructTreeRoot must contain a single Document element as its only child",
                            object: "StructTreeRoot",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.2.5.2"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-4",
                        description: "Document element must use the PDF 2.0 namespace",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.2",
                        check: ->(doc) {
                          root = PdfUA2.structure_root(doc)
                          next nil unless root

                          document = PdfUA2.structure_kids(doc, root)
                            .find { |k| k[:S]&.to_sym == :Document }
                          next nil unless document
                          next nil if PdfUA2.namespace_url(doc, document) == PDF2_NAMESPACE

                          Violation.new(
                            rule_id: "ua2-common-4",
                            message: "Document element namespace must be #{PDF2_NAMESPACE}",
                            object: "StructElem/Document",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.2.5.2"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-5",
                        description: "H structure type shall not be used",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.12",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]&.to_sym == :H

                            vs << Violation.new(
                              rule_id: "ua2-common-5",
                              message: "the H structure type shall not be used",
                              object: "StructElem/H",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.12"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-6",
                        description: "Note structure type shall not be used",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.14",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]&.to_sym == :Note

                            vs << Violation.new(
                              rule_id: "ua2-common-6",
                              message: "the Note structure type shall not be used",
                              object: "StructElem/Note",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.14"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-7",
                        description: "Structure element namespace must be a standard namespace",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.4",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]
                            next if elem[:NS].nil?

                            url = PdfUA2.namespace_url(doc, elem)
                            next if STRUCTURE_NAMESPACES.include?(url)

                            vs << Violation.new(
                              rule_id: "ua2-common-7",
                              message: "structure element namespace #{url.inspect} is not a standard namespace",
                              object: "StructElem/#{elem[:S]}",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.4"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-8",
                        description: "RoleMap must not contain a circular mapping",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.4",
                        check: ->(doc) {
                          map = PdfUA2.role_map(doc)
                          cycles = map.keys.select do |key|
                            seen = []
                            current = key
                            loop do
                              break false unless map.key?(current)
                              break true if seen.include?(current)

                              seen << current
                              current = map[current]
                            end
                          end
                          next nil if cycles.empty?

                          Violation.new(
                            rule_id: "ua2-common-8",
                            message: "circular RoleMap mapping at #{cycles.join(', ')}",
                            object: "StructTreeRoot/RoleMap",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.2.4"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-9",
                        description: "Standard structure types must not be role mapped",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.4",
                        check: ->(doc) {
                          map = PdfUA2.role_map(doc)
                          remapped = map.keys.select { |k| StructureElements.standard?(k) }
                          next nil if remapped.empty?

                          Violation.new(
                            rule_id: "ua2-common-9",
                            message: "standard structure types role mapped: #{remapped.join(', ')}",
                            object: "StructTreeRoot/RoleMap",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.2.4"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-10",
                        description: "XFA forms shall not be present",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.10.1",
                        check: ->(doc) {
                          acro = doc.resolve(doc.catalog[:AcroForm])
                          next nil unless acro.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
                          next nil unless acro.value[:XFA]

                          Violation.new(
                            rule_id: "ua2-common-10",
                            message: "XFA forms shall not be present",
                            object: "Catalog/AcroForm/XFA",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.10.1"
                          )
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-11",
                        description: "Pages with annotations require /Tabs",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.9.3",
                        check: ->(doc) {
                          vs = []
                          doc.pages.each do |page|
                            annots = doc.resolve(page.value[:Annots])
                            annots = annots.value if annots.respond_to?(:value)
                            next unless annots.is_a?(::Array) && !annots.empty?

                            tabs = page.value[:Tabs]
                            next if TAB_VALUES.include?(tabs&.to_sym)

                            vs << Violation.new(
                              rule_id: "ua2-common-11",
                              message: "page with annotations must declare /Tabs A, W or S",
                              object: "Page",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.9.3"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-12",
                        description: "Sound, Movie and TrapNet annotations are prohibited",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.9.2.4",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotations(doc).each do |annot|
                            subtype = annot.value[:Subtype]
                            next unless PROHIBITED_ANNOTATIONS.include?(subtype)

                            vs << Violation.new(
                              rule_id: "ua2-common-12",
                              message: "#{subtype} annotations are prohibited",
                              object: "Annot/#{subtype}",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.9.2.4"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-13",
                        description: "Table header cells must be associated with data cells",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.26",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]&.to_sym == :Table

                            cells = PdfUA2.descendants(doc, elem)
                            headers = cells.select { |c| c[:S]&.to_sym == :TH }
                            next if headers.empty?

                            scoped = headers.all? { |h| PdfUA2.text_value?(h[:Scope]) }
                            linked = cells.any? { |c| PdfUA2.text_value?(c[:Headers]) }
                            next if scoped || linked

                            vs << Violation.new(
                              rule_id: "ua2-common-13",
                              message: "table header cells lack Scope or Headers association",
                              object: "StructElem/Table",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.26"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-14",
                        description: "Widget annotations must be enclosed by Form elements",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.10.1",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotation_parents(doc).each do |oid, parent|
                            next if parent[:S]&.to_sym == :Form

                            vs << Violation.new(
                              rule_id: "ua2-common-14",
                              message: "widget annotation #{oid} is not enclosed in a Form structure element",
                              object: "Annot/Widget",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.10.1"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-15",
                        description: "Form elements must contain at most one widget annotation",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.10.1",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotation_parents(doc)
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]&.to_sym == :Form

                            count = PdfUA2.static_kids(elem).count do |kid|
                              obj = doc.resolve(kid)
                              if PdfUA2.widget?(obj)
                                true
                              elsif obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) &&
                                    obj.value[:Type] == :OBJR
                                PdfUA2.widget?(doc.resolve(obj.value[:Obj]))
                              end
                            end
                            next if count <= 1

                            vs << Violation.new(
                              rule_id: "ua2-common-15",
                              message: "Form element contains #{count} widget annotations",
                              object: "StructElem/Form",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.10.1"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-16",
                        description: "Widget annotations with actions need /Contents",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.10.2",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotations(doc).each do |annot|
                            next unless PdfUA2.widget?(annot)
                            next unless annot.value[:AA]
                            next if PdfUA2.text_value?(annot.value[:Contents])

                            vs << Violation.new(
                              rule_id: "ua2-common-16",
                              message: "widget annotation with /AA requires /Contents",
                              object: "Annot/Widget",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.10.2"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-17",
                        description: "All fonts must carry a ToUnicode CMap",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.4.5.8",
                        check: ->(doc) {
                          vs = []
                          FontChecks.fonts(doc).each do |font|
                            next if font.value[:ToUnicode]

                            vs << Violation.new(
                              rule_id: "ua2-common-17",
                              message: "Font /#{font.value[:BaseFont]} lacks a /ToUnicode CMap",
                              object: "Font",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.4.5.8"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-common-18",
                        description: "Caption must be the first or last child of its parent",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.27",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, parent|
                            next unless elem[:S]&.to_sym == :Caption
                            next unless parent

                            siblings = PdfUA2.structure_kids(doc, parent)
                            index = siblings.index { |s| s.oid == elem.oid }
                            next if [0, siblings.length - 1].include?(index)

                            vs << Violation.new(
                              rule_id: "ua2-common-18",
                              message: "Caption must be the first or last child of its parent",
                              object: "StructElem/Caption",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.27"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
        end

        # -- ACCESSIBILITY: rules PDF/UA-2 and WTPDF Accessibility require
        # that WTPDF Reuse relaxes.
        ACCESSIBILITY = RuleSet.build("PDF/UA-2-accessibility") do |rs|
          rs.register(Rule.new(
                        id: "ua-5",
                        description: "Figures require Alt or ActualText",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.28",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, _parent|
                            next unless elem[:S]&.to_sym == :Figure
                            next if PdfUA2.text_value?(elem[:Alt]) ||
                                    PdfUA2.text_value?(elem[:ActualText])

                            vs << Violation.new(
                              rule_id: "ua-5",
                              message: "Figure without Alt or ActualText",
                              object: "StructElem/Figure",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.28"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-math-1",
                        description: "math structure type must be a child of Formula",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.2.5.29",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.walk_structure(doc) do |elem, parent|
                            next unless elem[:S].to_s.downcase == "math"

                            parent_type = parent && parent[:S].to_s.downcase
                            next if %w[formula math].include?(parent_type)

                            vs << Violation.new(
                              rule_id: "ua2-math-1",
                              message: "math structure type must occur only as a child of Formula",
                              object: "StructElem/math",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.2.5.29"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-pua-1",
                        description: "ActualText must not contain Private Use Area values",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.4.3",
                        check: ->(doc) {
                          PdfUA2.attribute_text_violations(doc, :ActualText, "ua2-pua-1")
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-pua-2",
                        description: "Alt must not contain Private Use Area values",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.4.3",
                        check: ->(doc) {
                          PdfUA2.attribute_text_violations(doc, :Alt, "ua2-pua-2")
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-oc-1",
                        description: "Optional content configurations must have a Name",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.7.1",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.optional_content_configs(doc).each do |config|
                            next if PdfUA2.text_value?(config.value[:Name])

                            vs << Violation.new(
                              rule_id: "ua2-oc-1",
                              message: "optional content configuration missing /Name",
                              object: "OCConfig",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.7.1"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-oc-2",
                        description: "Optional content configurations must not carry AS",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.7.2",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.optional_content_configs(doc).each do |config|
                            next unless config.value[:AS]

                            vs << Violation.new(
                              rule_id: "ua2-oc-2",
                              message: "optional content configuration must not contain /AS",
                              object: "OCConfig",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.7.2"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-annot-1",
                        description: "Markup annotation RC and Contents must be textually equivalent",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.9.2.3",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotations(doc).each do |annot|
                            next unless annot.value[:RC] && annot.value[:Contents]

                            rc = PdfUA2.plain_text(annot.value[:RC])
                            contents = PdfUA2.plain_text(annot.value[:Contents])
                            next if rc == contents

                            vs << Violation.new(
                              rule_id: "ua2-annot-1",
                              message: "markup annotation /RC and /Contents differ",
                              object: "Annot/#{annot.value[:Subtype]}",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.9.2.3"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-annot-2",
                        description: "Stamp, Ink, 3D and RichMedia annotations need descriptions",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.9.2.4",
                        check: ->(doc) {
                          vs = []
                          PdfUA2.annotations(doc).each do |annot|
                            subtype = annot.value[:Subtype]
                            next unless DESCRIBED_ANNOTATIONS.include?(subtype) || subtype == :"3D"

                            has_contents = PdfUA2.text_value?(annot.value[:Contents])
                            next if has_contents
                            next if subtype == :Stamp && PdfUA2.text_value?(annot.value[:Name])

                            vs << Violation.new(
                              rule_id: "ua2-annot-2",
                              message: "#{subtype} annotation missing /Contents description",
                              object: "Annot/#{subtype}",
                              severity: :error,
                              spec_clause: "ISO 14289-2 8.9.2.4"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))
          rs.register(Rule.new(
                        id: "ua2-vp-1",
                        description: "ViewerPreferences DisplayDocTitle must be true",
                        severity: :error,
                        spec_clause: "ISO 14289-2 8.11.2",
                        check: ->(doc) {
                          vp = PdfUA2.viewer_preferences(doc)
                          next nil if vp && vp[:DisplayDocTitle] == true

                          Violation.new(
                            rule_id: "ua2-vp-1",
                            message: "ViewerPreferences /DisplayDocTitle true is required",
                            object: "Catalog/ViewerPreferences",
                            severity: :error,
                            spec_clause: "ISO 14289-2 8.11.2"
                          )
                        }
                      ))
        end

        # -- IDENTIFICATION: the conformance declaration each profile requires.
        UA2_ID = RuleSet.build("PDF/UA-2-identification") do |rs|
          rs.register(Rule.new(
                        id: "ua2-id-1",
                        description: "PDF/UA-2 identification in XMP metadata",
                        severity: :error,
                        spec_clause: "ISO 14289-2 5",
                        check: ->(doc) {
                          text = XmpMetadata.text(doc)
                          part = XmpMetadata.property(text, "pdfuaid", "part")
                          rev = XmpMetadata.property(text, "pdfuaid", "rev")
                          next nil if part == "2" && rev == "2024"

                          Violation.new(
                            rule_id: "ua2-id-1",
                            message: "PDF/UA-2 requires pdfuaid:part=2 and pdfuaid:rev=2024 in XMP metadata",
                            object: "Catalog/Metadata",
                            severity: :error,
                            spec_clause: "ISO 14289-2 5"
                          )
                        }
                      ))
        end

        def declaration_rule(id, uri, clause)
          Rule.new(
            id: id,
            description: "WTPDF declaration in XMP metadata",
            severity: :error,
            spec_clause: clause,
            check: ->(doc) {
              text = XmpMetadata.text(doc)
              next nil if text&.include?(uri)

              Violation.new(
                rule_id: id,
                message: "XMP metadata must declare #{uri}",
                object: "Catalog/Metadata",
                severity: :error,
                spec_clause: clause
              )
            }
          )
        end

        WT1A_DECLARATION = RuleSet.build("WTPDF-1.0-accessibility-declaration") do |rs|
          rs.register(declaration_rule("wtpdf-decl-1", WTPDF_ACCESSIBILITY_URI,
                                       "WTPDF 1.0 6.1.3"))
        end

        WT1R_DECLARATION = RuleSet.build("WTPDF-1.0-reuse-declaration") do |rs|
          rs.register(declaration_rule("wtpdf-decl-2", WTPDF_REUSE_URI,
                                       "WTPDF 1.0 6.1.2"))
        end

        # Collect documents' Alt or ActualText attributes holding PUA values.
        def attribute_text_violations(document, attribute, rule_id)
          vs = []
          document.each_indirect_object do |obj|
            next unless obj.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)

            raw = obj.value[attribute]
            next unless raw.is_a?(::String)
            next unless FontChecks.private_use?(text_of(raw))

            vs << Violation.new(
              rule_id: rule_id,
              message: "/#{attribute} contains Private Use Area values",
              object: "Object/#{obj.oid}",
              severity: :error,
              spec_clause: "ISO 14289-2 8.4.3"
            )
          end
          vs.empty? ? nil : vs
        end

        # Plain text of an XHTML-ish RC or a PDF text string.
        def plain_text(raw)
          text = text_of(raw).gsub(/<[^>]*>/, "")
            .gsub("&lt;", "<").gsub("&gt;", ">").gsub("&amp;", "&")
          text.gsub(/\s+/, " ").strip
        end
      end
    end
  end
end

# rubocop:enable Metrics/BlockLength
