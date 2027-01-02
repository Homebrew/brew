# typed: strict
# frozen_string_literal: true

require "utils/user"
require "utils/output"

module Cask
  # Helper functions for interacting with the `Caskroom` directory.
  #
  # @api internal
  module Caskroom
    extend ::Utils::Output::Mixin

    CASKFILE_EXTENSIONS = %w[json internal.json rb].freeze

    sig { returns(Pathname) }
    def self.path
      @path ||= T.let(HOMEBREW_PREFIX/"Caskroom", T.nilable(Pathname))
    end

    # Return all paths for installed casks.
    sig { returns(T::Array[Pathname]) }
    def self.paths
      return [] unless path.exist?

      path.children.select { |p| p.directory? && !p.symlink? }
    end
    private_class_method :paths

    # Return all tokens for installed casks.
    sig { returns(T::Array[String]) }
    def self.tokens
      paths.map { |path| path.basename.to_s }
    end

    sig { returns(T::Boolean) }
    def self.any_casks_installed?
      paths.any?
    end

    sig { params(token: String).returns(T::Boolean) }
    def self.cask_installed?(token)
      !cask_installed_version(token).nil?
    end

    sig { params(token: String, old_tokens: T::Array[String]).returns(T.nilable(Pathname)) }
    def self.cask_installed_caskfile(token, old_tokens: [])
      # Check if the cask is installed with an old name.
      [token, *old_tokens].map { |cask_token| token_from_full_token(cask_token) }.uniq.each do |cask_token|
        caskroom_path = path/cask_token
        next if !caskroom_path.directory? || caskroom_path.symlink?

        timestamped_path = Pathname.glob((caskroom_path/".metadata/*/*").to_s).max_by { |p| p.basename.to_s }
        next unless timestamped_path

        caskfile = CASKFILE_EXTENSIONS.map { |ext| timestamped_path/"Casks/#{cask_token}.#{ext}" }
                                      .find(&:exist?)
        return caskfile if caskfile
      end

      nil
    end

    sig { params(token: String, old_tokens: T::Array[String]).returns(T.nilable(String)) }
    def self.cask_installed_version(token, old_tokens: [])
      return unless (caskfile = cask_installed_caskfile(token, old_tokens:))

      caskfile.dirname.dirname.dirname.basename.to_s
    end

    # Return tokens for Caskroom directories missing expected installed metadata.
    sig { returns(T::Array[String]) }
    def self.corrupt_cask_dirs
      paths.filter_map { |p| p.basename.to_s unless cask_with_metadata?(p) }
    end

    sig { params(cask_path: Pathname).returns(T::Boolean) }
    def self.cask_with_metadata?(cask_path)
      cask_path.glob(".metadata/*/*/Casks/*.{rb,json}").any?
    end
    private_class_method :cask_with_metadata?

    sig { params(token: String).returns(String) }
    def self.token_from_full_token(token)
      _, _, cask_token = token.split("/", 3)
      cask_token || token
    end

    # Resolve bare and tap-qualified dependencies, preferring current tokens over old ones.
    sig { params(casks: T::Array[Cask]).returns(T::Hash[String, Cask]) }
    def self.casks_by_name(casks)
      casks.each_with_object({}) do |cask, index|
        tap = cask.tap
        index[cask.token] = cask
        index["#{tap.name}/#{cask.token}"] = cask if tap
        cask.old_tokens.each do |token|
          index[token] ||= cask
          index["#{tap.name}/#{token}"] ||= cask if tap
        end
      end
    end

    # Get installed casks, optionally limited to specific Caskroom tokens.
    #
    # A Caskroom directory for a cask that has been renamed but not yet migrated loads
    # as the cask it was renamed to, so deduplicate to avoid listing it twice.
    #
    # @api internal
    sig { params(config: T.nilable(Config), tokens: T.nilable(T::Array[String])).returns(T::Array[Cask]) }
    def self.casks(config: nil, tokens: nil)
      tokens ||= self.tokens
      return [] if tokens.empty?

      require "cask/cask_loader"

      tokens.sort.filter_map do |token|
        # This is nested so that the rescue can catch errors from both branches
        begin
          CaskLoader.load_prefer_installed(token, config:, warn: false)
        rescue TapCaskAmbiguityError => e
          e.loaders.fetch(0).load(config:)
        end
      rescue Homebrew::UntrustedTapError
        begin
          installed_cask = Cask.new(token)
          installed_path = installed_cask.installed_caskfile
          next unless installed_path

          if installed_path.extname == ".json"
            CaskLoader.load_from_installed_caskfile(installed_path, config:, warn: false, api_fallback: false)
          elsif (installed_version = installed_cask.installed_version)
            Cask.new(token, tap: installed_cask.tab.tap, config:) do
              version installed_version
            end
          end
        rescue
          nil
        end
      rescue CaskUnreadableError
        raise if Context.current.metadata_only?

        nil
      rescue
        # Don't blow up because of a single unavailable cask.
        nil
      end.select(&:installed?).uniq(&:full_name)
    end

    sig { params(caskfile: Pathname).void }
    def self.migrate_caskfile_to_json(caskfile)
      require "cask/cask_loader"

      # Parse regular installed JSON so current files can be skipped and useful URL data can survive repairs.
      token = CaskLoader.token_from_path(caskfile)
      source_json = CaskLoader.load_installed_json(caskfile)

      # Recover missing receipt and legacy caskfile data before deciding what must be stored in the JSON.
      tab = CaskLoader.load_installed_tab(token)

      cask = load_cask_for_migration(caskfile)
      has_artifacts = source_json&.fetch("artifacts", nil).is_a?(Array) || tab.uninstall_artifacts.present?
      return if cask && current_installed_json?(source_json) && has_artifacts
      return if tab.uninstall_flight_blocks || preserve_ruby_caskfile?(caskfile, cask)

      cask ||= CaskLoader.recover_from_installed_caskfile(caskfile, tab:)
      return unless cask

      # Preserve the original version and artifacts whenever the receipt cannot reproduce them.
      version = cask.version.to_s
      uninstall_artifacts = cask.artifacts_list(uninstall_only: true)
      # Keep missing artifacts distinguishable from an intentional empty artifact list.
      return if !has_artifacts && uninstall_artifacts.empty?

      write_migrated_caskfile(caskfile, token, cask, tab, version, source_json:, uninstall_artifacts:)
    end

    sig {
      params(caskfile: Pathname, token: String, cask: Cask, tab: Tab, version: String,
             source_json: T.nilable(T::Hash[String, T.untyped]),
             uninstall_artifacts: T::Array[T::Hash[Symbol, T.untyped]])
        .void
    }
    private_class_method def self.write_migrated_caskfile(caskfile, token, cask, tab, version, source_json:,
                                                          uninstall_artifacts:)
      installed_json = cask.to_installed_json_hash
      source_url_specs = source_json&.fetch("url_specs", nil)
      installed_json["url_specs"] ||= source_url_specs if source_url_specs.is_a?(Hash)
      receipt_artifacts = tab.uninstall_artifacts.presence
      if receipt_artifacts.nil? || !artifacts_equivalent?(receipt_artifacts, uninstall_artifacts)
        installed_json["artifacts"] ||= uninstall_artifacts
      end
      installed_json["version"] = version if caskfile.dirname.dirname.dirname.basename.to_s != version

      replace_caskfile(caskfile, token, installed_json, version, uninstall_artifacts)
    end

    sig { params(caskfile: Pathname, cask: T.nilable(Cask)).returns(T::Boolean) }
    private_class_method def self.preserve_ruby_caskfile?(caskfile, cask)
      return true if cask&.uninstall_flight_blocks?
      return false if !Context.current.metadata_only? || caskfile.extname != ".rb"

      # Prism skips action blocks. A receipt alone cannot rule out omitted uninstall hooks or steps.
      source = cask&.source
      return true unless source

      _, body = Homebrew::RubyMetadata.cask(source)
      body&.breadth_first_search do |node|
        node.is_a?(Prism::CallNode) &&
          [:uninstall_preflight, :uninstall_postflight, :uninstall_preflight_steps, :uninstall_postflight_steps]
            .include?(node.name)
      end.present?
    end

    sig { params(caskfile: Pathname).returns(T.nilable(Cask)) }
    private_class_method def self.load_cask_for_migration(caskfile)
      if CaskLoader.installed_json_caskfile?(caskfile)
        CaskLoader.load_from_installed_caskfile(caskfile)
      else
        CaskLoader.from_path(caskfile)
      end
    rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError, NoMethodError,
           TypeError
      nil
    end

    # Installed JSON only supplements metadata available from the path or receipt: artifacts and version preserve
    # otherwise-lost installed values, while url_specs preserves an artifact's staged source path.
    sig { params(json: T.nilable(T::Hash[String, Object])).returns(T::Boolean) }
    def self.current_installed_json?(json)
      return false unless json

      json.all? do |key, value|
        case key
        when "artifacts" then value.nil? || value.is_a?(Array)
        when "version" then value.nil? || value.is_a?(String)
        when "url_specs" then value.nil? || value.is_a?(Hash)
        else false
        end
      end
    end
    private_class_method :current_installed_json?

    sig {
      params(caskfile: Pathname, token: String, installed_json: T::Hash[String, T.anything], version: String,
             uninstall_artifacts: T::Array[T.anything])
        .void
    }
    def self.replace_caskfile(caskfile, token, installed_json, version, uninstall_artifacts)
      # Replace the old metadata only after the new JSON reloads with the selected version and artifacts.
      json_caskfile = caskfile.dirname/"#{token}.json"
      original_contents = caskfile.read if caskfile == json_caskfile
      json_caskfile.atomic_write(JSON.pretty_generate(installed_json))
      begin
        # Only durable on-disk data may satisfy this check: the API fallback would mask a
        # migrated caskfile that lost its artifacts for as long as the API definition matches.
        migrated_cask = CaskLoader.load_from_installed_caskfile(json_caskfile, api_fallback: false)
        migrated_artifacts = migrated_cask.artifacts_list(uninstall_only: true)
        if migrated_cask.version.to_s != version ||
           !artifacts_equivalent?(migrated_artifacts, uninstall_artifacts)
          raise "migrated Cask metadata differs from the original after preserving version and artifacts"
        end
      rescue
        if original_contents
          json_caskfile.atomic_write(original_contents)
        elsif json_caskfile.exist?
          json_caskfile.unlink
        end
        raise
      end
      caskfile.unlink if caskfile != json_caskfile
    end
    private_class_method :replace_caskfile

    sig { params(first: T::Array[T.anything], second: T::Array[T.anything]).returns(T::Boolean) }
    def self.artifacts_equivalent?(first, second)
      # Installed JSON represents DSL values such as Pathnames and symbols as strings.
      JSON.parse(first.to_json).tally == JSON.parse(second.to_json).tally
    end

    sig { void }
    def self.ensure_caskroom_exists
      return if path.exist?

      if !path.parent.writable? && !ENV.key?("SUDO_ASKPASS") && $stdout.tty? && SystemCommand.sudo_available?
        ohai "Creating Caskroom directory: #{path}",
             "Using `sudo` to create it and set its ownership."
      end

      SystemCommand.run("mkdir", args: ["-p", path], sudo: nil)
      mode = "g+rwx"
      mode = "go-w" if expected_caskroom_group == shared_caskroom_group || expected_caskroom_group.match?(/\A\d+\z/)
      SystemCommand.run("chmod", args: [mode, path], sudo: nil)
      SystemCommand.run("chown", args: [User.current.to_s, path], sudo: nil)

      chgrp_path(path, nil) unless caskroom_group_correct?(path)
    end

    sig { returns(T.nilable(String)) }
    def self.shared_caskroom_group
      "staff"
    end

    sig { params(path: Pathname, sudo: T.nilable(T::Boolean)).void }
    def self.chgrp_path(path, sudo)
      SystemCommand.run("chgrp", args: [expected_caskroom_group, path], sudo:)
    end

    sig { params(path: Pathname).returns(T::Boolean) }
    def self.caskroom_group_correct?(path)
      group = expected_caskroom_group
      return path.stat.gid == group.to_i if group.match?(/\A\d+\z/)

      group = Etc.getgrnam(group)
      return false if group.nil?

      path.stat.gid == group.gid
    end

    @expected_caskroom_group = T.let(nil, T.nilable(String))

    class << self
      sig { params(expected_caskroom_group: T.nilable(String)).void }
      attr_writer :expected_caskroom_group
    end

    sig { returns(String) }
    def self.expected_caskroom_group
      if !Homebrew::EnvConfig.no_sudo? && (group = Etc.getgrnam("admin")) && Process.groups.include?(group.gid)
        return "admin"
      end

      Etc.getgrgid(Process.egid)&.name || Process.egid.to_s
    rescue ArgumentError
      Process.egid.to_s
    end
  end
end

require "extend/os/cask/caskroom"
