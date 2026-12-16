# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module CLT
      # Bump these when the new version is distributed through Software Update
      # and our CI systems have been updated.
      #
      # CLT releases can differ from Xcode, so override mismatches and
      # share Xcode's latest version otherwise.
      sig { returns(String) }
      def self.latest_version
        case MacOS.version
        when "26" then "26.6"
        when "15" then "16.4"
        when "13" then "15.1"
        when "11" then "13.2"
        else           MacOS::Xcode.latest_version
        end
      end

      sig { params(macos: MacOSVersion).returns(String) }
      def self.latest_clang_version(macos: MacOS.version)
        case macos.strip_patch
        when "27" then "2100.3.34.2"
        when "26" then "2100.1.1.101"
        when "15" then "1700.0.13.5"
        when "14" then "1600.0.26.6"
        when "13" then "1500.1.0.2.5"
        when "12" then "1400.0.29.202"
        else           "1300.0.29.30"
        end
      end

      # Bump these if things are badly broken (e.g. no SDK for this macOS)
      # without this. Generally this will be the first stable CLT release on
      # that macOS version.
      sig { returns(String) }
      def self.minimum_version
        macos = MacOS.version
        case macos
        when "15" then "16.0.0"
        when "14" then "15.0.0"
        when "13" then "14.0.0"
        when "12" then "13.0.0"
        when "11" then "12.5.0"
        else
          "#{macos}.0.0"
        end
      end

      sig { returns(T::Boolean) }
      def self.below_minimum_version?
        return false if version.null?

        version < minimum_version
      end

      sig { returns(T::Boolean) }
      def self.outdated?
        clang_version = detect_clang_version
        return false unless clang_version
        return false if !version.null? && version.major_minor_patch > latest_version

        ::Version.new(clang_version) < latest_clang_version
      end

      sig { returns(T.nilable(String)) }
      def self.detect_clang_version
        version_output = Utils.popen_read("#{PKG_PATH}/usr/bin/clang", "--version")
        version_output[/clang-(\d+(?:\.\d+)+)/, 1]
      end

      # Version string (a pretty long one) of the CLT package.
      # Note that the different ways of installing the CLTs lead to different
      # version numbers. Installations without a package receipt have an
      # unknown version (`Version::NULL`).
      #
      # @api internal
      sig { returns(::Version) }
      def self.version
        if @version ||= T.let(detect_version, T.nilable(String))
          ::Version.new @version
        else
          ::Version::NULL
        end
      end

      sig { returns(T.nilable(String)) }
      def self.detect_version
        return unless installed?

        MacOS.pkgutil_info(EXECUTABLE_PKG_ID)[/version: (.+)$/, 1]
      end
    end
  end
end
