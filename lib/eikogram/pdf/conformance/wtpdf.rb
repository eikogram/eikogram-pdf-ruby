# frozen_string_literal: true

module Eikogram
  module Pdf
    module Conformance
      # WTPDF 1.0 (Well-Tagged PDF) conformance profiles:
      #
      #   wt1a: WTPDF 1.0 Accessibility — PDF/UA-2's requirement set with
      #         the WTPDF declaration in place of the PDF/UA
      #         identification schema.
      #   wt1r: WTPDF 1.0 Reuse — wt1a without the accessibility-only
      #         rules (Figure alternate descriptions, math nesting, PUA
      #         text, optional content names, annotation descriptions and
      #         ViewerPreferences DisplayDocTitle).
      module Wtpdf
        module_function

        WT1A = RuleSet.build("WTPDF 1.0 Accessibility") do |rs|
          PdfUA2::CORE.rules.each { |r| rs.register(r) }
          PdfUA2::ACCESSIBILITY.rules.each { |r| rs.register(r) }
          PdfUA2::WT1A_DECLARATION.rules.each { |r| rs.register(r) }
          PdfUA2Deep::RULESET.rules.each { |r| rs.register(r) }
          PdfUATaggingDeep::RULESET.rules.each { |r| rs.register(r) }
        end

        WT1R = RuleSet.build("WTPDF 1.0 Reuse") do |rs|
          PdfUA2::CORE.rules.each { |r| rs.register(r) }
          PdfUA2::WT1R_DECLARATION.rules.each { |r| rs.register(r) }
          PdfUA2Deep::RULESET.rules.each { |r| rs.register(r) }
          PdfUATaggingDeep::RULESET.rules.each { |r| rs.register(r) }
        end

        LEVEL_RULESETS = { wt1a: WT1A, wt1r: WT1R }.freeze

        def profiles
          LEVEL_RULESETS.dup
        end

        def validate(document, level: :wt1a)
          key = level.to_sym
          rs = LEVEL_RULESETS.fetch(key) do
            raise ArgumentError,
                  "unknown WTPDF level #{level.inspect}; expected one of " \
                  "#{LEVEL_RULESETS.keys.join(', ')}"
          end
          rs.validate(document)
        end
      end
    end
  end
end
