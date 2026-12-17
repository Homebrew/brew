# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module UrlHelper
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

          if url.match?(%r{^https?://(sourceforge|sf)\.}) && !livecheck_urls.include?(url)
            problem "Use \"https://downloads.sourceforge.net\" to get geolocation (`url` is #{url})."
          end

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

        # Debian has an abundance of secure mirrors. Let's not pluck the insecure
        # one out of the grab bag.
        audit_urls(urls, %r{^http://http\.debian\.net/debian/(.*)}i) do |match, _|
          problem <<~EOS
            Please use a secure mirror for Debian URLs.
            We recommend:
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
    end
  end
end
