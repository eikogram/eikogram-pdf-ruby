# frozen_string_literal: true

require "openssl"
require "digest"
require "securerandom"

module Eikogram
  module Pdf
    # Encryption layer (s7.6). Security handlers own per-document key
    # derivation and per-object (de)cryption. The Standard handler
    # covers V1..V6 / R2..R6 (RC4 40-bit through AES-256).
    #
    # The Crypt stream filter routes through the active handler; the
    # Serializer accepts an +encrypter+ slot set by the handler.
    module Encryption
      autoload :SecurityHandler, "eikogram/pdf/encryption/security_handler"
      autoload :StandardSecurityHandler, "eikogram/pdf/encryption/standard_security_handler"
      autoload :RC4, "eikogram/pdf/encryption/rc4"
      autoload :AES, "eikogram/pdf/encryption/aes"
      autoload :PasswordVerification, "eikogram/pdf/encryption/password_verification"
      autoload :Identity, "eikogram/pdf/encryption/identity"
      autoload :ValueStrings, "eikogram/pdf/encryption/value_strings"
      autoload :PublicKeySecurityHandler, "eikogram/pdf/encryption/public_key_security_handler"
      autoload :V5Writer, "eikogram/pdf/encryption/v5_writer"

      module_function

      # Look up a registered security-handler subclass by /Filter name.
      def handler_for(filter_name)
        SecurityHandler.lookup(filter_name)
      end

      # Build a security handler for +document+ by inspecting its /Encrypt.
      # Returns nil if the document is not encrypted.
      def handler_for_document(document, **opts)
        SecurityHandler.for(document, decryption_opts: opts)
      end

      # Crypt-filter entries a V4 /Encrypt dict must carry when the
      # cipher is AES-128: absent StmF/StrF default to Identity
      # (s7.6.3.2 Table 21), leaving the ciphertext unreadable.
      V4_AESV2_FILTERS = Ractor.make_shareable(
        {
          CF: { StdCF: { CFM: :AESV2, Length: 16 } },
          StmF: :StdCF,
          StrF: :StdCF,
        }
      )

      def v4_crypt_filters(v)
        v == 4 ? V4_AESV2_FILTERS : {}
      end

      # Use the full hex identifier to distinguish new output from the
      # legacy writer, which truncated the hex string to 16 characters.
      def new_file_id
        SecureRandom.hex(16).b
      end

      # A direct /Encrypt dictionary is already a Hash. An indirect one
      # resolves to a COS dictionary wrapping the same kind of data.
      def dictionary_for(document)
        dictionary = document.resolve(document.trailer[:Encrypt])
        return dictionary unless dictionary.is_a?(Model::Cos::Dictionary)

        if legacy_writer?(document.trailer[:ID], dictionary.value)
          guidance = if dictionary.value[:Length] == 40
                       "RC4-40 decryption can silently corrupt text. Restore the original plaintext " \
                         "or a verified unencrypted backup, then re-encrypt with the current version"
                     else
                       "Decrypt with the original gem version's Ruby API, verify the saved copy, " \
                         "then re-encrypt with the current version"
                     end
          raise Eikogram::Pdf::EncryptionError, "unsupported legacy eikogram-pdf encryption. #{guidance}"
        end
        dictionary.value
      end

      # Only bits 3–6 and 9–12 were configurable. The API set every other
      # bit, while the CLI cleared them all for explicit --permissions.
      LEGACY_RESERVED_BITS = ~0x0F3C
      private_constant :LEGACY_RESERVED_BITS

      # The old writer had no format marker. Match its paired 16-character
      # hex IDs, reserved /P bits and revision-specific dictionary together.
      # RC4 has no padding check, so waiting for a decrypt error loses data.
      def legacy_writer?(ids, dict)
        return false unless ids.is_a?(Array) || ids.is_a?(Model::PdfArray)
        return false unless ids[0].is_a?(String) && ids[0].match?(/\A[0-9a-f]{16}\z/) && ids[0] == ids[1]
        return false unless dict[:Filter] == :Standard && dict[:P].is_a?(Integer)

        reserved = dict[:P] & LEGACY_RESERVED_BITS
        return false unless reserved.zero? || reserved == LEGACY_RESERVED_BITS

        case [dict[:V], dict[:R], dict[:Length]]
        when [2, 3, 40], [4, 4, 128]
          dict[:U].is_a?(String) && dict[:U].bytesize == 32 && dict[:U].end_with?("\0" * 16)
        when [5, 6, 256]
          !dict[:CF] && !dict[:StmF] && !dict[:StrF]
        else
          false
        end
      end
      private_class_method :legacy_writer?

      # Objects whose bytes are never encrypted (both write and read
      # directions consult this): the indirect /Encrypt dictionary itself
      # (s7.6.3 — its values carry the password hashes) and
      # cross-reference streams (always cleartext).
      def exempt_object?(document, obj)
        encrypt = (document.trailer || {})[:Encrypt]
        return true if encrypt.is_a?(Model::Reference) && obj.oid == encrypt.oid

        obj.is_a?(Eikogram::Pdf::Model::Cos::Stream) && obj.value[:Type] == :XRef
      end
    end
  end
end

# Register built-in handlers after the module is fully defined.
Eikogram::Pdf::Encryption::SecurityHandler.register("Standard", Eikogram::Pdf::Encryption::StandardSecurityHandler)
Eikogram::Pdf::Encryption::SecurityHandler.register("Adobe.PPKLite", Eikogram::Pdf::Encryption::PublicKeySecurityHandler)
