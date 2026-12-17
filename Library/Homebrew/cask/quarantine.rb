# typed: strict
# frozen_string_literal: true

require "development_tools"
require "cask/exceptions"
require "system_command"
require "utils/output"
require "cask/quarantine/app_management"
require "cask/quarantine/approval"

module Cask
  # Helper module for quarantining files.
  module Quarantine
    extend SystemCommand::Mixin
    extend ::Utils::Output::Mixin

    class SigningIdentity < T::Struct
      const :requirement, String
    end

    QUARANTINE_ATTRIBUTE = "com.apple.quarantine"
    # https://github.com/apple-oss-distributions/WebKit/blob/WebKit-7618.2.12.11.6/Source/WebCore/PAL/pal/spi/mac/QuarantineSPI.h#L40-L45
    USER_APPROVED_FLAG = 0x0040

    sig { returns(T.nilable(Pathname)) }
    def self.xattr
      @xattr ||= T.let(DevelopmentTools.locate("xattr"), T.nilable(Pathname))
    end
    private_class_method :xattr

    sig { returns(T::Boolean) }
    def self.xattr_available?
      xattr = self.xattr
      return false if xattr.nil?

      system_command(xattr, args: ["-h"], print_stderr: false).success?
    end

    sig { returns([Symbol, T.nilable(String)]) }
    def self.check_quarantine_support
      [:quarantine_unavailable, nil]
    end

    sig { returns(T::Boolean) }
    def self.available?
      @quarantine_support ||= T.let(check_quarantine_support, T.nilable([Symbol, T.nilable(String)]))

      @quarantine_support[0] == :quarantine_available
    end

    sig { params(file: T.nilable(T.any(String, Pathname))).returns(T.nilable(T::Boolean)) }
    def self.detect(file)
      return if file.nil?

      odebug "Verifying Gatekeeper status of #{file}"

      quarantine_status = !status(file).empty?

      status = quarantine_status ? "quarantined" : "not quarantined"
      odebug "#{file} is #{status}"

      quarantine_status
    end

    sig { params(file: T.any(String, Pathname)).returns(String) }
    def self.status(file)
      return "" unless available?

      xattr = self.xattr
      raise "unexpected nil xattr" if xattr.nil?

      system_command(xattr,
                     args:         ["-p", QUARANTINE_ATTRIBUTE, file],
                     print_stderr: false).stdout.rstrip
    end

    # Fully remove quarantine only when explicitly requested; upgrades preserve it and inherit approval above.
    sig { params(download_path: T.nilable(Pathname)).void }
    def self.release!(download_path: nil)
      return if !download_path || !detect(download_path)

      odebug "Releasing #{download_path} from quarantine"

      xattr = self.xattr
      raise "unexpected nil xattr" if xattr.nil?

      quarantiner = system_command(xattr,
                                   args:         [
                                     "-d",
                                     QUARANTINE_ATTRIBUTE,
                                     download_path,
                                   ],
                                   print_stderr: false)

      return if quarantiner.success?

      raise CaskQuarantineReleaseError.new(download_path, quarantiner.stderr)
    end

    sig { params(cask: T.nilable(Cask), download_path: T.nilable(Pathname), action: T::Boolean).void }
    def self.cask!(cask: nil, download_path: nil, action: true); end

    sig { params(from: T.nilable(Pathname), to: T.nilable(Pathname)).void }
    def self.propagate(from: nil, to: nil)
      return if from.nil? || to.nil?

      quarantine_status = status(from)
      return if quarantine_status.empty?

      odebug "Propagating quarantine from #{from} to #{to}"

      quarantine_status = toggle_no_translocation_bit(quarantine_status)

      resolved_paths = Pathname.glob(to/"**/*", File::FNM_DOTMATCH).reject(&:symlink?)

      system_command!("/usr/bin/xargs",
                      args:  [
                        "-0",
                        "--",
                        "chmod",
                        "-h",
                        "u+w",
                      ],
                      input: resolved_paths.join("\0"))

      xattr = self.xattr
      raise "unexpected nil xattr" if xattr.nil?

      quarantiner = system_command("/usr/bin/xargs",
                                   args:         [
                                     "-0",
                                     "--",
                                     xattr,
                                     "-w",
                                     QUARANTINE_ATTRIBUTE,
                                     quarantine_status,
                                   ],
                                   input:        resolved_paths.join("\0"),
                                   print_stderr: false)

      return if quarantiner.success?

      raise CaskQuarantinePropagationError.new(to, quarantiner.stderr)
    end

    sig { params(from: Pathname, to: Pathname, command: T.class_of(SystemCommand)).void }
    def self.copy_xattrs(from, to, command:); end
  end
end

require "extend/os/cask/quarantine"
