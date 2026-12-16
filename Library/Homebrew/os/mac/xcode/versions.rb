# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Xcode
      # Bump these when a new version is available from the App Store and our
      # CI systems have been updated.
      # This may be a beta version for a beta macOS.
      # Pass both `macos` and `arm64` when querying a different system.
      sig { params(macos: MacOSVersion, arm64: T::Boolean).returns(String) }
      def self.latest_version(macos: MacOS.version, arm64: ::Hardware::CPU.physical_cpu_arm64?)
        macos = macos.strip_patch
        case macos
        when "27" then "27.0"
        when "26" then arm64 ? "27.0" : "26.6"
        when "15" then "26.3"
        when "14" then "16.2"
        when "13" then "15.2"
        when "12" then "14.2"
        when "11" then "13.2.1"
        else
          raise "macOS '#{macos}' is invalid" unless macos.prerelease?

          # Assume matching yearly Xcode release
          "#{macos}.0"
        end
      end

      # Bump these if things are badly broken (e.g. no SDK for this macOS)
      # without this. Generally this will be the first Xcode release on that
      # macOS version (which may initially be a beta if that version of macOS is
      # also in beta).
      sig { returns(String) }
      def self.minimum_version
        macos = MacOS.version
        case macos
        when "15" then "16.0"
        when "14" then "15.0"
        when "13" then "14.1"
        when "12" then "13.1"
        when "11" then "12.2"
        else
          "#{macos}.0"
        end
      end

      sig { returns(T::Boolean) }
      def self.below_minimum_version?
        return false unless installed?

        version < minimum_version
      end

      sig { returns(T::Boolean) }
      def self.latest_sdk_version?
        OS::Mac.full_version >= OS::Mac.latest_sdk_version
      end

      sig { returns(T::Boolean) }
      def self.needs_clt_installed?
        return false if latest_sdk_version?

        without_clt?
      end

      sig { returns(T::Boolean) }
      def self.outdated?
        return false unless installed?

        version < latest_version
      end

      # Get the Xcode version.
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
        # This is a separate function as you can't cache the value out of a block
        # if return is used in the middle, which we do many times in here.
        if (xcode_prefix = prefix)
          # Fast path that will probably almost always work unless `xcode-select -p` is misconfigured
          version_plist = xcode_prefix.parent/"version.plist"
          if version_plist.file?
            require "plist"
            data = Plist.parse_xml(version_plist, marshal: false)
            version = data["CFBundleShortVersionString"] if data
            return version if version
          end

          %W[
            #{prefix}/usr/bin/xcodebuild
            #{which("xcodebuild")}
          ].uniq.each do |xcodebuild_path|
            next unless File.executable? xcodebuild_path

            xcodebuild_output = Utils.popen_read(xcodebuild_path, "-version")
            next unless $CHILD_STATUS.success?

            xcode_version = xcodebuild_output[/Xcode (\d+(?:\.\d+)*)/, 1]
            return xcode_version if xcode_version
          end
        end

        nil
      end
    end
  end
end
