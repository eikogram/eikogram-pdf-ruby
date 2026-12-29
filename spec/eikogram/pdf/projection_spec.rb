# frozen_string_literal: true

require "spec_helper"

RSpec.describe Eikogram::Pdf::Projection do
  describe Eikogram::Pdf::Projection::Base do
    let(:model) { Struct.new(:bbox, :scale).new([-4, 6, 20, 30], 1.25) }
    let(:adapter) do
      Class.new(described_class) do
        def initialize(model)
          super(bbox: model.bbox, scale: model.scale)
          canvas.line(*model.bbox).stroke
        end
      end
    end
    let(:bytes) { project }
    let(:pdf) { Eikogram::Pdf.parse(bytes) }

    def project
      io = StringIO.new("".b)
      adapter.new(model).document.write(io: io)
      io.string
    end

    it "writes byte-identical PDFs from independent projections" do
      expect(project).to eq(bytes)
    end

    it "produces a valid PDF" do
      expect(Eikogram::Pdf::Lens.validate(bytes).valid).to be(true)
    end

    it "uses the scaled source bounds for both boxes on a single page" do
      expect(pdf.pages.count).to eq(1)
      expect(pdf.pages.first).to have_attributes(media_box: [-5, 7.5, 25, 37.5],
                                                 trim_box: [-5, 7.5, 25, 37.5])
    end

    it "scales and flips the source about the middle of the offset page" do
      expect(pdf.pages.first.decoded_content).to include(<<~CONTENT)
        1.25 0 0 -1.25 0 45 cm
        -4 6 m
        20 30 l
        S
      CONTENT
    end

    it "can scale a source whose y axis already points up" do
      base = described_class.new(bbox: model.bbox, scale: model.scale, y_down: false)
      expect(base.document.pages.first.decoded_content).to eq("1.25 0 0 1.25 0 0 cm\n")
    end

    it "fixes the dates, producer and both file identifiers" do
      expect(pdf.metadata).to have_attributes(creation_date: "D:19700101000000Z",
                                              mod_date: "D:19700101000000Z",
                                              producer: "eikogram-pdf")
      expect(pdf.trailer[:ID]).to eq(["\0" * 16, "\0" * 16])
    end
  end

  describe ".require_optional" do
    it "identifies the missing gem and gives its Gemfile line" do
      expect { described_class.require_optional("missing-projection-gem") }
        .to raise_error(LoadError) do |error|
          expect(error.path).to eq("missing-projection-gem")
          expect(error.message).to include('gem "missing-projection-gem", require: false', "Gemfile")
        end
    end

    it "does not relabel a failure inside an installed gem" do
      allow(described_class).to receive(:require).with("eikogram-cgm").and_raise(LoadError, "internal error")

      expect { described_class.require_optional("eikogram-cgm") }.to raise_error(LoadError, "internal error")
    end
  end
end
