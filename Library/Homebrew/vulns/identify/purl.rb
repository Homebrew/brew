# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module Identify
      sig { params(url: String).returns(T.nilable([String, Purl])) }
      def self.registry_purl(url)
        url = url.sub(/#.*\z/, "")
        basename = decode(File.basename(url)).sub(ARCHIVE_EXTENSIONS, "")

        case url
        # Older formula revisions use the legacy pypi.python.org host.
        when %r{\Ahttps://(?:files\.pythonhosted|pypi\.python)\.org/packages/(?:[^/]+/){3}(?![^/]+\.whl\z)}
          # PEP 440 canonical versions contain no hyphen, so the last one delimits.
          name, _, version = basename.rpartition("-")
          return if name.empty?

          ["PyPI", purl_for("PyPI", name:, version:)]
        when %r{\Ahttps://registry\.npmjs\.org/(?:((?:@|%40)[^/]+)/)?([^/@%][^/]*)/-/}
          namespace = Regexp.last_match(1)
          name = Regexp.last_match(2)
          return if name.nil?

          if namespace
            decoded = decode(namespace)
            namespace = "@#{decoded.delete_prefix("@")}"
          end
          name = decode(name)
          return unless (version = version_after_prefix(basename, name))

          ["npm", purl_for("npm", namespace:, name:, version:)]
        when %r{\Ahttps://static\.crates\.io/crates/([^/]+)/}
          name = Regexp.last_match(1)
          return if name.nil?

          name = decode(name)
          return unless (version = version_after_prefix(basename, name))

          ["crates.io", purl_for("crates.io", name:, version:)]
        when %r{\Ahttps://rubygems\.org/(?:downloads|gems)/}
          name, version = gem_name_version(basename)
          return if name.nil?

          ["RubyGems", purl_for("RubyGems", name:, version:)]
        when %r{\Ahttps://hackage\.haskell\.org/package/([^/]+)}
          match = Regexp.last_match(1)&.match(HACKAGE_PKGID)
          return if match.nil?

          name, version = match.captures
          return if name.nil?

          ["Hackage", purl_for("Hackage", name:, version:)]
        when %r{\Ahttps://repo\.hex\.pm/tarballs/}
          # Hex package names are `[a-z][a-z0-9_]*` so the first hyphen delimits.
          name, sep, version = basename.partition("-")
          return if sep.empty?

          ["Hex", purl_for("Hex", name:, version:)]
        when %r{/authors/id/[A-Z]/[A-Z]{2}/([A-Z][A-Z0-9-]+)/}
          author = Regexp.last_match(1)
          match = basename.match(CPAN_DISTNAME)
          return if author.nil? || match.nil?

          name, version = match.captures
          return if name.nil?

          ["CPAN", purl_for("CPAN", namespace: author, name:, version:)]
        # Maven Central only: OSV's bare `Maven` ecosystem is Central-scoped,
        # so third-party repositories (Google, fabricmc, jfrog, ...) are skipped.
        when %r{\Ahttps://repo1?\.maven\.(?:apache\.)?org/maven2/(.+)/([^/]+)/([^/]+)/\2-\3[.-][^/]+\z},
             %r{\Ahttps://search\.maven\.org/remotecontent\?filepath=(.+)/([^/]+)/([^/]+)/\2-\3[.-][^/]+\z}
          group_id = Regexp.last_match(1)
          artifact_id = Regexp.last_match(2)
          version = Regexp.last_match(3)
          return if group_id.nil? || artifact_id.nil?

          ["Maven", purl_for("Maven", namespace: group_id.tr("/", "."), name: artifact_id, version:)]
        when %r{\Ahttps://(?:cran|cloud)\.r-project\.org/src/contrib/(?:Archive/[^/]+/)?([^/_]+)_([^/]+)\.tar\.gz\z}
          name = Regexp.last_match(1)
          return if name.nil?

          ["CRAN", purl_for("CRAN", name:, version: Regexp.last_match(2))]
        when %r{\Ahttps://(?:api|www)\.nuget\.org/(?:v3-flatcontainer|api/v2/package)/([^/]+)/([^/]+)(?:/|\z)}
          name = Regexp.last_match(1)
          return if name.nil?

          ["NuGet", purl_for("NuGet", name:, version: Regexp.last_match(2))]
        end
      end
    end
  end
end
