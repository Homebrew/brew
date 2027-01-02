# typed: true
# frozen_string_literal: true

require "zlib"

module Test
  module Helper
    module Fixtures
      sig { params(path: Pathname, contents: String).returns(Pathname) }
      def write_test_file(path, contents)
        path.dirname.mkpath
        path.write(contents)
        path
      end

      # Writes an uncompressed ZIP of members with a name, contents, host system and external attributes.
      sig { params(path: Pathname, members: T::Array[[String, String, Integer, Integer]]).void }
      def write_zip(path, members)
        local = +""
        central = +""
        members.each do |name, data, host, external_attrs|
          crc = Zlib.crc32(data)
          offset = local.bytesize
          local << ["PK\x03\x04", 10, 0, 0, 0, 0, crc, data.bytesize, data.bytesize,
                    name.bytesize, 0].pack("a4v5V3v2") << name << data
          central << ["PK\x01\x02", (host << 8) | 20, 10, 0, 0, 0, 0, crc, data.bytesize, data.bytesize,
                      name.bytesize, 0, 0, 0, 0, external_attrs, offset].pack("a4v6V3v5V2") << name
        end
        path.binwrite(local + central +
                      ["PK\x05\x06", 0, 0, members.size, members.size,
                       central.bytesize, local.bytesize, 0].pack("a4v4V2v"))
      end

      def dylib_path(name)
        MachOPathname.wrap("#{TEST_FIXTURE_DIR}/mach/#{name}.dylib")
      end

      def cask_path(name)
        fixture("cask/Casks/#{name}.rb")
      end

      def tarball_fixture(name)
        fixture("tarballs/#{name}")
      end

      def tarball_fixture_sha256(name)
        sha256_for_fixture_path(tarball_fixture(name))
      end

      def patch_fixture(name)
        fixture("patches/#{name}.diff")
      end

      def patch_fixture_sha256(name)
        sha256_for_fixture_path(patch_fixture(name))
      end

      def fixture(name)
        TEST_FIXTURE_DIR/name
      end

      private

      # Intentionally wanting to cache this globally as fixtures are immutable.
      # rubocop:disable Style/ClassVars
      @@fixture_sha256 = {}
      # rubocop:enable Style/ClassVars
      def sha256_for_fixture_path(path)
        @@fixture_sha256[path] ||= Digest::SHA256.file(path).hexdigest
      end
    end
  end
end
