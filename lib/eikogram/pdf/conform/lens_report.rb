# frozen_string_literal: true

begin
  require "lens_core"
rescue LoadError => e
  raise Eikogram::Pdf::Conform::Error,
        "Eikogram::Pdf.validate requires lens_core: #{e.message}"
end

module Eikogram
  module Pdf
    module Conform
      # Adapts the internal validation result to LensCore diagnostics v1.
      module LensReport
        # The report keeps the producer identity of the lens as first
        # shipped, so reports do not change when it moved into eikogram-pdf.
        PRODUCER = "eikogram-pdf-conform"
        REQUIREMENT_PREFIX = "pdf."

        class << self
          def call(validation_result, timestamp: nil)
            citations = LensCitations.profile(validation_result.profile)
            LensCore::Report.new(
              producer: LensCore::Producer.new(
                name: PRODUCER, version: VERSION,
              ),
              profile: LensCore::Profile.new(
                id: profile_id(validation_result.profile), citations: citations,
              ),
              valid: validation_result.passed?, timestamp: timestamp,
              diagnostics: validation_result.violations.map do |violation|
                convert(violation, citations)
              end
            )
          end

          # "PDF/A-2" -> "pdf-a-2", "PDF 2.0 AF" -> "pdf-2-0-af".
          def profile_id(name)
            name.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
          end

          private

          def convert(violation, citations)
            LensCore::Diagnostic.new(
              severity: severity(violation.severity),
              kind: violation.rule_id,
              requirement_id: "#{REQUIREMENT_PREFIX}#{violation.rule_id}",
              message: utf8(violation.message),
              citations: citations,
              context: context(violation),
            )
          end

          def severity(value)
            case value
            when :error then "error"
            when :warning then "warning"
            else "info"
            end
          end

          def context(violation)
            {
              "rule_id" => violation.rule_id,
              "spec_clause" => violation.spec_clause,
              "object" => violation.object&.to_s,
            }.compact
          end

          def utf8(value)
            value.to_s.dup.force_encoding(Encoding::UTF_8).scrub
          end
        end
      end
    end
  end
end
