# typed: strict
# frozen_string_literal: true

require "digest"
require "downloadable"
require "erb"
require "utils/github"
require "utils/output"

module Homebrew
  # Class for generating a formula from a template.
  class FormulaCreator
    include Utils::Output::Mixin

    sig { returns(String) }
    attr_accessor :name

    sig { returns(Version) }
    attr_reader :version

    sig { returns(String) }
    attr_reader :url

    sig { returns(T::Boolean) }
    attr_reader :head

    sig {
      params(url: String, name: T.nilable(String), version: T.nilable(String), tap: T.nilable(String),
             mode: T.nilable(Symbol), license: T.nilable(String), fetch: T::Boolean, head: T::Boolean).void
    }
    def initialize(url:, name: nil, version: nil, tap: nil, mode: nil, license: nil, fetch: false, head: false)
      @url = url
      @mode = mode
      @license = license
      @fetch = fetch

      tap = if tap.blank?
        CoreTap.instance
      else
        Tap.fetch(tap)
      end
      @tap = T.let(tap, Tap)

      if (match_github = url.match(%r{github\.com/(?<user>[^/]+)/(?<repo>[^/]+).*})) &&
         (user = match_github[:user]) && (repository = match_github[:repo])
        if repository.end_with?(".git")
          # e.g. https://github.com/Homebrew/brew.git
          repository.delete_suffix!(".git")
          head = true
        end
        odebug "github: #{user} #{repository} head:#{head}"
        if name.blank?
          name = repository
          odebug "name from github: #{name}"
        end
      elsif name.blank?
        stem = Pathname.new(url).stem
        name = if stem.start_with?("index.cgi") && stem.include?("=")
          # special cases first
          # gitweb URLs e.g. http://www.codesrc.com/gitweb/index.cgi?p=libzipper.git;a=summary
          stem.rpartition("=").last
        else
          # e.g. http://digit-labs.org/files/tools/synscan/releases/synscan-5.02.tar.gz
          pathver = Version.parse(stem).to_s
          stem.sub(/[-_.]?#{Regexp.escape(pathver)}$/, "")
        end
        odebug "name from url: #{name}"
      end
      @name = T.let(name, String)
      @head = head

      resolved_version = version.blank? ? Version::NULL : Version.new(version)
      @version = T.let(resolved_version, Version)
      @version_in_url = T.let(false, T::Boolean)

      if @version.present?
        odebug "version from user: #{@version}"
      else
        @version_in_url = Version.detect(url).present?
        odebug "version in url: #{@version_in_url}"
      end

      if fetch && user && repository
        github = GitHub.repository(user, repository)

        if @version.blank? && !@version_in_url && !head
          begin
            tag = GitHub.get_latest_release(user, repository).fetch("tag_name")
            @url = "https://github.com/#{user}/#{repository}/archive/refs/tags/#{tag}.tar.gz"
            odebug "github: url changed to source archive #{@url}"

            # detect(@url) removes v prefix from tags, and new(tag) doesn't
            tag_version = Version.new(tag.delete_prefix("v"))
            if Version.detect(@url) == tag_version
              @version_in_url = true
            else
              @version = tag_version
              odebug "github: version #{@version} from tag"
            end
            odebug "version in url (github): #{@version_in_url}"
          rescue GitHub::API::HTTPNotFoundError
            odebug "github: latest_release lookup failed: #{url}"
          end
        end
      end
      @github = T.let(github, T.untyped)

      @sha256 = T.let(nil, T.nilable(String))
      @desc = T.let("", String)
      @homepage = T.let(nil, T.nilable(String))
      @license = T.let(nil, T.nilable(String))
    end
  end

  require_relative "formula_creator/creation"
end
