# typed: strict
# frozen_string_literal: true

require "utils/user"
require "utils/output"
require "cask/caskroom/migration"
require "cask/caskroom/permissions"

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
      rescue
        # Don't blow up because of a single unavailable cask.
        nil
      end.select(&:installed?).uniq(&:full_name)
    end
  end
end

require "extend/os/cask/caskroom"
