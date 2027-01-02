# frozen_string_literal: true

require "spec_helper"
require "base64"
require "tmpdir"

RSpec.describe "PDFs encrypted by the 0.8.20 writer" do
  def open_legacy(fixture)
    bytes = Base64.decode64(read_fixture("pdfs", "encryption", "#{fixture}.pdf.b64"))
    Eikogram::Pdf.parse(bytes, config: { "encryption.password" => "reader" })
  end

  def read_title(fixture)
    open_legacy(fixture).metadata[:Title]
  end

  it "preserves the original bytes when a legacy PDF is rejected during an in-place write" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "legacy.pdf")
      original = Base64.decode64(read_fixture("pdfs", "encryption", "legacy-40.pdf.b64"))
      File.binwrite(path, original)
      document = Eikogram::Pdf.open(path, config: { "encryption.password" => "reader" })

      expect { document.write(path) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /unsupported legacy eikogram-pdf encryption/)
      expect(File.binread(path)).to eq(original)
    end
  end

  it "refuses to write unread ciphertext if /Encrypt was removed directly" do
    document = open_legacy("legacy-40")
    document.trailer.delete(:Encrypt)

    expect { document.write(io: StringIO.new) }
      .to raise_error(Eikogram::Pdf::EncryptionError, /missing \/Encrypt/)
  end

  %i[missing changed].each do |state|
    it "preserves the source on disk when unread objects have a #{state} /Encrypt" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "legacy.pdf")
        original = Base64.decode64(read_fixture("pdfs", "encryption", "legacy-40.pdf.b64"))
        File.binwrite(path, original)
        document = Eikogram::Pdf.open(path, config: { "encryption.password" => "reader" })
        document.trailer.delete(:Encrypt)
        document.encrypt!(user_password: "replacement", bits: 40) if state == :changed

        expect { document.write(path) }.to raise_error(Eikogram::Pdf::EncryptionError, /#{state} \/Encrypt/)
        expect(File.binread(path)).to eq(original)
      end
    end
  end

  it "never reads source ciphertext using a replacement /Encrypt after direct removal" do
    document = open_legacy("legacy-40")
    document.trailer.delete(:Encrypt)

    expect do
      document.encrypt!(user_password: "replacement", bits: 40)
      document.metadata[:Title]
    end.to raise_error(Eikogram::Pdf::EncryptionError, /changed \/Encrypt/)
  end

  %w[legacy-40 legacy-128 legacy-256 legacy-cli-40 legacy-cli-128].each do |fixture|
    it "rejects re-encryption of unread #{fixture} before replacing the source settings" do
      document = open_legacy(fixture)
      trailer = document.trailer.dup

      expect { document.encrypt!(user_password: "replacement", bits: 40) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /unsupported legacy eikogram-pdf encryption/)
      expect(document.trailer).to eq(trailer)
      expect(document.config["encryption.password"]).to eq("reader")
      expect { document.write(io: StringIO.new) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /unsupported legacy eikogram-pdf encryption/)
    end

    it "rejects decrypt! before the first read of #{fixture} and keeps the write guard intact" do
      document = open_legacy(fixture)

      expect { document.decrypt! }
        .to raise_error(Eikogram::Pdf::EncryptionError, /unsupported legacy eikogram-pdf encryption/)
      expect(document.encryption).to be_encrypted
      expect { document.write(io: StringIO.new) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /unsupported legacy eikogram-pdf encryption/)
    end
  end

  # Generated with the 0.8.20 gem, one blank page, Title "confidential title",
  # and encrypt!(user_password: "reader", bits: bits). Keep these bytes
  # independent of the current writer's round-trip tests.
  [40, 128, 256].each do |bits|
    it "reports how to migrate legacy #{bits}-bit metadata with the correct password" do
      expect { read_title("legacy-#{bits}") }
        .to raise_error(Eikogram::Pdf::EncryptionError, /legacy eikogram-pdf encryption.*re-encrypt/)
    end
  end

  # The 0.8.20 CLI wrote /P 3896 for --permissions print. These two files
  # have one blank page, Title "Secret Title" and --password reader.
  %w[legacy-40 legacy-cli-40].each do |fixture|
    it "directs #{fixture} users to a known good source because RC4-40 recovery is unreliable" do
      expect { read_title(fixture) }
        .to raise_error(Eikogram::Pdf::EncryptionError, /legacy eikogram-pdf encryption.*RC4-40.*original plaintext/)
    end
  end

  it "reports the AES migration steps for legacy CLI files with explicit permissions" do
    expect { read_title("legacy-cli-128") }
      .to raise_error(Eikogram::Pdf::EncryptionError, /legacy eikogram-pdf encryption.*original gem version.*re-encrypt/)
  end

  it "accepts standard permission bits even with matching 16-character hex IDs and padded /U" do
    document = Eikogram::Pdf::Document.new
    dictionary = { Filter: :Standard, V: 2, R: 3, Length: 40, P: -4, U: ("u" * 16) + ("\0" * 16) }
    document.trailer[:ID] = ["0123456789abcdef"] * 2
    document.trailer[:Encrypt] = document.add(dictionary).ref

    expect(Eikogram::Pdf::Encryption.dictionary_for(document)).to eq(dictionary)
  end
end
