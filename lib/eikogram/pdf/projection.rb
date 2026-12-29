# frozen_string_literal: true

module Eikogram
  module Pdf
    # Adapters that draw a source model onto a PDF page.
    module Projection
      autoload :Base, "eikogram/pdf/projection/base"
      autoload :Cgm, "eikogram/pdf/projection/cgm"
      autoload :Emf, "pdfrb/projection/emf"
      autoload :PostScript, "eikogram/pdf/projection/post_script"

      # Load a source gem only when its adapter needs it. Leave errors
      # from dependencies inside an installed gem intact.
      def self.require_optional(gem_name)
        require gem_name
      rescue LoadError => e
        raise unless e.path == gem_name

        line = %(gem "#{gem_name}", require: false)
        raise e, "Eikogram::Pdf::Projection requires the optional #{gem_name} gem. Add #{line} to your Gemfile."
      end
    end
  end
end
