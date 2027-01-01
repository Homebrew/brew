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
             mode: T.nilable(Symbol), license: T.nilable(String), fetch: T::Boolean, head: T::Boolean,
             jsonc: T::Boolean).void
    }
    def initialize(url:, name: nil, version: nil, tap: nil, mode: nil, license: nil, fetch: false, head: false,
                   jsonc: false)
      @url = url
      @mode = mode
      @license = license
      @fetch = fetch

      tap = Tap.fetch(tap.presence || "homebrew/core")
      @tap = T.let(tap, Tap)
      @jsonc = jsonc

      if (match_github = url.match(%r{github\.com/(?<user>[^/]+)/(?<repo>[^/]+).*})) &&
         (user = match_github[:user]) && (repository = match_github[:repo])
        name, head = github_name_and_head(repository, user, name, head:)
      elsif name.blank?
        name = name_from_url(url)
        odebug "name from url: #{name}"
      end
      @name = T.let(name, String)
      @head = head
      validate_jsonc! if jsonc

      resolved_version = version.blank? ? Version::NULL : Version.new(version)
      @version = T.let(resolved_version, Version)
      @version_in_url = T.let(false, T::Boolean)

      detect_version_in_url

      if fetch && user && repository
        github = GitHub.repository(user, repository)

        use_latest_github_release(user, repository) if @version.blank? && !@version_in_url && !head
      end
      @github = T.let(github, T.untyped)

      @sha256 = T.let(nil, T.nilable(String))
      @desc = T.let("", String)
      @homepage = T.let(nil, T.nilable(String))
    end

    sig { void }
    def verify_tap_available!
      raise TapUnavailableError, @tap.name unless @tap.installed?
    end

    sig { returns(T.nilable(String)) }
    def name_error
      class_name = Formulary.class_s(name)
      reason = if !name.match?(/\A#{HOMEBREW_TAP_FORMULA_NAME_REGEX}\z/o)
        "Use only letters, digits and the characters + - . _ @."
      elsif !class_name.match?(/\A[A-Z]/)
        "Ruby class names must start with an uppercase letter."
      elsif !class_name.match?(/\A\w+\z/) || %w[BEGIN END].include?(class_name)
        "#{class_name.inspect} is not a valid Ruby class name."
      end
      "Invalid formula name #{name.inspect}.\n#{reason}" if reason
    end

    sig { returns(Pathname) }
    def write_formula!
      if (error = name_error)
        odie "#{error}\nChoose a different name with `--set-name`."
      end

      path = @tap.new_formula_path(@name)
      raise "#{path} already exists" if path.exist?
      if @tap.core_tap? && path.sub_ext(".jsonc").exist?
        raise "#{path.sub_ext(".jsonc")} already exists"
      end

      if @version.blank? && !@version_in_url
        odie "Version cannot be determined from URL. Explicitly set the version with `--set-version` instead."
      end

      if @fetch
        unless @head
          r = Resource.new
          r.url(@url)
          r.owner = self
          filepath = r.fetch
          html_doctype_prefix = "<!doctype html"
          # Number of bytes to read from file start to ensure it is not HTML.
          # HTML may start with arbitrary number of whitespace lines.
          bytes_to_read = 100
          if File.read(filepath, bytes_to_read).strip.downcase.start_with?(html_doctype_prefix)
            raise "Downloaded URL is not archive"
          end

          # The missing-checksum warning during the fetch above has already
          # hashed the file, so reuse its digest.
          @sha256 = T.let(Downloadable.verification_cache.sha256(filepath), T.nilable(String))
        end

        if @github
          # Convert null to empty string. Strip trailing dot if present.
          @desc = @github["description"].to_s.delete_suffix(".")
          @homepage = @github["homepage"].presence || "https://github.com/#{@github["full_name"]}"
          @license ||= @github["license"]["spdx_id"] if @github["license"]
        end
      end

      path.dirname.mkpath
      if @jsonc
        path = path.sub_ext(".jsonc")
        path.write(JSON.pretty_generate(json_template(path.stem)) << "\n")
        return path
      end

      path.write ERB.new(<<~'ERB', trim_mode: "<>").result(binding)
        # Documentation: https://docs.brew.sh/Formula-Cookbook
        #                https://docs.brew.sh/rubydoc/Formula
        # PLEASE REMOVE ALL GENERATED COMMENTS BEFORE SUBMITTING YOUR PULL REQUEST.
        class <%= Formulary.class_s(name) %> < Formula
        <% if @mode == :python %>
          include Language::Python::Virtualenv

        <% end %>
          desc <%= @desc.inspect %>
          homepage <%= @homepage.to_s.inspect %>
        <% unless @head %>
          url <%= @url.inspect %>
        <% unless @version_in_url %>
          version <%= @version.to_s.delete_prefix("v").inspect %>
        <% end %>
          sha256 <%= @sha256.to_s.inspect %>
        <% end %>
          license <%= @license.to_s.inspect %>
        <% if @head %>
          head <%= @url.inspect %>
        <% end %>

        <% if @mode == :cabal %>
          depends_on "cabal-install" => :build
          depends_on "ghc" => :build
          depends_on "gmp"

          uses_from_macos "libffi"
        <% elsif @mode == :cmake %>
          depends_on "cmake" => :build
        <% elsif @mode == :crystal %>
          depends_on "crystal" => :build
        <% elsif @mode == :go %>
          depends_on "go" => :build
        <% elsif @mode == :meson %>
          depends_on "meson" => :build
          depends_on "ninja" => :build
        <% elsif @mode == :node %>
          depends_on "node"
        <% elsif @mode == :perl %>
          uses_from_macos "perl"

          # Add CPAN dependencies as resources
          # resource "" do
          #   url ""
          #   sha256 ""
          # end
        <% elsif @mode == :python %>
          depends_on <%= latest_versioned_formula("python").inspect %>
        <% elsif @mode == :ruby %>
          depends_on "ruby"
        <% elsif @mode == :rust %>
          depends_on "rust" => :build
        <% elsif @mode == :zig %>
          depends_on "zig" => :build
        <% elsif @mode.nil? %>
          # depends_on "cmake" => :build
        <% end %>

        <% if [:node, :python].exclude? @mode %>
          deny_network_access!

        <% end %>
        <% if @mode == :cabal %>
          def fetch
            system "cabal", "v2-update"
            system "cabal", "v2-install", "--only-download", *std_cabal_v2_args
          end

        <% elsif @mode == :crystal %>
          def fetch
            system "shards", "install", "--production", "--skip-postinstall"
          end

        <% elsif @mode == :go %>
          def fetch
            system "go", "mod", "download"
          end

        <% elsif @mode == :ruby %>
          def fetch
            ENV["BUNDLE_PATH"] = ".bundle"

            system "bundle", "cache", "--no-install"
          end

        <% elsif @mode == :rust %>
          def fetch
            system "cargo", "fetch", *std_cargo_fetch_args
          end

        <% elsif @mode == :zig %>
          def fetch
            system "zig", "build", "--fetch"
          end

        <% end %>
          def install
        <% if @mode == :cabal %>
            system "cabal", "v2-install", *std_cabal_v2_args
        <% elsif @mode == :cmake %>
            system "cmake", "-S", ".", "-B", "build", *std_cmake_args
            system "cmake", "--build", "build"
            system "cmake", "--install", "build"
        <% elsif @mode == :autotools %>
            # Remove unrecognized options if they cause configure to fail
            # https://docs.brew.sh/rubydoc/Formula.html#std_configure_args-instance_method
            system "./configure", "--disable-silent-rules", *std_configure_args
            system "make", "install" # if this fails, try separate make/make install steps
        <% elsif @mode == :crystal %>
            system "shards", "build", *std_shards_args
            bin.install <%= "bin/#{name}".inspect %>
        <% elsif @mode == :go %>
            system "go", "build", *std_go_args
        <% elsif @mode == :meson %>
            system "meson", "setup", "build", *std_meson_args
            system "meson", "compile", "-C", "build", "--verbose"
            system "meson", "install", "-C", "build"
        <% elsif @mode == :node %>
            system "npm", "install", *std_npm_args
            bin.install_symlink libexec.glob("bin/*")
        <% elsif @mode == :perl %>
            ENV.prepend_create_path "PERL5LIB", libexec/"lib/perl5"
            ENV.prepend_path "PERL5LIB", libexec/"lib"

            # Stage additional dependency (`Makefile.PL` style).
            # resource("").stage do
            #   system "perl", "Makefile.PL", "INSTALL_BASE=#{libexec}"
            #   system "make"
            #   system "make", "install"
            # end

            # Stage additional dependency (`Build.PL` style).
            # resource("").stage do
            #   system "perl", "Build.PL", "--install_base", libexec
            #   system "./Build"
            #   system "./Build", "install"
            # end

            bin.install name
            bin.env_script_all_files(libexec/"bin", PERL5LIB: ENV["PERL5LIB"])
        <% elsif @mode == :python %>
            virtualenv_install_with_resources
        <% elsif @mode == :ruby %>
            ENV["GEM_HOME"] = libexec

            system "bundle", "install", "--local"
            system "gem", "build", "#{name}.gemspec"
            system "gem", "install", "--ignore-dependencies", "#{name}-#{version}.gem"

            bin.install libexec/"bin/#{name}"
            bin.env_script_all_files(libexec/"bin", GEM_HOME: ENV["GEM_HOME"])
        <% elsif @mode == :rust %>
            system "cargo", "install", *std_cargo_args
        <% elsif @mode == :zig %>
            system "zig", "build", *std_zig_args
        <% else %>
            # Remove unrecognized options if they cause configure to fail
            # https://docs.brew.sh/rubydoc/Formula.html#std_configure_args-instance_method
            system "./configure", "--disable-silent-rules", *std_configure_args
            # system "cmake", "-S", ".", "-B", "build", *std_cmake_args
        <% end %>
          end

          test do
            # `test do` will create, run in and delete a temporary directory.
            #
            # This test will fail and we won't accept that. For Homebrew/homebrew-core
            # this will need to be a test that verifies the functionality of the
            # software. Run the test with `brew test <%= name %>`.
            #
            # The installed folder is not in the path, so use the entire path to any
            # executables being tested: `system bin/"program", "do", "something"`.
            system "false"
          end
        end
      ERB
      path
    end

    private

    sig { void }
    def validate_jsonc!
      raise UsageError, "JSONC formulae are only supported in homebrew/core." unless @tap.core_tap?
      raise UsageError, "JSONC formulae require a stable source archive." if @head

      require "formulary/tap_json"

      raise UsageError, "No JSONC template for --#{@mode}." if @mode && !Formulary::TapJSON::RECIPES.key?(@mode)
    end

    sig { void }
    def detect_version_in_url
      if @version.present?
        odebug "version from user: #{@version}"
      else
        @version_in_url = Version.detect(url).present?
        odebug "version in url: #{@version_in_url}"
      end
    end

    sig {
      params(repository: String, user: String, name: T.nilable(String), head: T::Boolean)
        .returns([String, T::Boolean])
    }
    def github_name_and_head(repository, user, name, head:)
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
      [name, head]
    end

    sig { params(url: String).returns(String) }
    def name_from_url(url)
      stem = Pathname.new(url).stem
      if stem.start_with?("index.cgi") && stem.include?("=")
        # special cases first
        # gitweb URLs e.g. http://www.codesrc.com/gitweb/index.cgi?p=libzipper.git;a=summary
        stem.rpartition("=").last
      else
        # e.g. http://digit-labs.org/files/tools/synscan/releases/synscan-5.02.tar.gz
        pathver = Version.parse(stem).to_s
        stem.sub(/[-_.]?#{Regexp.escape(pathver)}$/, "")
      end
    end

    sig { params(name: String).returns(Homebrew::PackageJSON::Data) }
    def json_template(name)
      mode = @mode || :autotools
      tools = case mode
      when :autotools then []
      when :meson then %w[meson ninja]
      else [mode.to_s]
      end
      {
        "name"       => name,
        "desc"       => @desc.presence,
        "homepage"   => @homepage.presence,
        "url"        => @url,
        "version"    => (@version.presence || Version.detect(@url)).to_s,
        "sha256"     => @sha256.to_s,
        "license"    => @license,
        "depends_on" => tools.presence&.to_h { |tool| [tool, "build"] },
        "install"    => Formulary::TapJSON::RECIPES.fetch(mode),
        "test"       => [{ "run" => "bin/#{name}", "args" => ["--version"] }],
      }.compact
    end

    sig { params(user: String, repository: String).void }
    def use_latest_github_release(user, repository)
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
      odebug "github: latest_release lookup failed: #{@url}"
    end

    sig { params(name: String).returns(String) }
    def latest_versioned_formula(name)
      name_prefix = "#{name}@"
      CoreTap.instance
             .formula_names
             .select { |f| f.start_with?(name_prefix) }
             .max_by { |v| Gem::Version.new(v.sub(name_prefix, "")) } || "python"
    end
  end
end
