# frozen_string_literal: true

require "openssl"
require "securerandom"

module Eikogram
  module Pdf
    module Encryption
      # AES-256 revision 5 and 6 password hashing and file key wrapping.
      module V5Writer
        U_VALIDATION_SALT_LEN = 8
        U_KEY_SALT_LEN = 8
        O_VALIDATION_SALT_LEN = 8
        O_KEY_SALT_LEN = 8

        module_function

        # Build a 48-byte /U entry for V5 from a user password.
        # Format: [32-byte hash][8-byte validation salt][8-byte key salt].
        #
        # @param password [String] the user password.
        # @param validation_salt [String] 8 random bytes.
        # @param key_salt [String] 8 random bytes.
        # @return [String] 48-byte /U entry.
        def build_u_entry(password:, validation_salt:, key_salt:)
          hash = hash_v5(password, validation_salt)
          hash + validation_salt + key_salt
        end

        # Build a 48-byte /O entry for V5 from an owner password + U.
        # Format: [32-byte hash][8-byte validation salt][8-byte key salt].
        #
        # @param owner_password [String] the owner password.
        # @param u_entry [String] the complete 48-byte /U entry.
        # @param validation_salt [String] 8 random bytes.
        # @param key_salt [String] 8 random bytes.
        # @return [String] 48-byte /O entry.
        def build_o_entry(owner_password:, u_entry:, validation_salt:, key_salt:)
          hash = hash_v5(owner_password, validation_salt, u_entry)
          hash + validation_salt + key_salt
        end

        # R5 uses a single SHA-256 digest. R6 continues with Algorithm 2.B.
        # Only owner hashes include /U.
        def hash_v5(password, salt, u_entry = "".b, revision: 6)
          password = password.b.byteslice(0, 127)
          key = OpenSSL::Digest::SHA256.digest(password + salt.b + u_entry)
          return key if revision == 5

          digests = %w[SHA256 SHA384 SHA512]
          round = 0
          loop do
            round += 1
            input = (password + key + u_entry) * 64
            encrypted = aes_cbc(input, key.byteslice(0, 16), key.byteslice(16, 16), :encrypt)
            # 256 is 1 modulo 3, so summing the first 16 bytes gives
            # the same remainder as their big-endian integer.
            selector = encrypted.byteslice(0, 16).bytes.sum % 3
            key = OpenSSL::Digest.digest(digests[selector], encrypted)
            break if round >= 64 && encrypted.getbyte(-1) <= round - 32
          end
          key.byteslice(0, 32)
        end

        # Derive the 32-byte file encryption key for V5 from the user
        # password, /U entry's key salt, and the /UE field (encrypted
        # key). Returns the decrypted key bytes.
        def derive_file_key_v5(password:, u_entry:, ue:, revision: 6, _owner: false)
          _hash, _vsalt, key_salt = extract_v5_salts(u_entry)
          return unless key_salt

          intermediate = hash_v5(password, key_salt, revision: revision)
          aes_cbc(ue, intermediate, "\0" * 16, :decrypt)
        end

        # Extract validation_salt and key_salt from a 48-byte V5 entry.
        # Returns [hash, validation_salt, key_salt].
        def extract_v5_salts(entry)
          return [nil, nil, nil] unless entry && entry.bytesize >= 48

          [entry.byteslice(0, 32),
           entry.byteslice(32, U_VALIDATION_SALT_LEN),
           entry.byteslice(40, U_KEY_SALT_LEN)]
        end

        # /UE and /OE wrap the file key using CBC with a zero IV.
        def encrypt_file_key(file_key, intermediate)
          aes_cbc(file_key, intermediate, "\0" * 16, :encrypt)
        end

        def aes_cbc(data, key, iv, direction)
          cipher = OpenSSL::Cipher.new("AES-#{key.bytesize * 8}-CBC")
          direction == :encrypt ? cipher.encrypt : cipher.decrypt
          cipher.key = key
          cipher.iv = iv
          cipher.padding = 0
          cipher.update(data) + cipher.final
        end
        private_class_method :aes_cbc

        def aes_ecb_encrypt(data, key)
          cipher = OpenSSL::Cipher.new("AES-256-ECB")
          cipher.encrypt
          cipher.key = key
          cipher.padding = 0
          out = cipher.update(data)
          out + cipher.final
        end

        def aes_ecb_decrypt(data, key)
          cipher = OpenSSL::Cipher.new("AES-256-ECB")
          cipher.decrypt
          cipher.key = key
          cipher.padding = 0
          out = cipher.update(data)
          out + cipher.final
        end

        def random_salt
          SecureRandom.random_bytes(8)
        end
      end
    end
  end
end
