# frozen_string_literal: true

require "pathname"

module Eikogram
  module Pdf
    module Conform
      # Dispatches a document to the profile's rule set (the built-in rule
      # sets of Eikogram::Pdf::Conformance) and adapts the result to the
      # lens_core diagnostics v1 report.
      module Validator
        # The profile families the lens dispatches. Profiles without
        # +default_level+ take no level.
        PROFILES = {
          pdf_a: { module: :PdfA, default_level: :a2b }.freeze,
          pdf_x: { module: :PdfX, default_level: :x4 }.freeze,
          pdf_ua: { module: :PdfUA, default_level: :ua1 }.freeze,
          pdf_vt: { module: :PdfVT, default_level: :vt1 }.freeze,
          pdf_2_af: { module: :Pdf2AF }.freeze,
          pades: { module: :Pades, default_level: :"B-B" }.freeze,
          ltv: { module: :Ltv }.freeze,
          tagged_pdf: { module: :TaggedPdf }.freeze,
          structure_elements: { module: :StructureElements }.freeze,
          pdf_a4_deep: { module: :PdfA4Deep }.freeze,
          pdf_ua2_deep: { module: :PdfUA2Deep }.freeze,
          pdf_ua_tagging_deep: { module: :PdfUATaggingDeep }.freeze,
          wtpdf: { module: :Wtpdf, default_level: :wt1a }.freeze,
        }.freeze

        class << self
          def call(input, profile:, level: nil, timestamp: nil)
            spec = PROFILES.fetch(profile) { raise unknown_profile(profile) }
            result = validate_profile(profile, spec, document_for(input), level)
            LensReport.call(result, timestamp: timestamp)
          end

          # The internal validation result (ValidationResult) for one profile.
          def check(input, profile:, level: nil)
            spec = PROFILES.fetch(profile) { raise unknown_profile(profile) }
            validate_profile(profile, spec, document_for(input), level)
          end

          private

          def validate_profile(profile, spec, document, level)
            validator = Conformance.const_get(spec.fetch(:module))
            default_level = spec[:default_level]

            unless default_level
              if level
                raise ArgumentError,
                      "profile #{profile.inspect} takes no level, " \
                      "got #{level.inspect}"
              end

              return validator.validate(document)
            end

            selected = level || default_level
            check_level(profile, validator, selected)
            validator.validate(document, level: selected)
          end

          def check_level(profile, validator, level)
            return unless validator.respond_to?(:profiles)

            levels = validator.profiles.keys
            return if levels.include?(level.to_sym)

            raise ArgumentError,
                  "unknown level #{level.inspect} for profile " \
                  "#{profile.inspect}; expected one of #{levels.join(', ')}"
          end

          def document_for(input)
            case input
            when Eikogram::Pdf::Document then input
            when Pathname then Eikogram::Pdf.parse(input.binread)
            else Eikogram::Pdf.parse(input.to_s)
            end
          end

          def unknown_profile(profile)
            ArgumentError.new(
              "unknown profile #{profile.inspect}; expected one of " \
              "#{PROFILES.keys.join(', ')}",
            )
          end
        end
      end
    end
  end
end
