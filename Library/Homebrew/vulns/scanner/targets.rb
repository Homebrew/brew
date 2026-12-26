# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Scanner
      sig {
        params(source_url: T.nilable(String), head_url: T.nilable(String),
               homepage: T.nilable(String)).returns(T.nilable(String))
      }
      def self.target_repo_url(source_url, head_url, homepage)
        url = Identify.repo_url(source_url, head_url, homepage)
        url ||= source_url if Identify.tag(source_url)
        url ||= head_url
        url
      end

      SBOM_SRC_SPDXID = /\ASPDXRef-Archive-.*-src\z/
      private_constant :SBOM_SRC_SPDXID

      sig { params(prefix: Pathname).returns(T.nilable([T.nilable(String), T.nilable(String)])) }
      def self.source_from_sbom(prefix)
        file = prefix/SBOM::FILENAME
        return unless file.file?

        data = JSON.parse(file.read)
        src = Array(data["packages"]).find { |p| p["SPDXID"].to_s.match?(SBOM_SRC_SPDXID) }
        return if src.nil?

        url = src["downloadLocation"]
        url = nil if url == "NOASSERTION"
        version = src["versionInfo"]
        version = nil if version == "NOASSERTION"
        return if url.nil? && version.nil?

        [url, version]
      rescue JSON::ParserError
        nil
      end

      sig { params(serialized_patches: T::Array[T::Hash[String, T.untyped]]).returns(T::Array[String]) }
      def self.resolved_ids(serialized_patches)
        serialized_patches
          .flat_map { |p| Array(p["resolves"]) }
          .select { |r| r.is_a?(Hash) && r["type"] == "security" }
          .map { |r| r["id"].to_s }
          .uniq
      end

      sig { params(formula: Formula).returns(T.nilable(Target)) }
      def target_for(formula)
        @targets ||= T.let({}, T.nilable(T::Hash[String, T.nilable(Target)]))
        @targets.fetch(formula.full_name) do
          @targets[formula.full_name] = build_target(formula)
        end
      end

      sig { params(formula: Formula).returns(T.nilable(Target)) }
      def build_target(formula)
        stable = formula.stable
        stable_url = stable&.url
        head_url = formula.head&.url
        homepage = formula.homepage

        if (prefix = formula.any_installed_prefix)
          installed_pkg_version = formula.any_installed_version
          version = installed_pkg_version&.version.to_s
          current_recipe_applies = installed_pkg_version == formula.pkg_version

          if (sbom = self.class.source_from_sbom(prefix))
            sbom_url, sbom_version = sbom
            repo_url = self.class.target_repo_url(sbom_url, head_url, homepage)
            sbom_tag = Identify.tag(sbom_url)
            if repo_url && (tag = sbom_tag || sbom_version || version.presence)
              return Target.new(repo_url:, tag:, version:, current_recipe_applies:, from_installed_sbom: true,
                                source_tag: sbom_tag, versioned_archive: Identify.versioned_archive?(sbom_url, tag))
            end
          end
        else
          version = formula.version.to_s
          current_recipe_applies = true
        end

        repo_url = self.class.target_repo_url(stable_url, head_url, homepage)
        source_tag = Identify.tag(stable_url) || stable&.specs&.[](:tag)
        tag = source_tag || stable&.version&.to_s
        return if repo_url.nil? || tag.nil?

        Target.new(repo_url:, tag:, version:, source_tag:, from_installed_sbom: false, current_recipe_applies:,
                   revision:          stable&.specs&.[](:revision),
                   versioned_archive: Identify.versioned_archive?(stable_url, tag))
      end

      sig { params(formula: Formula).returns(T::Boolean) }
      def stale_target?(formula)
        target = target_for(formula)
        return false if target.nil? || target.from_installed_sbom

        !target.current_recipe_applies
      end
    end
  end
end
