# typed: strict
# frozen_string_literal: true

require "vulns/purl"
require "vulns/identify/purl"
require "vulns/identify/registry"

module Homebrew
  module Vulns
    # Derives OSV.dev query keys (forge repo URL, release tag) from formula
    # source URLs. Shared between {Scanner} and the advisory-matching pipeline.
    module Identify
      TWO_SEGMENT_PATH = %r{/([^/]+/[^/]+)}
      private_constant :TWO_SEGMENT_PATH

      # GitLab supports nested subgroups (e.g. `xorg/lib/libx11`); the path is
      # bounded by `.git`, the `/-/` route marker, the legacy `/uploads/` and
      # `/wikis/` routes, or the end of the URL. Host-level `/-/` and `/api/`
      # routes are rejected via the leading negative lookahead.
      GITLAB_PATH = %r{/(?!-|api/)([^/]+(?:/[^/]+)+?)(?:\.git)?(?=/-/|/uploads/|/wikis/|/?\z)}
      private_constant :GITLAB_PATH

      FORGES = T.let(
        {
          "github.com"             => TWO_SEGMENT_PATH,
          "codeberg.org"           => TWO_SEGMENT_PATH,
          "gitlab.com"             => GITLAB_PATH,
          "gitlab.gnome.org"       => GITLAB_PATH,
          "gitlab.freedesktop.org" => GITLAB_PATH,
          "invent.kde.org"         => GITLAB_PATH,
        }.freeze,
        T::Hash[String, Regexp],
      )
      private_constant :FORGES

      TAG_PATTERNS = T.let(
        [
          %r{/archive/refs/tags/([^/]+)\.tar\.gz$},
          %r{/archive/refs/tags/([^/]+)\.zip$},
          %r{/archive/([^/]+)\.tar\.gz$},
          %r{/archive/([^/]+)\.zip$},
          %r{/releases/download/([^/]+)/},
          %r{/tarball/([^/]+)$},
        ].freeze,
        T::Array[Regexp],
      )
      private_constant :TAG_PATTERNS

      WAYBACK_PREFIX = %r{\Ahttps?://web\.archive\.org/web/\d+[a-z_*]*/}
      private_constant :WAYBACK_PREFIX

      # OSV.dev's GIT ecosystem indexes repository URLs case-sensitively but
      # normalises `github.com` paths to lowercase (GitHub itself is
      # case-insensitive). GitLab and Codeberg are case-sensitive so their
      # paths are preserved.
      LOWERCASE_PATH_HOSTS = ["github.com"].freeze
      private_constant :LOWERCASE_PATH_HOSTS

      sig { params(urls: T.nilable(String)).returns(T.nilable(String)) }
      def self.repo_url(*urls)
        urls.each do |url|
          next if url.nil?

          url = url.sub(WAYBACK_PREFIX, "")
          FORGES.each do |host, path_pattern|
            repo_path = url[%r{\Ahttps?://#{Regexp.escape(host)}#{path_pattern}}, 1]
            next if repo_path.nil?

            repo_path = repo_path.sub(/\.git$/, "")
            repo_path = repo_path.downcase if LOWERCASE_PATH_HOSTS.include?(host)
            return "https://#{host}/#{repo_path}"
          end
        end
        nil
      end

      sig { params(url: T.nilable(String)).returns(T.nilable(String)) }
      def self.tag(url)
        return if url.nil?

        TAG_PATTERNS.each do |pattern|
          match = url.match(pattern)
          return match[1] if match
        end
        nil
      end

      # `ecosystem` is the OSV.dev ecosystem identifier for `name`, or `"CPAN"`
      # for CPAN distributions (queried via CPANSA, not OSV).
      RegistryPackage = Struct.new(:ecosystem, :name, :version, :purl, keyword_init: true)

      REGISTRY_PURL_TYPES = T.let(
        {
          "CPAN"      => "cpan",
          "CRAN"      => "cran",
          "Hackage"   => "hackage",
          "Hex"       => "hex",
          "Maven"     => "maven",
          "NuGet"     => "nuget",
          "PyPI"      => "pypi",
          "RubyGems"  => "gem",
          "crates.io" => "cargo",
          "npm"       => "npm",
        }.freeze,
        T::Hash[String, String],
      )
      private_constant :REGISTRY_PURL_TYPES

      ARCHIVE_EXTENSIONS = /\.(?:tar\.gz|tar\.bz2|tar\.xz|tgz|zip|gem|crate|tar|nupkg)\z/i
      private_constant :ARCHIVE_EXTENSIONS

      sig { params(url: T.nilable(String), version: String).returns(T::Boolean) }
      def self.versioned_archive?(url, version)
        basename = File.basename(url.to_s.partition(/[?#]/).first)
        basename.match?(ARCHIVE_EXTENSIONS) && Version.parse(basename).to_s == version
      end

      # Cabal package versions are dot-separated non-negative integers only.
      HACKAGE_PKGID = /\A(.+)-(\d+(?:\.\d+)*)\z/
      private_constant :HACKAGE_PKGID

      # Simplified from CPAN::DistnameInfo: greedy name, version is digits/
      # dots/underscores optionally `v`-prefixed. A -TRIAL suffix is stripped.
      # Does not handle the rare `_`-separated form (e.g. `libao-perl_0.03-1`);
      # no homebrew-core formula currently uses it.
      CPAN_DISTNAME = /\A(.+)-(v?\d[\d._]*)(?:-TRIAL\d*)?\z/
      private_constant :CPAN_DISTNAME

      # Recognise a `Gem::Platform` suffix by its OS token; the CPU token is
      # open-ended (riscv64, s390x, ppc64le, ...) so is matched generically.
      GEM_PLATFORM_SUFFIX = /
        -(?:
          java|jruby|truffleruby|dalvik|dotnet|mswin\d+(?:_\d+)?|
          \w+-
          (?:aix|cygwin|darwin|freebsd|linux|macruby|mingw\w*|mswin\d*|
             netbsd\w*|openbsd|bitrig|solaris|wasi)
          (?:[-_][\w.]+)?
        )\z
      /x
      private_constant :GEM_PLATFORM_SUFFIX

      # Percent-decode a URL path segment. Unlike `decode_www_form_component`
      # this leaves `+` alone and unlike `decode_uri_component` (missing from
      # Sorbet's stdlib RBI) it never raises on malformed input.
      sig { params(component: String).returns(String) }
      def self.decode(component)
        return component unless component.include?("%")

        component.b
                 .gsub(/%[0-9A-Fa-f]{2}/) { |m| Integer(m[1, 2], 16).chr }
                 .force_encoding(component.encoding)
      end

      sig { params(basename: String, name: String).returns(T.nilable(String)) }
      def self.version_after_prefix(basename, name)
        prefix = "#{name}-"
        return unless basename.start_with?(prefix)

        version = basename[prefix.length..]
        version.presence
      end

      # Split a `.gem` basename into name and version, discarding any trailing
      # {Gem::Platform} suffix (e.g. `nokogiri-1.16.0-arm64-darwin-22`).
      sig { params(basename: String).returns([T.nilable(String), T.nilable(String)]) }
      def self.gem_name_version(basename)
        deplatformed = basename.sub(GEM_PLATFORM_SUFFIX, "")
        name, sep, version = deplatformed.rpartition("-")
        return [nil, nil] if sep.empty? || !version.match?(/\A\d[\w.]*\z/)

        [name, version]
      end
    end
  end
end
