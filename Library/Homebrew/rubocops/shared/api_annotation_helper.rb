# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    # Shared helpers for reading `@api public/internal/private` annotations
    # from source files at RuboCop runtime. Results are cached at the class
    # level so each file is parsed at most once per RuboCop invocation.
    module ApiAnnotationHelper
      # Taps that enforce stricter public API rules.
      OFFICIAL_TAPS = %w[
        homebrew-core
        homebrew-cask
      ].freeze

      CASK_API_FILES = %w[
        cask/cask.rb
        cask/dsl.rb
        cask/dsl/artifacts.rb
        cask/dsl/languages.rb
        cask/dsl/metadata.rb
        cask/dsl/requirements.rb
        cask/dsl/source.rb
        cask/dsl/version.rb
        cask/dsl/version/components.rb
      ].freeze

      # Source files whose `@api` annotations define the public API surface.
      API_SOURCE_FILES = T.let([
        *CASK_API_FILES,
        "formula.rb",
        "cask/cask/loading.rb",
        "cask/cask/names.rb",
        "cask/cask/outdated.rb",
        "cask/cask/temporary.rb",
        "utils/path.rb",
      ].freeze, T::Array[String])

      # Methods documented in docs/Formula-Cookbook.md mapped to their
      # defining source files (relative to Library/Homebrew/).
      # Validated by `Homebrew/PublicApiCookbook`
      # against rubydoc links in `docs/Formula-Cookbook.md`.
      FORMULA_COOKBOOK_METHODS = T.let({
        "cd"                    => "extend/pathname.rb",
        "change_make_var!"      => "utils/string_inreplace_extension.rb",
        "compatibility_version" => "formula.rb",
        "conflicts_with"        => "formula.rb",
        "dep"                   => "formula.rb",
        "depends_on"            => "formula.rb",
        "deprecated_option"     => "formula.rb",
        "deps"                  => "formula.rb",
        "desc"                  => "formula.rb",
        "change_dylib_id"       => "formula.rb",
        "env_script_all_files"  => "extend/pathname/scripts.rb",
        "fails_with"            => "formula.rb",
        "fetch"                 => "formula.rb",
        "post_install_steps"    => "formula.rb",
        "head"                  => "formula.rb",
        "homepage"              => "formula.rb",
        "install_symlink"       => "extend/pathname/installation.rb",
        "keg_only"              => "formula.rb",
        "libexec"               => "formula.rb",
        "license"               => "formula.rb",
        "option"                => "formula.rb",
        "patch"                 => "formula.rb",
        "resource"              => "formula.rb",
        "revision"              => "formula.rb",
        "sha256"                => "formula.rb",
        "stable"                => "formula.rb",
        "test"                  => "formula.rb",
        "testpath"              => "formula.rb",
        "url"                   => "formula.rb",
        "uses_from_macos"       => "formula.rb",
        "version"               => "formula.rb",
        "version_scheme"        => "formula.rb",
        "with_test_process"     => "formula_assertions.rb",
        "write_env_script"      => "extend/pathname/scripts.rb",
        "write_exec_script"     => "extend/pathname/scripts.rb",
        "write_jar_script"      => "extend/pathname/scripts.rb",
      }.freeze, T::Hash[String, String])

      # Methods documented in docs/Cask-Cookbook.md mapped to their
      # defining source files (relative to Library/Homebrew/).
      # Validated by `Homebrew/PublicApiCookbook`
      # against `@api public` annotations in cask source files.
      CASK_COOKBOOK_METHODS = T.let({
        "after_comma"          => "cask/dsl/version/components.rb",
        "app"                  => "cask/dsl/artifacts.rb",
        "appdir"               => "cask/dsl/artifacts.rb",
        "arch"                 => "cask/dsl/requirements.rb",
        "artifact"             => "cask/dsl/artifacts.rb",
        "auto_updates"         => "cask/dsl/metadata.rb",
        "before_comma"         => "cask/dsl/version/components.rb",
        "binary"               => "cask/dsl/artifacts.rb",
        "caveats"              => "cask/dsl/metadata.rb",
        "chomp"                => "cask/dsl/version/components.rb",
        "conflicts_with"       => "cask/dsl/requirements.rb",
        "container"            => "cask/dsl/source.rb",
        "csv"                  => "cask/dsl/version/components.rb",
        "depends_on"           => "cask/dsl/requirements.rb",
        "deprecate!"           => "cask/dsl/metadata.rb",
        "desc"                 => "cask/dsl/metadata.rb",
        "disable!"             => "cask/dsl/metadata.rb",
        "dots_to_hyphens"      => "cask/dsl/version.rb",
        "font"                 => "cask/dsl/artifacts.rb",
        "homepage"             => "cask/dsl/metadata.rb",
        "hyphens_to_dots"      => "cask/dsl/version.rb",
        "installer"            => "cask/dsl/artifacts.rb",
        "language"             => "cask/dsl/languages.rb",
        "livecheck"            => "cask/dsl/metadata.rb",
        "major"                => "cask/dsl/version/components.rb",
        "major_minor"          => "cask/dsl/version/components.rb",
        "major_minor_patch"    => "cask/dsl/version/components.rb",
        "manpage"              => "cask/dsl/artifacts.rb",
        "minor"                => "cask/dsl/version/components.rb",
        "minor_patch"          => "cask/dsl/version/components.rb",
        "name"                 => "cask/dsl/metadata.rb",
        "no_autobump!"         => "cask/dsl/metadata.rb",
        "no_dividers"          => "cask/dsl/version/components.rb",
        "no_dots"              => "cask/dsl/version.rb",
        "no_hyphens"           => "cask/dsl/version.rb",
        "no_underscores"       => "cask/dsl/version.rb",
        "patch"                => "cask/dsl/version/components.rb",
        "pkg"                  => "cask/dsl/artifacts.rb",
        "postflight"           => "cask/dsl/artifacts.rb",
        "preflight"            => "cask/dsl/artifacts.rb",
        "rename"               => "cask/dsl/source.rb",
        "service"              => "cask/dsl/artifacts.rb",
        "sha256"               => "cask/dsl/source.rb",
        "stage_only"           => "cask/dsl/artifacts.rb",
        "staged_path"          => "cask/dsl/artifacts.rb",
        "suite"                => "cask/dsl/artifacts.rb",
        "to_s"                 => "cask/cask.rb",
        "token"                => "cask/cask.rb",
        "uninstall"            => "cask/dsl/artifacts.rb",
        "uninstall_postflight" => "cask/dsl/artifacts.rb",
        "uninstall_preflight"  => "cask/dsl/artifacts.rb",
        "url"                  => "cask/dsl/source.rb",
        "version"              => "cask/dsl/source.rb",
        "zap"                  => "cask/dsl/artifacts.rb",
      }.freeze, T::Hash[String, String])

      # Methods listed in the "Service block methods" table of
      # docs/Formula-Cookbook.md. Defined in `service/`.
      # Validated by `Homebrew/PublicApiCookbook` against that table and against
      # the `@api public` annotations in `service/` (a 1:1 correspondence).
      SERVICE_COOKBOOK_METHODS = T.let(%w[
        cron
        environment_variables
        error_log_path
        input_path
        interval
        keep_alive
        launch_only_once
        log_path
        macos_legacy_timers
        name
        nice
        process_type
        require_root
        restart_delay
        root_dir
        run
        run_at_load
        run_type
        sockets
        stop_timeout
        throttle_interval
        working_dir
      ].to_set.freeze, T::Set[String])

      # Returns the set of method names annotated with a given `@api` level
      # (e.g. `"internal"`, `"private"`, `"public"`) in the given Ruby source file.
      sig { params(source_path: String, level: String).returns(T::Set[String]) }
      def self.methods_with_api_level(source_path, level)
        @api_method_cache = T.let(@api_method_cache, T.nilable(T::Hash[String, T::Set[String]]))
        @api_method_cache ||= {}
        cache_key = "#{source_path}:#{level}"
        return @api_method_cache.fetch(cache_key) if @api_method_cache.key?(cache_key)

        methods = T.let(Set.new, T::Set[String])
        return methods unless File.exist?(source_path)

        lines = File.readlines(source_path)
        lines.each_with_index do |line, idx|
          next if line.strip != "# @api #{level}"

          # Scan forward up to 5 lines for a def, attr_reader, or delegate
          (1..5).each do |offset|
            target_line = lines[idx + offset]&.strip
            break if target_line.blank?

            m = target_line.match(/\A(?:def\s+(?:self\.)?|attr_reader\s+:|attr_accessor\s+:)(\w+[!?]?)/) ||
                target_line.match(/\Adelegate\s+(\w+[!?]?):/)
            if m
              methods.add(m[1].to_s)
              break
            end
          end
        end

        @api_method_cache[cache_key] = methods.freeze
        methods
      end

      # Returns the Homebrew library root path (parent of rubocops/).
      sig { returns(String) }
      def self.homebrew_dir
        File.expand_path("../..", __dir__)
      end
    end
  end
end
