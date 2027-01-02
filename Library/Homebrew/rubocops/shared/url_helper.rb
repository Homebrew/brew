# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    # This module performs common checks the `homepage` field in both formulae and casks.
    module UrlHelper
      include HelperFunctions

      # Yields to block when there is a match.
      #
      # @param urls [Array] url/mirror method call nodes
      # @param regex [Regexp] pattern to match URLs
      sig {
        params(
          urls:   T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)],
          regex:  T.any(Regexp, String),
          _block: T.proc.params(match_object: MatchData, url: String, index: Integer).void,
        ).void
      }
      def audit_urls(urls, regex, &_block)
        urls.each_with_index do |url_node, index|
          url_string_node = parameters(url_node).first
          next unless url_string_node

          url_string = if @type == :cask
            url_node.source.to_s
          else
            string_content(url_string_node)
          end

          match_object = regex_match_group(url_string_node, regex)
          next unless match_object

          offending_node(url_string_node.parent)

          yield match_object, url_string, index
        end
      end

      sig {
        params(
          type:           Symbol,
          urls:           T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)],
          mirrors:        T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)],
          livecheck_urls: T::Array[String],
        ).void
      }
      def audit_url(type, urls, mirrors, livecheck_urls: [])
        @type = T.let(type, T.nilable(Symbol))

        # URLs must be ASCII; IDNs must be punycode
        audit_urls(urls, /[^\p{ASCII}]+/) do |_, url|
          problem "Please use the ASCII (Punycode-encoded host, URL-encoded path and query) version of #{url}."
        end

        # Prefer ftpmirror.gnu.org as suggested by https://www.gnu.org/prep/ftp.en.html
        audit_urls(urls, %r{^(?:https?|ftp)://ftp\.gnu\.org/(?:gnu/)?(.*)}) do |match, url|
          problem "#{url} should be: https://ftpmirror.gnu.org/#{match[1]}"
        end

        # Fossies upstream requests they aren't used as primary URLs
        # https://github.com/Homebrew/homebrew-core/issues/14486#issuecomment-307753234
        audit_urls(urls, %r{^https?://fossies\.org/}) do
          problem "Please don't use \"fossies.org\" in the `url` (using as a mirror is fine)"
        end

        apache_pattern = %r{
          ^https?://
          (?:dist\.apache\.org/repos/dist/release/
            |(?:dlcdn|downloads)\.apache\.org/
            |(?:[^/]*\.)?apache\.org/
             (?:dyn/(?:.*/)?(?:closer|mirrors)\.cgi\?(?:action=download&)?(?:filename|path)=/?
               |dist/))
          (.*)
        }ix
        audit_urls(urls, apache_pattern) do |match, url, index|
          next if livecheck_urls.include?(url)

          fixed = "https://www.apache.org/dyn/closer.lua?path=#{match[1]}"
          url_parameter_node = parameters(urls.fetch(index)).fetch(0)
          problem "#{url} should be: #{fixed}" do |corrector|
            corrector.replace(url_parameter_node, "\"#{fixed}\"")
          end
        end

        audit_urls(urls, %r{^(cvs|bzr|hg|fossil)://}) do |match, _|
          if match[1] == "bzr"
            problem "Use of the \"bzr://\" scheme is deprecated, use Git or a stable archive URL instead"
          else
            problem "Use of the \"#{match[1]}://\" scheme is deprecated, pass `using: :#{match[1]}` instead"
          end
        end

        audit_urls(urls, %r{^svn\+http://}) do |_, _|
          problem "Use of the \"svn+http://\" scheme is deprecated, pass `using: :svn` instead"
        end

        audit_urls(mirrors, /.*/) do |_, mirror|
          urls.each do |url|
            url_string = string_content(parameters(url).fetch(0))
            next unless url_string.eql?(mirror)

            problem "URL should not be duplicated as a mirror: #{url_string}"
          end
        end

        urls += mirrors

        # Check a variety of SSL/TLS URLs that don't consistently auto-redirect
        # or are overly common errors that need to be reduced & fixed over time.
        http_to_https_patterns = Regexp.union([%r{^http://ftp\.gnu\.org/},
                                               %r{^http://ftpmirror\.gnu\.org/},
                                               %r{^http://download\.savannah\.gnu\.org/},
                                               %r{^http://download-mirror\.savannah\.gnu\.org/},
                                               %r{^http://(?:[^/]*\.)?apache\.org/},
                                               %r{^http://code\.google\.com/},
                                               %r{^http://fossies\.org/},
                                               %r{^http://mirrors\.kernel\.org/},
                                               %r{^http://mirrors\.ocf\.berkeley\.edu/},
                                               %r{^http://(?:[^/]*\.)?bintray\.com/},
                                               %r{^http://tools\.ietf\.org/},
                                               %r{^http://launchpad\.net/},
                                               %r{^http://github\.com/},
                                               %r{^http://bitbucket\.org/},
                                               %r{^http://anonscm\.debian\.org/},
                                               %r{^http://cpan\.metacpan\.org/},
                                               %r{^http://hackage\.haskell\.org/},
                                               %r{^http://(?:[^/]*\.)?archive\.org},
                                               %r{^http://(?:[^/]*\.)?freedesktop\.org},
                                               %r{^http://(?:[^/]*\.)?mirrorservice\.org/},
                                               %r{^http://downloads?\.sourceforge\.net/}])
        audit_urls(urls, http_to_https_patterns) do |_, url, index|
          # It's fine to have a plain HTTP mirror further down the mirror list.
          https_url = url.dup.insert(4, "s")
          https_index = T.let(nil, T.nilable(Integer))
          audit_urls(urls, https_url) do |_, _, found_https_index|
            https_index = found_https_index
          end
          problem "Please use https:// for #{url}" if !https_index || https_index > index
        end

        audit_urls(mirrors,
                   %r{^https?://(?:[^/]*\.)?apache\.org/dyn/closer\.(?:cgi|lua)\?path=/?(.*)}i) do |match, mirror|
          problem "#{mirror} should be: https://archive.apache.org/dist/#{match[1]}"
        end

        audit_urls(urls, %r{^http://search\.mcpan\.org/CPAN/(.*)}i) do |match, url|
          problem "#{url} should be: https://cpan.metacpan.org/#{match[1]}"
        end

        audit_urls(urls, %r{^(?:http|ftp)://ftp\.gnome\.org/pub/gnome/(.*)}i) do |match, url|
          problem "#{url} should be: https://download.gnome.org/#{match[1]}"
        end

        audit_urls(urls, %r{^git://anonscm\.debian\.org/users/(.*)}i) do |match, url|
          problem "#{url} should be: https://anonscm.debian.org/git/users/#{match[1]}"
        end

        # Prefer HTTP/S when possible over FTP protocol due to possible firewalls.
        audit_urls(urls, %r{^ftp://ftp\.mirrorservice\.org}) do |_, url|
          problem "Please use https:// for #{url}"
        end

        audit_urls(urls, %r{^ftp://ftp\.cpan\.org/pub/CPAN(.*)}i) do |match_obj, url|
          problem "#{url} should be: http://search.cpan.org/CPAN#{match_obj[1]}"
        end
      end

      sig {
        params(
          urls:           T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)],
          livecheck_urls: T::Array[String],
        ).void
      }
      def audit_archive_urls(urls, livecheck_urls: [])
        # SourceForge url patterns
        audit_urls(urls, %r{^https?://.*\b(?:sourceforge|sf)\.(?:com|net)}) do |_, url|
          # Skip if the URL looks like a SVN repository.
          next if url.include? "/svnroot/"
          next if url.include? "svn.sourceforge"
          next if url.include? "/p/"

          if url =~ /(\?|&)use_mirror=/
            problem "Don't use \"#{Regexp.last_match(1)}use_mirror\" in SourceForge URLs (`url` is #{url})."
          end

          problem "Don't use \"/download\" in SourceForge URLs (`url` is #{url})." if url.end_with?("/download")

          check_sourceforge_url(livecheck_urls, url)

          if url.match?(%r{^https?://prdownloads\.})
            problem "Don't use \"prdownloads\" in SourceForge URLs (`url` is #{url})."
          end

          if url.match?(%r{^http://\w+\.dl\.})
            problem "Don't use specific \"dl\" mirrors in SourceForge URLs (`url` is #{url})."
          end

          # sf.net does HTTPS -> HTTP redirects.
          if url.match?(%r{^https?://downloads?\.sf\.net})
            problem "Use \"https://downloads.sourceforge.net\" instead of \"downloads.sf.net\" (`url` is #{url})"
          end
        end

        # Debian has many secure mirrors so don't use the insecure one.
        audit_urls(urls, %r{^http://http\.debian\.net/debian/(.*)}i) do |match, _|
          problem <<~EOS
            Use a secure Debian mirror, e.g.
              https://deb.debian.org/debian/#{match[1]}
          EOS
        end

        # Check to use canonical URLs for Debian packages
        noncanon_deb_pattern =
          Regexp.union([%r{^https://mirrors\.kernel\.org/debian/},
                        %r{^https://mirrors\.ocf\.berkeley\.edu/debian/},
                        %r{^https://(?:[^/]*\.)?mirrorservice\.org/sites/ftp\.debian\.org/debian/}])
        audit_urls(urls, noncanon_deb_pattern) do |_, url|
          problem "Please use https://deb.debian.org/debian/ for #{url}"
        end

        # Check for new-url Google Code download URLs, https:// is preferred
        audit_urls(urls, %r{^http://code\.google\.com/}) do |_, url|
          problem "Please use https:// for #{url}"
        end

        # Check for `git://` GitHub repository URLs, https:// is preferred.
        audit_urls(urls, %r{^git://[^/]*github\.com/}) do |_, url|
          problem "Please use https:// for #{url}"
        end

        # Check for `http://` GitHub repository URLs, https:// is preferred.
        audit_urls(urls, %r{^http://github\.com/.*\.git$}) do |_, url|
          problem "Please use https:// for #{url}"
        end

        # Check for default branch GitHub archives.
        if @type == :formula
          tarball_gh_pattern = %r{^https://github\.com/.*archive/(?:main|master)\.(?:tar\.gz|zip)$}
          audit_urls(urls, tarball_gh_pattern) do
            problem "Use versioned rather than branch tarballs for stable checksums."
          end
        end

        # Use new-style archive downloads.
        audit_urls(urls, %r{https://.*github.*/(?:tar|zip)ball/}) do |_, url|
          next if url.end_with?(".git")

          problem "Use /archive/ URLs for GitHub tarballs (`url` is #{url})."
        end

        audit_urls(
          urls,
          %r{https://.*github.+/archive/(?![a-fA-F0-9]{40})(?!refs/(?:tags|heads)/)(.*)\.tar\.gz$},
        ) do |match, url|
          next if url.end_with?(".git")

          problem %Q(Use "refs/tags/#{match[1]}" or "refs/heads/#{match[1]}" for GitHub references (`url` is #{url}).)
        end

        # Don't use GitHub .zip files
        audit_urls(urls, %r{https://.*github.*/(?:archive|releases)/.*\.zip$}) do |_, url|
          next if url.match? %r{raw\.githubusercontent\.com/.*/.*/(main|master|HEAD)/}
          next if url.include?("releases/download")
          next if url.include?("desktop.githubusercontent.com/releases/")

          problem "Use GitHub tarballs rather than zipballs (`url` is #{url})."
        end

        # Don't use GitHub codeload URLs
        audit_urls(urls, %r{https?://codeload\.github\.com/(.+)/(.+)/(?:tar\.gz|zip)/(.+)}) do |match, url|
          problem <<~EOS
            Use GitHub archive URLs:
              https://github.com/#{match[1]}/#{match[2]}/archive/#{match[3]}.tar.gz
            Rather than codeload:
              #{url}
          EOS
        end

        # Check for Maven Central URLs, prefer HTTPS redirector over specific host
        audit_urls(urls, %r{https?://(?:central|repo\d+)\.maven\.org/maven2/(.+)$}) do |match, url|
          problem "#{url} should be: https://search.maven.org/remotecontent?filepath=#{match[1]}"
        end
      end

      private

      sig { params(livecheck_urls: T::Array[String], url: String).void }
      def check_sourceforge_url(livecheck_urls, url)
        return if !url.match?(%r{^https?://(sourceforge|sf)\.}) || livecheck_urls.include?(url)

        problem "Use \"https://downloads.sourceforge.net\" to get geolocation (`url` is #{url})."
      end
    end
  end
end
