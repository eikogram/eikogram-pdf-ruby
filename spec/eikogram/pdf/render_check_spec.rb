# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../support/render_check"

RSpec.describe RenderCheck do
  it "has a nonblank reference for each single-page writer and projection fixture" do
    documents = RenderFixtures.documents
    expect(documents.keys).to contain_exactly(:paths, :text, :image, :transparency, :cgm, :emf, :ps, :eps)
    documents.each do |name, doc|
      expect(doc.pages.count).to eq(1)
      reference = ChunkyPNG::Image.from_file(fixture_path("render", "#{name}.png"))
      expect(reference.pixels.uniq.size).to be > 1
    end
  end

  describe ".compare" do
    let(:reference) { ChunkyPNG::Image.new(2, 1, ChunkyPNG::Color::WHITE) }

    it "accepts rounding at the tolerance boundary without writing a diff" do
      actual = reference.dup
      actual[0, 0] = ChunkyPNG::Color.rgb(251, 255, 255)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "diff.png")
        expect(described_class.compare(reference, actual, path)).to eq(0)
        expect(File).not_to exist(path)
      end
    end

    it "highlights only the pixels outside tolerance in the diff PNG" do
      actual = reference.dup
      actual[1, 0] = ChunkyPNG::Color.rgb(250, 255, 255)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "diff.png")
        expect(described_class.compare(reference, actual, path)).to eq(1)
        expect(ChunkyPNG::Image.from_file(path).pixels).to eq([ChunkyPNG::Color::WHITE, described_class::HIGHLIGHT])
      end
    end

    it "reports a missing column even if every surviving pixel matches" do
      actual = ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::WHITE)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "diff.png")
        expect(described_class.compare(reference, actual, path)).to eq(1)
        expect(ChunkyPNG::Image.from_file(path)[1, 0]).to eq(described_class::HIGHLIGHT)
      end
    end
  end
end
