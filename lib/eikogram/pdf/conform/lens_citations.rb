# frozen_string_literal: true

require "lens_core"

module Eikogram
  module Pdf
    module Conform
      # Citations for the PDF conformance profiles: the international standard
      # each profile family is defined by.
      module LensCitations
        ISO_URI = "https://www.iso.org/obp/ui/#iso:std:iso:"
        ETSI_PADES_URI =
          "https://www.etsi.org/deliver/etsi_en/319100_319199/31914201/"

        STANDARDS = {
          pdf_a: ["#{ISO_URI}19005".freeze, "ISO 19005: PDF/A"].freeze,
          pdf_x: ["#{ISO_URI}15930".freeze, "ISO 15930: PDF/X"].freeze,
          pdf_ua: ["#{ISO_URI}14289".freeze, "ISO 14289: PDF/UA"].freeze,
          pdf_vt: ["#{ISO_URI}16612".freeze, "ISO 16612: PDF/VT"].freeze,
          wtpdf: ["https://pdfa.org/resource/wtpdf-1-0/",
                  "WTPDF 1.0: Well-Tagged PDF"].freeze,
          pades: [ETSI_PADES_URI, "ETSI EN 319 142-1: PAdES"].freeze,
          pdf_2: ["#{ISO_URI}32000".freeze, "ISO 32000-2: PDF 2.0"].freeze,
        }.freeze

        class << self
          # The citations for a rule set's profile name.
          def profile(rule_set_name)
            uri, label = STANDARDS.fetch(family(rule_set_name))
            [LensCore::Citation.new(uri: uri, label: label)].freeze
          end

          private

          def family(name)
            case name.to_s
            when /\APDF\/A/ then :pdf_a
            when /\APDF\/X/ then :pdf_x
            when /\APDF\/UA/ then :pdf_ua
            when /\APDF\/VT/ then :pdf_vt
            when /\AWTPDF\b/ then :wtpdf
            when /\A(PAdES|LTV)/ then :pades
            else :pdf_2
            end
          end
        end
      end
    end
  end
end
