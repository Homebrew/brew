# typed: strict
# frozen_string_literal: true

require "utils/text"

require "formula_installer"
require "unpack_strategy"
require "utils/topological_hash"
require "utils/analytics"
require "utils/output"
require "utils/path"

require "api/cask_download"
require "cask/config"
require "cask/dsl"
require "cask/download"
require "cask/migrator"
require "cask/quarantine"
require "cask/tab"
require "trust"

module Cask
  # Installer for a {Cask}.
  class Installer
    extend ::Utils::Output::Mixin
    include ::Utils::Output::Mixin
    include ::Utils::Path

    sig { returns(::Cask::Cask) }
    attr_reader :cask

    sig {
      params(
        cask: ::Cask::Cask, command: T.class_of(SystemCommand), force: T::Boolean, adopt: T::Boolean,
        skip_cask_deps: T::Boolean, binaries: T::Boolean, verbose: T::Boolean, zap: T::Boolean,
        require_sha: T::Boolean, upgrade: T::Boolean, reinstall: T::Boolean,
        installed_on_request: T::Boolean, top_level: T::Boolean, verify_download_integrity: T::Boolean,
        quiet: T::Boolean, download_queue: Homebrew::DownloadQueue, defer_fetch: T::Boolean,
        default_uninstall_artifacts: T.nilable(ArtifactSet)
      ).void
    }
    def initialize(cask, command: SystemCommand, force: false, adopt: false,
                   skip_cask_deps: false, binaries: true, verbose: false,
                   zap: false, require_sha: false, upgrade: false, reinstall: false,
                   installed_on_request: true, top_level: true,
                   verify_download_integrity: true, quiet: false,
                   download_queue: Homebrew::DownloadQueue.default, defer_fetch: false,
                   default_uninstall_artifacts: nil)
      @metadata_subdir = T.let(nil, T.nilable(Pathname))

      @cask = cask
      @command = command
      @force = force
      @adopt = adopt
      @skip_cask_deps = skip_cask_deps
      @binaries = binaries
      @verbose = verbose
      @zap = zap
      @require_sha = require_sha
      @reinstall = reinstall
      @upgrade = upgrade
      @installed_on_request = installed_on_request
      @top_level = top_level
      @verify_download_integrity = verify_download_integrity
      @quiet = quiet
      @download_queue = download_queue
      @defer_fetch = defer_fetch
      # Restricts what `#uninstall` removes, for artifacts that are shared with a cask
      # which must be kept installed.
      @default_uninstall_artifacts = default_uninstall_artifacts
      @ran_prelude = T.let(false, T::Boolean)
      @cask_and_formula_dependencies = T.let(nil, T.nilable(T::Array[T.any(Formula, ::Cask::Cask)]))
      @dependency_cask_installers = T.let(nil, T.nilable(T::Array[Installer]))
      @dependency_formula_installers = T.let(nil, T.nilable(T::Array[FormulaInstaller]))
      @dependencies_enqueued = T.let(false, T::Boolean)
      @download_failed = T.let(false, T::Boolean)
      @installed_uninstall_artifacts_missing = T.let(false, T::Boolean)
    end

    sig { returns(T::Boolean) }
    def adopt? = @adopt

    sig { returns(T::Boolean) }
    def binaries? = @binaries

    sig { returns(T::Boolean) }
    def force? = @force

    sig { returns(T::Boolean) }
    def download_failed? = @download_failed

    sig { void }
    def download_failed! = @download_failed = true

    sig { returns(T::Array[Installer]) }
    def dependency_cask_installers = @dependency_cask_installers || []

    sig { returns(T::Boolean) }
    def installed_on_request? = @installed_on_request

    sig { returns(T::Boolean) }
    def quiet? = @quiet

    sig { returns(T::Boolean) }
    def reinstall? = @reinstall

    sig { returns(T::Boolean) }
    def require_sha? = @require_sha

    sig { returns(T::Boolean) }
    def skip_cask_deps? = @skip_cask_deps

    sig { returns(T::Boolean) }
    def upgrade? = @upgrade

    sig { returns(T::Boolean) }
    def verbose? = @verbose

    sig { returns(T::Boolean) }
    def zap? = @zap

    sig { params(cask: ::Cask::Cask).returns(T.nilable(String)) }
    def self.caveats(cask)
      odebug "Printing caveats"

      caveats = record_caveats(cask)
      return unless caveats

      <<~EOS
        #{ohai_title "Caveats"}
        #{caveats}
      EOS
    end

    sig { params(cask: ::Cask::Cask).returns(T.nilable(String)) }
    def self.record_caveats(cask)
      caveats = cask.caveats.to_s
      return if caveats.empty?

      Homebrew.messages.record_caveats(cask.token, caveats)
      caveats
    end
  end

  require_relative "installer/installation"
  require_relative "installer/download"
  require_relative "installer/artifacts"
  require_relative "installer/requirements"
  require_relative "installer/dependencies"
  require_relative "installer/metadata"
  require_relative "installer/removal"
  require_relative "installer/upgrade"
  require_relative "installer/restrictions"
  require_relative "installer/installed_cask"
end

require "extend/os/cask/installer"
