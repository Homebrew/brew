# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Packages
      sig {
        params(
          livecheck_url:       T.any(String, Symbol),
          package_or_resource: T.any(Formula, Cask::Cask, Resource),
        ).returns(String)
      }
      def livecheck_url_to_string(livecheck_url, package_or_resource)
        livecheck_url_string = case livecheck_url
        when String
          livecheck_url
        when :url
          if package_or_resource.is_a?(Cask::Cask) || package_or_resource.is_a?(Resource)
            package_or_resource.url&.to_s
          end
        when :head
          package_or_resource.head&.url if package_or_resource.is_a?(Formula)
        when :stable
          package_or_resource.stable&.url if package_or_resource.is_a?(Formula)
        when :homepage
          package_or_resource.homepage unless package_or_resource.is_a?(Resource)
        end

        if livecheck_url.is_a?(Symbol) && !livecheck_url_string
          raise ArgumentError, "`url #{livecheck_url.inspect}` does not reference a checkable URL"
        end

        livecheck_url_string
      end

      # Returns an Array containing the formula/cask/resource URLs that can be used by livecheck.
      sig { params(package_or_resource: T.any(Formula, Cask::Cask, Resource)).returns(T::Array[String]) }
      def checkable_urls(package_or_resource)
        urls = []

        case package_or_resource
        when Formula
          if (stable = package_or_resource.stable)
            urls << stable.url
            urls.concat(stable.mirrors)
          end
          head = package_or_resource.head
          urls << head.url if head
          urls << package_or_resource.homepage if package_or_resource.homepage
        when Cask::Cask
          urls << package_or_resource.url.to_s if package_or_resource.url
          urls << package_or_resource.homepage if package_or_resource.homepage
        when Resource
          urls << package_or_resource.url
        else
          T.absurd(package_or_resource)
        end

        urls.compact.uniq
      end

      # livecheck should fetch a URL using brewed curl if the formula/cask
      # contains a `stable`/`url` or `head` URL `using: :homebrew_curl` that
      # shares the same host or uses it as a parent domain.
      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), url: String).returns(T::Boolean) }
      def use_homebrew_curl?(formula_or_cask, url)
        host = url_host(url)
        return false unless host

        homebrew_curl_hosts = case formula_or_cask
        when Formula
          [formula_or_cask.stable, formula_or_cask.head].filter_map do |spec|
            next unless spec
            next if spec.using != :homebrew_curl
            next unless (spec_url = spec.url)

            url_host(spec_url)
          end
        when Cask::Cask
          cask_url = formula_or_cask.url
          return false if cask_url&.using != :homebrew_curl

          [url_host(cask_url.to_s)].compact
        end

        homebrew_curl_hosts.any? do |homebrew_curl_host|
          host == homebrew_curl_host ||
            host.end_with?(".#{homebrew_curl_host}") ||
            homebrew_curl_host.end_with?(".#{host}")
        end
      end

      private

      sig { params(url: String).returns(T.nilable(String)) }
      def url_host(url)
        URI.parse(url).host&.downcase
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
