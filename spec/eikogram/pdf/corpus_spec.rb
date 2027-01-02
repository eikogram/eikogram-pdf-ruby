# frozen_string_literal: true

require "spec_helper"
require "json"

PDF_TESTSUITE_ROOT = Gem.loaded_specs.fetch("pdf-testsuite").full_gem_path
PDF_TESTSUITE_CORPUS = File.join(PDF_TESTSUITE_ROOT, "corpus")

RSpec.describe "pdf-testsuite corpus" do
  it "covers every PDF in the pinned checkout" do
    manifest_path = File.join(PDF_TESTSUITE_ROOT, "expectations/manifest.json")
    pdfs = Dir.glob("**/*.pdf", base: PDF_TESTSUITE_CORPUS)
    expect(pdfs).not_to be_empty
    expect(pdfs).to match_array(JSON.parse(File.read(manifest_path)).fetch("corpus").keys)
  end

  def walk_pages(document)
    document.pages.each do |page|
      processor = Eikogram::Pdf::Content::Processor.new(
        config: document.config, resources: page.resources, document: document
      )
      processor.process(page.decoded_content)
    end
  end

  Dir.glob("**/*.pdf", base: PDF_TESTSUITE_CORPUS).each do |file|
    case file
    when "pdf20/encrypted-aes-256.pdf"
      it "rejects #{file} when the default password fails verification" do
        Eikogram::Pdf.open(File.join(PDF_TESTSUITE_CORPUS, file)) do |document|
          expect { Eikogram::Pdf::Validator.validate(document) }
            .to raise_error(Eikogram::Pdf::EncryptionError, "document is encrypted and the password does not verify")
        end
      end
    when "synthetic/malformed-number.pdf", "synthetic/missing-startxref.pdf", "synthetic/unterminated-string.pdf"
      it "rejects #{file} during validation after recovery finds no catalog" do
        Eikogram::Pdf.open(File.join(PDF_TESTSUITE_CORPUS, file)) do |document|
          expect { Eikogram::Pdf::Validator.validate(document) }
            .to raise_error(Eikogram::Pdf::Error, "Document has no Catalog")
        end
      end
    when "synthetic/multi-subsection-xref.pdf"
      it "rejects #{file} because /Pages references missing object 2" do
        Eikogram::Pdf.open(File.join(PDF_TESTSUITE_CORPUS, file)) do |document|
          expect { Eikogram::Pdf::Validator.validate(document) }
            .to raise_error(Eikogram::Pdf::ValidationError, "Catalog /Pages must resolve to a dictionary")
        end
      end
    else
      it "reads, validates and walks #{file}" do
        Eikogram::Pdf.open(File.join(PDF_TESTSUITE_CORPUS, file)) do |document|
          Eikogram::Pdf::Validator.validate(document)
          expect { walk_pages(document) }.not_to raise_error
        end
      end
    end
  end
end
