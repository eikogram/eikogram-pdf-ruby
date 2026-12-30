# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../script/conformance_metrics"

RSpec.describe ConformanceMetrics do
  let(:committed_path) do
    File.expand_path("../../../../data/conformance_metrics.json", __dir__)
  end
  let(:committed) { JSON.parse(File.read(committed_path)) }
  let(:measured) { JSON.parse(described_class.json) }

  it "matches the committed measurement byte for byte when regenerated" do
    expect(described_class.json).to eq(File.read(committed_path)),
                                    "data/conformance_metrics.json is stale; run `rake conformance:metrics`"
  end

  it "measures every dispatched profile once, ordered by name" do
    names = measured.fetch("profiles").map { |row| row.fetch("profile") }
    expect(names).to eq(names.sort)
    expect(names.uniq).to eq(names)
    families = Eikogram::Pdf::Conform::Validator::PROFILES.keys.map(&:to_s)
    expect(names.map { |name| name.split("/").first }.uniq)
      .to match_array(families)
  end

  it "states a definition for every measure it publishes" do
    expect(measured.fetch("definitions").keys).to match_array(
      %w[fixture_pass_percent profile registered_percent rules],
    )
    expect(measured.fetch("definitions").values)
      .to all(be_a(String).and(satisfy { |s| s.end_with?(".") }))
  end

  it "derives every percentage from its published counts" do
    measured.fetch("profiles").each do |row|
      expect(row.fetch("rules")).to be_positive
      expect(row.fetch("registered")).to be <= row.fetch("rules")
      expected = (100.0 * row.fetch("registered") / row.fetch("rules")).round(1)
      expect(row.fetch("registered_percent")).to eq(expected)
      expect(row.fetch("fixtures")).to be_nil
    end
  end

  it "publishes the data file as the script builds it" do
    expect(measured).to eq(committed)
  end
end
