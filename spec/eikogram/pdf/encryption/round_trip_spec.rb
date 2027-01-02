# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "encrypted round trip" do
  def build_document(title:)
    Eikogram::Pdf::Document.new.tap do |d|
      font = d.fonts.add("Helvetica")
      2.times do |i|
        d.pages.add.canvas.text("Secret page #{i + 1}",
                                at: [72, 720], font: font, size: 12)
      end
      d.metadata[:Title] = title
    end
  end

  def write_and_reopen(doc, password:)
    io = StringIO.new
    doc.write(io: io)
    Eikogram::Pdf::Document.new(io: StringIO.new(io.string.b),
                                config: { "encryption.password" => password })
  end

  it "reads and rewrites a direct /Encrypt dictionary in the trailer" do
    doc = build_document(title: "confidential title")
    dictionary = doc.encrypt!(user_password: "reader", bits: 128)
    doc.trailer[:Encrypt] = dictionary.value

    reopened = write_and_reopen(doc, password: "reader")
    expect(reopened.trailer[:Encrypt]).to be_a(Hash)
    expect(reopened.metadata[:Title]).to eq("confidential title")
    expect(write_and_reopen(reopened, password: "reader").metadata[:Title]).to eq("confidential title")
  end

  it "declares AESV3 for both strings and streams in AES-256 files written by the Ruby API" do
    doc = build_document(title: "confidential title")
    doc.encrypt!(user_password: "reader", bits: 256)
    reopened = write_and_reopen(doc, password: "reader")
    dictionary = reopened.resolve(reopened.trailer[:Encrypt]).value

    expect(dictionary).to include(StmF: :StdCF, StrF: :StdCF)
    expect(dictionary.dig(:CF, :StdCF)).to include(CFM: :AESV3, Length: 32)
  end

  it "keeps the document encrypted if the password matches but /UE is missing" do
    doc = build_document(title: "confidential title")
    doc.encrypt!(user_password: "reader", bits: 256)
    reopened = write_and_reopen(doc, password: "reader")
    encrypt = reopened.trailer.fetch(:Encrypt)
    reopened.resolve(encrypt).value.delete(:UE)

    expect { reopened.decrypt! }.to raise_error(Eikogram::Pdf::EncryptionError)
    expect(reopened.trailer[:Encrypt]).to eq(encrypt)
    expect(reopened.config["encryption.password"]).to eq("reader")
    expect { reopened.metadata[:Title] }.to raise_error(Eikogram::Pdf::EncryptionError)
  end

  [256, 128, 40].each do |bits|
    describe "#{bits}-bit" do
      context "with an indirect catalog language string" do
        let(:source) do
          doc = build_document(title: "confidential title")
          doc.catalog.value[:Lang] = doc.add("en-GB").ref
          doc.encrypt!(user_password: "original", bits: bits)
          write_and_reopen(doc, password: "original")
        end

        it "caches the decrypted string under its original reference" do
          ref = source.catalog.value.fetch(:Lang)
          language = source.resolve(ref)

          expect(language.value).to eq("en-GB".b)
          expect(language.ref).to eq(ref)
          expect(language.document).to equal(source)
          expect(source.resolve(ref)).to equal(language)
        end

        it "writes the unread string as plaintext on decrypt!" do
          source.decrypt!
          copy = write_and_reopen(source, password: "")

          expect(copy.encryption).not_to be_encrypted
          expect(copy.resolve(copy.catalog.value.fetch(:Lang)).value).to eq("en-GB".b)
        end

        it "preserves the unread string when changing encryption" do
          source.encrypt!(user_password: "replacement", bits: bits == 40 ? 256 : 40)
          copy = write_and_reopen(source, password: "replacement")

          expect(copy.encryption).to be_encrypted
          expect(copy.resolve(copy.catalog.value.fetch(:Lang)).value).to eq("en-GB".b)
        end
      end

      it "preserves unread strings and streams when changing the password and cipher" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "original", bits: bits)
        reopened = write_and_reopen(doc, password: "original")

        reopened.encrypt!(user_password: "replacement", bits: bits == 40 ? 256 : 40)
        copy = write_and_reopen(reopened, password: "replacement")

        expect(copy.encryption).to be_encrypted
        expect(copy.metadata[:Title]).to eq("confidential title")
        expect(copy.pages.map(&:decoded_content)).to match([include("Secret page 1"), include("Secret page 2")])
      end

      it "requires the source password before replacing encryption" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "original", bits: bits)
        reopened = write_and_reopen(doc, password: "wrong")
        trailer = reopened.trailer.dup

        expect { reopened.encrypt!(user_password: "replacement", bits: bits) }
          .to raise_error(Eikogram::Pdf::EncryptionError, /password/)
        expect(reopened.trailer).to eq(trailer)
        expect(reopened.config["encryption.password"]).to eq("wrong")
      end

      it "decrypts unread strings and streams before writing a plaintext copy" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "reader", bits: bits)
        reopened = write_and_reopen(doc, password: "reader")

        reopened.decrypt!
        plaintext = write_and_reopen(reopened, password: "")

        expect(plaintext.encryption).not_to be_encrypted
        expect(plaintext.metadata[:Title]).to eq("confidential title")
        expect(plaintext.pages.map(&:decoded_content)).to match([include("Secret page 1"), include("Secret page 2")])
      end

      it "keeps the encryption settings when decrypt! receives the wrong password" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "reader", bits: bits)
        reopened = write_and_reopen(doc, password: "wrong")

        expect { reopened.decrypt! }.to raise_error(Eikogram::Pdf::EncryptionError, /password/)
        expect(reopened.encryption).to be_encrypted
        expect(reopened.config["encryption.password"]).to eq("wrong")
      end

      it "round-trips strings and content streams through decrypt" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "s3cret", owner_password: "s3cret", bits: bits)

        reopened = write_and_reopen(doc, password: "s3cret")

        expect(reopened.metadata[:Title]).to eq("confidential title")

        content = reopened.resolve(reopened.pages.first.value[:Contents])
        expect(content.stream).to include("Secret page 1")
      end

      it "decodes UTF-16 text strings back to UTF-8" do
        doc = build_document(title: "極秘文書 résumé")
        doc.encrypt!(user_password: "s3cret", owner_password: "s3cret", bits: bits)

        reopened = write_and_reopen(doc, password: "s3cret")

        expect(reopened.metadata[:Title]).to eq("極秘文書 résumé")
      end

      it "raises EncryptionError when the password does not verify" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "s3cret", owner_password: "s3cret", bits: bits)

        reopened = write_and_reopen(doc, password: "wrong")

        expect { reopened.metadata[:Title] }
          .to raise_error(Eikogram::Pdf::EncryptionError, /password/)
      end

      it "writes ciphertext for strings and stream payloads" do
        doc = build_document(title: "confidential title")
        doc.encrypt!(user_password: "s3cret", owner_password: "s3cret", bits: bits)
        io = StringIO.new
        doc.write(io: io)

        expect(io.string).not_to include("confidential title")
        expect(io.string).not_to include("Secret page 1")
        expect(io.string).to include("/Encrypt")
      end
    end
  end

  describe "V4 crypt filters" do
    it "128-bit /Encrypt declares AESV2 via CF/StmF/StrF" do
      doc = Eikogram::Pdf::Document.new
      doc.pages.add
      doc.encrypt!(user_password: "pw", bits: 128)
      io = StringIO.new
      doc.write(io: io)

      expect(io.string).to include("/StmF /StdCF")
      expect(io.string).to include("/StrF /StdCF")
      expect(io.string).to include("/CF")
      expect(io.string).to include("/AESV2")
    end

    it "handler round-trips with the cipher resolved from CFM" do
      handler = Eikogram::Pdf::Encryption::StandardSecurityHandler.new(
        { Encrypt: { V: 4, R: 4, CF: { StdCF: { CFM: :V2 } },
                     StmF: :StdCF, StrF: :StdCF },
          ID: ["id".b, "id".b] }
      )
      handler.verify_user_password?("pw") || handler.verify_user_password?("")
      encrypted = handler.encrypt_string("payload".b, 3, 0)
      expect(encrypted).not_to eq("payload".b)
      expect(handler.decrypt_string(encrypted, 3, 0)).to eq("payload".b)
    end

    it "V4 without crypt filters is Identity (passthrough)" do
      handler = Eikogram::Pdf::Encryption::StandardSecurityHandler.new(
        { Encrypt: { V: 4, R: 4 }, ID: ["id".b, "id".b] }
      )
      expect(handler.decrypt_string("raw".b, 1, 0)).to eq("raw".b)
      expect(handler.encrypt_stream("raw".b, 1, 0)).to eq("raw".b)
    end
  end

  describe "Eikogram::Pdf::Encryption::ValueStrings" do
    it "encrypt and decrypt are inverse over a value tree" do
      handler = Eikogram::Pdf::Encryption::StandardSecurityHandler
        .for_v5(user_password: "u", owner_password: "o")
      value = { A: "plain", B: [{ C: "nested".b }], D: 42, E: :Name }

      cipher = Eikogram::Pdf::Encryption::ValueStrings.encrypt(value, 7, 0, handler)
      expect(cipher[:A]).not_to eq("plain")
      expect(cipher[:D]).to eq(42)

      Eikogram::Pdf::Encryption::ValueStrings.decrypt!(cipher, 7, 0, handler)
      expect(cipher[:A]).to eq("plain".b)
      expect(cipher[:B][0][:C]).to eq("nested".b)
      expect(cipher[:E]).to eq(:Name)
    end
  end
end
