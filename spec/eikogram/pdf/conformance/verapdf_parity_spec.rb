# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require_relative "../../../support/verapdf_parity"

# Compares the embedded conformance lens's pass/fail verdicts against the
# installed veraPDF (1.30.x) on the repository's corpus fixtures and a set
# of documents generated through the gem's own Writer. One veraPDF JVM is
# spawned per flavour with all fixture files batched; JAVA_TOOL_OPTIONS
# always sets -Djava.awt.headless=true.
RSpec.describe "veraPDF parity of the embedded conformance lens" do
  def message(text)
    RSpec.configuration.reporter.message(text)
  end

  def compare_flavour(flavour, profile, level, dir, paths)
    verdicts = VerapdfParity.verdicts(flavour: flavour, paths: paths)
    diffs = verdicts.filter_map do |name, vera_compliant|
      ours = Eikogram::Pdf.validate_file(
        File.join(dir, name), profile: profile, level: level
      ).valid
      next if ours == vera_compliant

      "#{name}: veraPDF=#{vera_compliant} lens=#{ours}"
    end
    agree = verdicts.size - diffs.size
    line = format("veraPDF parity %-4s: %d/%d agree",
                  flavour, agree, verdicts.size)
    line += " | #{diffs.join('; ')}" unless diffs.empty?
    message(line)
    { agree: agree, total: verdicts.size, diffs: diffs }
  end

  it "parses a veraPDF JSON report into per-file verdicts" do
    json = JSON.generate(
      "report" => {
        "jobs" => [
          { "itemDetails" => { "name" => "/tmp/a.pdf" },
            "validationResult" => [{ "compliant" => true }] },
          { "itemDetails" => { "name" => "/tmp/b.pdf" },
            "validationResult" => [{ "compliant" => false }] },
        ],
      }
    )

    expect(VerapdfParity.parse_verdicts(json))
      .to eq("a.pdf" => true, "b.pdf" => false)
  end

  it "agrees with veraPDF on pass/fail verdicts across flavours" do
    skip "verapdf not installed" unless VerapdfParity.available?

    fixtures = VerapdfParity.all_fixture_bytes
    Dir.mktmpdir("eikogram-verapdf-parity") do |dir|
      paths = VerapdfParity.materialise(dir, fixtures)
      results = VerapdfParity::FLAVOURS.to_h do |flavour, (profile, level)|
        [flavour,
         compare_flavour(flavour, profile, level, dir, paths)]
      end
      total = results.values.sum { |r| r[:total] }
      agree = results.values.sum { |r| r[:agree] }
      message("veraPDF parity summary: #{agree}/#{total} verdicts agree " \
              "across #{results.size} flavours")

      mismatches = results.flat_map do |flavour, r|
        r[:diffs].map { |diff| "#{flavour} #{diff}" }
      end
      expect(mismatches).to eq([])
      expect(agree).to eq(total)
    end
  end
end
