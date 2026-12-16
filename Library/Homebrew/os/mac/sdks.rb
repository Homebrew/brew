# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    sig { returns(String) }
    def self.active_developer_dir
      @active_developer_dir ||= Utils.popen_read("/usr/bin/xcode-select", "-print-path").strip
    end

    sig { returns(T.any(CLTSDKLocator, XcodeSDKLocator)) }
    def self.sdk_locator
      if CLT.installed?
        CLT.sdk_locator
      else
        Xcode.sdk_locator
      end
    end

    # If a specific SDK is requested:
    #
    #   1. The requested SDK is returned, if it's installed.
    #   2. If the requested SDK is not installed, the newest SDK (if any SDKs
    #      are available) is returned.
    #   3. If no SDKs are available, nil is returned.
    #
    # If no specific SDK is requested, the SDK matching the OS version is returned,
    # if available. Otherwise, the latest SDK is returned.
    sig { params(version: T.nilable(MacOSVersion)).returns(T.nilable(SDK)) }
    def self.sdk(version = nil)
      sdk_locator.sdk_if_applicable(version)
    end

    # Returns the path to the SDK needed based on the formula's requirements.
    #
    # @api public
    sig {
      params(
        formula:                         Formula,
        version:                         T.nilable(MacOSVersion),
        check_only_runtime_requirements: T::Boolean,
      ).returns(T.nilable(SDK))
    }
    def self.sdk_for_formula(formula, version = nil, check_only_runtime_requirements: false)
      # If the formula requires Xcode, don't return the CLT SDK
      # If check_only_runtime_requirements is true, don't necessarily return the
      # Xcode SDK if the XcodeRequirement is only a build or test requirement.
      return Xcode.sdk if formula.requirements.any? do |req|
        next false unless req.is_a? XcodeRequirement
        next false if check_only_runtime_requirements && req.build? && !req.test?

        true
      end

      sdk(version)
    end

    # Returns the path to an SDK or nil, following the rules set by {sdk}.
    #
    # @api public
    sig { params(version: T.nilable(MacOSVersion)).returns(T.nilable(::Pathname)) }
    def self.sdk_path(version = nil)
      s = sdk(version)
      s&.path
    end

    # Prefer CLT SDK when both Xcode and the CLT are installed.
    # Expected results:
    # 1. On Xcode-only systems, return the Xcode SDK.
    # 2. On CLT-only systems, return the CLT SDK.
    #
    # @api public
    sig { params(version: T.nilable(MacOSVersion)).returns(T.nilable(::Pathname)) }
    def self.sdk_path_if_needed(version = nil)
      odisabled "MacOS.sdk_path_if_needed", "MacOS.sdk_path"
      sdk_path(version)
    end
  end
end
