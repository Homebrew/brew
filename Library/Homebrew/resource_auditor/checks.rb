# typed: strict
# frozen_string_literal: true

module Homebrew
  class ResourceAuditor
    sig { void }
    def audit_version
      if (version_text = version).nil?
        problem "Missing version"
      elsif (formula_owner = owner).is_a?(::Formula) &&
            !version_text.to_s.match?(GitHubPackages::VALID_OCI_TAG_REGEX) &&
            (formula_owner.core_formula? ||
            (formula_owner.bottle_defined? &&
              GitHubPackages::URL_REGEX.match?(formula_owner.bottle_specification.root_url)))
        problem "`version #{version}` does not match #{GitHubPackages::VALID_OCI_TAG_REGEX.source}"
      elsif !version_text.detected_from_url?
        version_url = Version.detect(url!, tag: specs[:tag])
        if version_url.to_s == version_text.to_s && version.instance_of?(Version)
          problem "`version #{version_text}` is redundant with version scanned from URL"
        end
      end
    end

    sig { void }
    def audit_download_strategy
      url_strategy = DownloadStrategyDetector.detect(url!)

      if (using == :git || url_strategy == GitDownloadStrategy) && specs[:tag] && !specs[:revision]
        problem "Git should specify `revision:` when a `tag:` is specified."
      elsif !version&.head? && DownloadStrategyDetector.detect(url!, using) <= GitDownloadStrategy &&
            !specs[:revision].to_s.match?(/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/i)
        problem "Git should specify a full commit hash in `revision:`."
      end

      return unless using

      if using == :cvs
        mod = specs[:module]

        problem "Redundant `module:` value in URL" if mod == name

        if url!.match?(%r{:[^/]+$})
          mod = url!.split(":").last

          if mod == name
            problem "Redundant CVS module appended to URL"
          else
            problem "Specify CVS module as `module: \"#{mod}\"` instead of appending it to the URL"
          end
        end
      end

      return if url_strategy != DownloadStrategyDetector.detect("", using)

      problem "Redundant `using:` value in URL"
    end

    sig { void }
    def audit_checksum
      return if spec_name == :head && version&.head?

      strategy = DownloadStrategyDetector.detect(url.to_s, using)
      if strategy <= AbstractFileDownloadStrategy
        problem "Checksum is missing" if checksum.blank?
        return
      end
      return if strategy <= GitDownloadStrategy

      formula = T.let(owner, T.nilable(Resource::Owner))
      formula = formula.owner while formula.is_a?(SoftwareSpec) || formula.is_a?(Resource)
      # Remove this restriction with the next-major download strategy deprecations.
      return if !@core_tap && (!formula.is_a?(::Formula) || !formula.tap&.official?)

      problem "Use a checksummed archive or a Git commit."
    end

    sig { void }
    def audit_head_branch
      return unless @online
      return if spec_name != :head
      return if specs[:tag].present?
      return if specs[:revision].present?
      # Skip `resource` URLs as they use SHAs instead of branch specifiers.
      return if name != owner!.name
      return unless url.to_s.end_with?(".git")
      return unless Utils::Git.remote_exists?(url.to_s)

      detected_branch = Utils.popen_read("git", "ls-remote", "--symref", "--end-of-options", url.to_s, "HEAD")
                             .match(%r{ref: refs/heads/(.*?)\s+HEAD})
                             &.to_a
                             &.second

      if specs[:branch].blank?
        problem "Git `head` URL must specify a branch name"
        return
      end

      return unless @core_tap
      return if specs[:branch] == detected_branch

      problem "To use a non-default HEAD branch, add the formula to `head_non_default_branch_allowlist.json`."
    end
  end
end
