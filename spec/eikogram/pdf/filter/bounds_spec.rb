# frozen_string_literal: true

require "spec_helper"

RSpec.describe "stream filter decoded byte bounds" do
  def document_with_limit(limit)
    Eikogram::Pdf::Document.new(config: { "filter.max_decoded_bytes" => limit })
  end

  def lzw_bits(codes)
    bits = +""
    codes.each { |code| bits << code.to_s(2).rjust(9, "0") }
    bits << "0" * ((8 - (bits.length % 8)) % 8)
    [bits].pack("B*").b
  end

  describe Eikogram::Pdf::Filter::RunLengthDecode do
    let(:repeat_of_1000) { ("\x81a" * 8) + "\x80" } # eight 128-byte runs = 1024 bytes

    it "returns output at the exact configured limit" do
      expect(described_class.decoder(repeat_of_1000, nil, document_with_limit(1024)))
        .to eq("a" * 1024)
    end

    it "rejects one byte over the limit with filter metadata" do
      expect { described_class.decoder(repeat_of_1000, nil, document_with_limit(1023)) }
        .to raise_error(Eikogram::Pdf::FilterError, /RunLengthDecode decoded byte limit/) do |error|
          expect(error.filter_name).to eq("RunLengthDecode")
        end
    end

    it "bounds literal runs too" do
      literal = "\x03abcd\x80"
      expect(described_class.decoder(literal, nil, document_with_limit(4))).to eq("abcd")
      expect { described_class.decoder(literal, nil, document_with_limit(3)) }
        .to raise_error(Eikogram::Pdf::FilterError, /RunLengthDecode decoded byte limit/)
    end
  end

  describe Eikogram::Pdf::Filter::LZWDecode do
    # CLEAR, "A", "B", "C", EOD.
    let(:abc) { lzw_bits([256, 65, 66, 67, 257]) }

    it "returns output at the exact configured limit" do
      expect(described_class.decoder(abc, nil, document_with_limit(3))).to eq("ABC")
    end

    it "rejects output over the limit with filter metadata" do
      expect { described_class.decoder(abc, nil, document_with_limit(2)) }
        .to raise_error(Eikogram::Pdf::FilterError, /LZWDecode decoded byte limit/) do |error|
          expect(error.filter_name).to eq("LZWDecode")
        end
    end

    it "stops before exceeding the limit across several codes" do
      # CLEAR, A, B, C, D, EOD.
      stream = lzw_bits([256, 65, 66, 67, 68, 257])
      expect { described_class.decoder(stream, nil, document_with_limit(3)) }
        .to raise_error(Eikogram::Pdf::FilterError, /LZWDecode decoded byte limit/)
    end
  end

  it "bounds a document content stream through the document config" do
    document = Eikogram::Pdf::Document.new
    page = document.pages.add
    stream = document.add({ Filter: :RunLengthDecode }, type: Eikogram::Pdf::Model::Cos::Stream)
    stream.stream = "\x02abc\x80".b
    page.value[:Contents] = stream.ref
    output = StringIO.new("".b)
    document.write(io: output)
    parsed = Eikogram::Pdf.parse(output.string, config: { "filter.max_decoded_bytes" => 2 })
    expect { parsed.pages.first.decoded_content }
      .to raise_error(Eikogram::Pdf::FilterError, /RunLengthDecode decoded byte limit/)
  end
end
