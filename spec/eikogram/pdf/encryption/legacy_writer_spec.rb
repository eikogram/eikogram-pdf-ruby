# frozen_string_literal: true

require "spec_helper"
require "base64"

RSpec.describe "PDFs encrypted by the 0.8.20 writer" do
  # Generated with the 0.8.20 gem, one blank page, Title "confidential title",
  # and encrypt!(user_password: "reader", bits: bits). Keep these bytes
  # independent of the current writer's round-trip tests.
  [40, 128, 256].each do |bits|
    it "reports how to migrate legacy #{bits}-bit metadata with the correct password" do
      bytes = Base64.decode64(read_fixture("pdfs", "encryption", "legacy-#{bits}.pdf.b64"))
      expect do
        document = Eikogram::Pdf.parse(bytes, config: { "encryption.password" => "reader" })
        document.metadata[:Title]
      end.to raise_error(Eikogram::Pdf::EncryptionError, /legacy eikogram-pdf encryption.*re-encrypt/)
    end
  end
end
