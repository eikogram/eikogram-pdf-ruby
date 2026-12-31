# frozen_string_literal: true

# rubocop:disable Metrics/BlockLength
module Eikogram
  module Pdf
    module Conformance
      module PdfUA
        module_function

        RULESET = RuleSet.build("PDF/UA-1") do |rs|
          rs.register(Rule.new(
                        id: "ua-1",
                        description: "StructTreeRoot required",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          next nil if doc.catalog[:StructTreeRoot]

                          Violation.new(
                            rule_id: "ua-1",
                            message: "PDF/UA requires /Catalog/StructTreeRoot",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-2",
                        description: "MarkInfo /Marked true required",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          mark = doc.catalog[:MarkInfo]
                          mark = doc.object(mark) if mark.is_a?(Eikogram::Pdf::Model::Reference)
                          next nil if mark && mark[:Marked] == true

                          Violation.new(
                            rule_id: "ua-2",
                            message: "PDF/UA requires /MarkInfo /Marked true",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-3",
                        description: "Document language required",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          next nil if doc.catalog[:Lang]

                          Violation.new(
                            rule_id: "ua-3",
                            message: "PDF/UA requires /Catalog/Lang",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-4",
                        description: "Reader requirements",
                        severity: :warning,
                        spec_clause: "ISO 14289-1 5",
                        check: ->(_doc) {}
                      ))

          rs.register(Rule.new(
                        id: "ua-5",
                        description: "Figures require Alt text",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          violations = []
                          walk_structure(doc) do |elem|
                            next unless elem[:S] == :Figure
                            next if elem[:Alt] || elem[:ActualText]

                            violations << Violation.new(
                              rule_id: "ua-5",
                              message: "Figure without Alt or ActualText",
                              object: "StructElem/Figure",
                              severity: :error,
                              spec_clause: "ISO 14289-1 7.1"
                            )
                          end
                          violations.empty? ? nil : violations
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-6",
                        description: "Heading levels must not skip",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          headings = []
                          walk_structure(doc) do |elem|
                            s = elem[:S]
                            next unless s&.to_s&.start_with?("H")

                            level = s.to_s[/H(\d+)/, 1]&.to_i
                            headings << level if level
                          end

                          prev = nil
                          headings.each do |level|
                            if prev && level > prev + 1
                              return Violation.new(
                                rule_id: "ua-6",
                                message: "Heading H#{level} skips from H#{prev}",
                                object: "StructElem/H#{level}",
                                severity: :error,
                                spec_clause: "ISO 14289-1 7.1"
                              )
                            end
                            prev = level
                          end
                          nil
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-7",
                        description: "Tables should have headers",
                        severity: :warning,
                        spec_clause: "ISO 14289-1 7.2",
                        check: ->(_doc) {}
                      ))

          rs.register(Rule.new(
                        id: "ua-8",
                        description: "Lists should have Lbl entries",
                        severity: :warning,
                        spec_clause: "ISO 14289-1 7.3",
                        check: ->(_doc) {}
                      ))
          rs.register(Rule.new(
                        id: "ua-9",
                        description: "Non-standard structure types need role mapping",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) { StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-9" } }
                      ))

          rs.register(Rule.new(
                        id: "ua-10",
                        description: "List elements must contain LI children",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.2",
                        check: ->(doc) { StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-10" } }
                      ))

          rs.register(Rule.new(
                        id: "ua-11",
                        description: "Table elements must contain TR children",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.2",
                        check: ->(doc) { StructureElements.validate(doc).violations.find { |v| v.rule_id == "ua-11" } }
                      ))

          rs.register(Rule.new(
                        id: "ua-12",
                        description: "XMP metadata stream required",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          next nil if XmpMetadata.text(doc)

                          Violation.new(
                            rule_id: "ua-12",
                            message: "PDF/UA requires /Catalog/Metadata XMP stream",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-13",
                        description: "ViewerPreferences DisplayDocTitle must be true",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          raw = doc.catalog.value[:ViewerPreferences]
                          vp = doc.resolve(raw)
                          vp = vp.value if vp.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)
                          next nil if vp.is_a?(::Hash) && vp[:DisplayDocTitle] == true

                          Violation.new(
                            rule_id: "ua-13",
                            message: "PDF/UA requires /ViewerPreferences /DisplayDocTitle true",
                            object: "Catalog",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-14",
                        description: "All fonts must be embedded",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.21.4.1",
                        check: ->(doc) {
                          vs = []
                          FontChecks.fonts(doc).each do |font|
                            next if font_embedded?(doc, font)

                            vs << Violation.new(
                              rule_id: "ua-14",
                              message: "Font /#{font.value[:BaseFont]} is not embedded",
                              object: "Font",
                              severity: :error,
                              spec_clause: "ISO 14289-1 7.21.4.1"
                            )
                          end
                          vs.empty? ? nil : vs
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-15",
                        description: "Content must be tagged or marked as an artifact",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          next nil unless ContentTagging.untagged_content?(doc)

                          Violation.new(
                            rule_id: "ua-15",
                            message: "page content is neither tagged nor marked as an artifact",
                            object: "Page",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-16",
                        description: "PDF/UA identification in XMP metadata",
                        severity: :error,
                        spec_clause: "ISO 14289-1 5",
                        check: ->(doc) {
                          text = XmpMetadata.text(doc)
                          part = XmpMetadata.property(text, "pdfuaid", "part")
                          next nil if part == "1"

                          Violation.new(
                            rule_id: "ua-16",
                            message: "PDF/UA-1 requires pdfuaid:part=1 in XMP metadata",
                            object: "Catalog/Metadata",
                            severity: :error,
                            spec_clause: "ISO 14289-1 5"
                          )
                        }
                      ))

          rs.register(Rule.new(
                        id: "ua-17",
                        description: "XMP metadata must contain dc:title",
                        severity: :error,
                        spec_clause: "ISO 14289-1 7.1",
                        check: ->(doc) {
                          text = XmpMetadata.text(doc)
                          next nil unless text
                          next nil if text.match?(/<dc:title[\s>\/]/)

                          Violation.new(
                            rule_id: "ua-17",
                            message: "XMP metadata must contain a dc:title entry",
                            object: "Catalog/Metadata",
                            severity: :error,
                            spec_clause: "ISO 14289-1 7.1"
                          )
                        }
                      ))
        end

        # Whether a font dictionary embeds its font program.
        def font_embedded?(document, font)
          value = font.value
          subtype = value[:Subtype]
          return true if subtype == :Type3

          if subtype == :Type0
            descendants = document.resolve(value[:DescendantFonts])
            descendants = descendants.value if descendants.respond_to?(:value)
            list = Array(descendants).filter_map { |d| document.resolve(d) }
            return !list.empty? && list.all? do |desc|
              desc.is_a?(Eikogram::Pdf::Model::Cos::Dictionary) && font_embedded?(document, desc)
            end
          end

          descriptor = document.resolve(value[:FontDescriptor])
          return false unless descriptor.is_a?(Eikogram::Pdf::Model::Cos::Dictionary)

          descriptor.value[:FontFile] || descriptor.value[:FontFile2] ||
            descriptor.value[:FontFile3]
        end

        # PDF/UA-2 (ISO 14289-2): the core structural and accessibility
        # rules, the UA-2 deep checks and the pdfuaid identification
        # schema.
        UA2 = RuleSet.build("PDF/UA-2") do |rs|
          PdfUA2::CORE.rules.each { |r| rs.register(r) }
          PdfUA2::ACCESSIBILITY.rules.each { |r| rs.register(r) }
          PdfUA2::UA2_ID.rules.each { |r| rs.register(r) }
          PdfUA2Deep::RULESET.rules.each { |r| rs.register(r) }
          PdfUATaggingDeep::RULESET.rules.each { |r| rs.register(r) }
        end

        LEVEL_RULESETS = { ua1: RULESET, ua2: UA2 }.freeze

        def profiles
          LEVEL_RULESETS.dup
        end

        def validate(document, level: :ua1)
          key = level.to_sym
          rs = LEVEL_RULESETS.fetch(key) do
            raise ArgumentError,
                  "unknown PDF/UA level #{level.inspect}; expected one of " \
                  "#{LEVEL_RULESETS.keys.join(', ')}"
          end
          rs.validate(document)
        end

        def walk_structure(document)
          root_ref = document.catalog[:StructTreeRoot]
          return unless root_ref

          root = if root_ref.is_a?(Eikogram::Pdf::Model::Reference)
                   document.object(root_ref)
                 else
                   root_ref
                 end
          return unless root

          children = root[:K]
          return unless children

          children = Array(children) unless children.is_a?(::Array)
          children.each do |child_ref|
            elem = if child_ref.is_a?(Eikogram::Pdf::Model::Reference)
                     document.object(child_ref)
                   else
                     child_ref
                   end
            next unless elem

            yield elem
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics/BlockLength
