# frozen_string_literal: true

require "spec_helper"

RSpec.describe Eikogram::Pdf::Encryption::StandardSecurityHandler do
  # ISO 32000 Algorithm 1, computed independently with OpenSSL MD5.
  # Append 56 34 12 BC 9A to the file key, then 73 41 6C 54 for AES only.
  let(:handler) do
    filters = { Strings: { CFM: :V2 }, Streams: { CFM: :AESV2 } }
    dictionary = { V: 4, R: 4, Length: 128, CF: filters, StrF: :Strings, StmF: :Streams }
    file_key = ["000102030405060708090a0b0c0d0e0f"].pack("H*")
    described_class.new({ Encrypt: dictionary }, precomputed_key: file_key)
  end

  it "derives the unsalted RC4 object key even under V4" do
    key = handler.compute_object_key(0x123456, 0x9abc, handler.str_crypt_method)
    expect(key).to eq(["fbf055cb9ab340b54d4e3ec8c7e3bade"].pack("H*"))
  end

  it "derives the salted AES-128 object key for the same object" do
    key = handler.compute_object_key(0x123456, 0x9abc, handler.stm_crypt_method)
    expect(key).to eq(["ace48cf98482c1f803154544e0b30be1"].pack("H*"))
  end
end
