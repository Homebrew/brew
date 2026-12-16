# typed: strict
# frozen_string_literal: true

module Cask
  module Quarantine
    sig { params(file: T.any(String, Pathname)).returns(T::Boolean) }
    def self.user_approved?(file)
      quarantine_status = status(file)
      return false if quarantine_status.empty?

      quarantine_status.split(";").fetch(0).to_i(16).anybits?(USER_APPROVED_FLAG)
    end

    sig { params(download_path: T.nilable(Pathname)).void }
    def self.inherit_user_approval!(download_path: nil)
      return if !download_path || !detect(download_path)

      # Preserve quarantine provenance so Gatekeeper still checks the upgraded app while carrying forward
      # the user's approval only after the upgrade path verifies that its signing identity is unchanged.
      # https://developer.apple.com/forums/thread/706442
      odebug "Inheriting user approval for #{download_path}"

      xattr = self.xattr
      raise "unexpected nil xattr" if xattr.nil?

      # Helpers can run from copies outside the bundle, so their approval is not recorded inside it.
      quarantiner = system_command("/usr/bin/xargs",
                                   args:         [
                                     "-0",
                                     "--",
                                     xattr,
                                     "-w",
                                     QUARANTINE_ATTRIBUTE,
                                     status(download_path).sub(/\A[0-9a-f]+/i) do |flags|
                                       (flags.to_i(16) | USER_APPROVED_FLAG).to_s(16).rjust(flags.length, "0")
                                     end,
                                   ],
                                   input:        [
                                     download_path,
                                     *download_path.glob("**/*", File::FNM_DOTMATCH).map(&:cleanpath),
                                   ].uniq.reject(&:symlink?).join("\0"),
                                   print_stderr: false)

      return if quarantiner.success?

      raise CaskQuarantineReleaseError.new(download_path, quarantiner.stderr)
    end

    sig { params(_file: T.any(String, Pathname)).returns(T.nilable(SigningIdentity)) }
    def self.signing_identity(_file); end

    sig {
      params(_file: T.any(String, Pathname), _identity: SigningIdentity)
        .returns(T.nilable(T::Boolean))
    }
    def self.signing_identity_match(_file, _identity); end

    sig { params(attribute: String).returns(String) }
    def self.toggle_no_translocation_bit(attribute)
      fields = attribute.split(";")

      # Fields: status, epoch, download agent, event ID
      # Let's toggle the app translocation bit, bit 8
      # http://www.openradar.me/radar?id=5022734169931776

      fields[0] = (fields.fetch(0).to_i(16) | 0x0100).to_s(16).rjust(4, "0")

      fields.join(";")
    end
  end
end
