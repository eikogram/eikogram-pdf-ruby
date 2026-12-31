# frozen_string_literal: true

require "pathname"

module Eikogram
  module Pdf
    # The PDF conformance lens: the PDF-based conformance profiles (PDF/A,
    # PDF/X, PDF/UA, PDF/VT, PDF 2.0 AF, PAdES, LTV, Tagged PDF and structure
    # elements) over the typed Eikogram::Pdf model, rendered as lens_core
    # diagnostics v1.
    #
    # The lens is a read-only view over the PDF model: it accepts a parsed
    # +Eikogram::Pdf::Document+ or PDF bytes and runs the profile's rule set
    # (Eikogram::Pdf::Conformance) against it; it never modifies the
    # document.
    module Conform
      # Raised when the lens cannot produce a report (lens_core missing).
      class Error < StandardError; end

      autoload :Validator, "eikogram/pdf/conform/validator"
      autoload :LensReport, "eikogram/pdf/conform/lens_report"
      autoload :LensCitations, "eikogram/pdf/conform/lens_citations"

      class << self
        # Validate a PDF document against a conformance profile and return a
        # +LensCore::Report+.
        #
        # +input+ is an +Eikogram::Pdf::Document+, a Pathname, or PDF bytes.
        # +profile+ names the profile family (+:pdf_a+, +:pdf_x+, +:pdf_ua+
        # with levels +:ua1+/:ua2+, +:wtpdf+ with levels +:wt1a+/:wt1r+,
        # +:pdf_vt+, +:pdf_2_af+, +:pades+, +:ltv+, +:tagged_pdf+,
        # +:structure_elements+, +:pdf_a4_deep+, +:pdf_ua2_deep+,
        # +:pdf_ua_tagging_deep+); +level+ selects the level within a
        # profile family that has levels. +timestamp+ is caller-supplied
        # and never defaulted.
        def validate(input, profile:, level: nil, timestamp: nil)
          Validator.call(input, profile: profile, level: level,
                                timestamp: timestamp)
        end

        # Validate the PDF file at +path+ (a String or a Pathname) against a
        # conformance profile and return a +LensCore::Report+. Takes the same
        # +profile+, +level+ and +timestamp+ arguments as +validate+.
        def validate_file(path, profile:, level: nil, timestamp: nil)
          Validator.call(Pathname.new(path), profile: profile, level: level,
                                             timestamp: timestamp)
        end

        # The internal validation result
        # (+Eikogram::Pdf::Conformance::ValidationResult+) for one profile,
        # without building the lens_core report.
        def check(input, profile:, level: nil)
          Validator.check(input, profile: profile, level: level)
        end
      end
    end
  end
end
