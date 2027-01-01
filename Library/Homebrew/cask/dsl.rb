# typed: strict
# frozen_string_literal: true

require "autobump/dsl"
require "deprecate_disable/dsl"
require "homepage/dsl"
require "locale"
require "livecheck/dsl"
require "ruby_metadata/fields"
require "utils/output"
require "utils/path"

require "cask/artifact"
require "cask/artifact_set"

require "cask/caskroom"
require "cask/exceptions"

require "cask/dsl/base"
require "cask/dsl/caveats"
require "cask/dsl/conflicts_with"
require "cask/dsl/container"
require "cask/dsl/depends_on"
require "cask/dsl/postflight"
require "cask/dsl/preflight"
require "cask/dsl/rename"
require "cask/dsl/uninstall_postflight"
require "cask/dsl/uninstall_preflight"
require "cask/dsl/version"

require "cask/url"
require "cask/utils"

require "on_system"

module Cask
  # Class representing the domain-specific language used for casks.
  class DSL
    include ::Utils::Output::Mixin
    include ::Utils::Path
    include Autobump::DSL
    include DeprecateDisable::DSL
    include Homepage::DSL
    include Livecheck::DSL
    include Homebrew::RubyMetadata::Fields

    ORDINARY_ARTIFACT_CLASSES = [
      Artifact::Installer,
      Artifact::App,
      Artifact::AppImage,
      Artifact::Artifact,
      Artifact::AudioUnitPlugin,
      Artifact::Binary,
      Artifact::CommandWrapper,
      Artifact::Colorpicker,
      Artifact::Dictionary,
      Artifact::Font,
      Artifact::GeneratedScript,
      Artifact::InputMethod,
      Artifact::InternetPlugin,
      Artifact::KeyboardLayout,
      Artifact::Manpage,
      Artifact::Pkg,
      Artifact::Prefpane,
      Artifact::Qlplugin,
      Artifact::Mdimporter,
      Artifact::ScreenSaver,
      Artifact::Service,
      Artifact::StageOnly,
      Artifact::Suite,
      Artifact::VstPlugin,
      Artifact::Vst3Plugin,
      Artifact::BashCompletion,
      Artifact::ZshCompletion,
      Artifact::FishCompletion,
      Artifact::PwshCompletion,
      Artifact::GeneratedCompletion,
      Artifact::Uninstall,
      Artifact::Zap,
    ].freeze

    activatable_artifact_classes = ORDINARY_ARTIFACT_CLASSES - [Artifact::StageOnly]
    ACTIVATABLE_ARTIFACT_CLASSES = T.let(activatable_artifact_classes.freeze, T::Array[T.class_of(Artifact::AbstractArtifact)])

    ARTIFACT_BLOCK_CLASSES = [
      Artifact::PreflightBlock,
      Artifact::PostflightBlock,
    ].freeze

    INSTALL_STEP_ARTIFACT_CLASSES = [
      Artifact::PreflightSteps,
      Artifact::PostflightSteps,
      Artifact::UninstallPreflightSteps,
      Artifact::UninstallPostflightSteps,
    ].freeze

    artifact_dsl_methods = Set.new([
      *ORDINARY_ARTIFACT_CLASSES.map(&:dsl_key),
      *ARTIFACT_BLOCK_CLASSES.flat_map { |klass| [klass.dsl_key, klass.uninstall_dsl_key] },
      *INSTALL_STEP_ARTIFACT_CLASSES.map(&:dsl_key),
    ])
    ARTIFACT_DSL_METHODS = T.let(artifact_dsl_methods.freeze, T::Set[Symbol])

    DSL_METHODS = T.let(Set.new([
      :arch,
      :artifacts,
      :auto_updates,
      :caveats,
      :conflicts_with,
      :container,
      :desc,
      :depends_on,
      :homepage,
      :homepage_browsed,
      :language,
      :name,
      :os,
      :rename,
      :sha256,
      :staged_path,
      :url,
      :version,
      :appdir,
      :deprecate!,
      :deprecated?,
      :deprecation_date,
      :deprecation_reason,
      :deprecation_replacement_cask,
      :deprecation_replacement_formula,
      :deprecate_args,
      :disable!,
      :disabled?,
      :disable_date,
      :disable_reason,
      :disable_replacement_cask,
      :disable_replacement_formula,
      :disable_args,
      :livecheck,
      :livecheck_defined?,
      :no_autobump!,
      :autobump?,
      :no_autobump_message,
      :on_system_blocks_exist?,
      :on_os_blocks_exist?,
      :on_system_block_min_os,
    ]).freeze, T::Set[Symbol])

    include OnSystem::MacOSAndLinux

    sig { returns(Cask) }
    attr_reader :cask

    sig { returns(String) }
    attr_reader :token

    sig { returns(ArtifactSet) }
    attr_reader :artifacts

    sig { params(cask: Cask).void }
    def initialize(cask)
      # NOTE: `:"@#{stanza}"` variables set by `set_unique_stanza` must be
      # initialized to `nil`.
      @arch = T.let(nil, T.nilable(String))
      @arch_set_in_block = T.let(false, T::Boolean)
      @artifacts = T.let(ArtifactSet.new, ArtifactSet)
      @auto_updates = T.let(nil, T.nilable(T::Boolean))
      @auto_updates_set_in_block = T.let(false, T::Boolean)
      @cask = cask
      @caveats = T.let(DSL::Caveats.new(cask), DSL::Caveats)
      @conflicts_with = T.let(nil, T.nilable(DSL::ConflictsWith))
      @container = T.let(nil, T.nilable(DSL::Container))
      @container_set_in_block = T.let(false, T::Boolean)
      @depends_on = T.let(DSL::DependsOn.new, DSL::DependsOn)
      @depends_on_set_in_block = T.let(false, T::Boolean)
      @desc = T.let(nil, T.nilable(String))
      @desc_set_in_block = T.let(false, T::Boolean)
      @homepage = T.let(nil, T.nilable(String))
      @homepage_set_in_block = T.let(false, T::Boolean)
      @language_blocks = T.let({}, T::Hash[T::Array[String], Proc])
      @language_eval = T.let(nil, T.nilable(String))
      @livecheck = T.let(Livecheck.new(cask), Livecheck)
      @name = T.let([], T::Array[String])
      @no_autobump_defined = T.let(false, T::Boolean)
      @os = T.let(nil, T.nilable(String))
      @os_set_in_block = T.let(false, T::Boolean)
      @rename = T.let([], T::Array[DSL::Rename])
      @sha256 = T.let(nil, T.nilable(T.any(Checksum, Symbol)))
      @sha256_set_in_block = T.let(false, T::Boolean)
      @staged_path = T.let(nil, T.nilable(Pathname))
      @token = T.let(cask.token, String)
      @url = T.let(nil, T.nilable(URL))
      @url_set_in_block = T.let(false, T::Boolean)
      @version = T.let(nil, T.nilable(DSL::Version))
      @version_set_in_block = T.let(false, T::Boolean)

      # The included DSL modules set these lazily, so define them here to give
      # every instance the same object shape whichever stanzas a cask uses.
      @active_min_os = nil
      @deprecate_args = nil
      @deprecated = nil
      @deprecation_date = nil
      @deprecation_reason = nil
      @deprecation_replacement_cask = nil
      @deprecation_replacement_formula = nil
      @disable_args = nil
      @disable_date = nil
      @disable_reason = nil
      @disable_replacement_cask = nil
      @disable_replacement_formula = nil
      @disabled = nil
      @homepage_browsed = nil
      @livecheck_defined = nil
      @no_autobump_message = nil
      @on_os_blocks_exist = nil
      @on_system_block = nil
      @on_system_block_min_os = nil
      @on_system_blocks_exist = nil
    end

    sig { returns(T::Boolean) }
    def depends_on_set_in_block? = @depends_on_set_in_block
  end

  require_relative "dsl/metadata"
  require_relative "dsl/languages"
  require_relative "dsl/source"
  require_relative "dsl/requirements"
  require_relative "dsl/artifacts"
end

require "extend/os/cask/dsl"
