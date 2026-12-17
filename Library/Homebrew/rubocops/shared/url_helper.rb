# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"
require "rubocops/shared/archive_urls"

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
          if @type == :cask
            url_string_node = T.cast(url_node, RuboCop::AST::SendNode).first_argument
            url_string = url_node.source
          else
            url_string_node = parameters(url_node).first
            next unless url_string_node

            url_string = string_content(url_string_node)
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
            corrector.replace(url_parameter_node.source_range, "\"#{fixed}\"")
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
    end
  end
end
