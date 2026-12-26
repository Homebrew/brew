# typed: strict
# frozen_string_literal: true

require "digest"
require "extend/object/deep_dup"
require "env_config"
require "json"
autoload :Sandbox, "sandbox"
require "tmpdir"
require "utils/output"

module Cask
  # Module containing all cask artifact classes.
  module Artifact
    # Abstract superclass for all artifacts.
    class AbstractArtifact
      extend T::Helpers
      extend ::Utils::Output::Mixin

      @english_name = T.let(nil, T.nilable(String))
      @english_article = T.let(nil, T.nilable(String))
      @dsl_key = T.let(nil, T.nilable(Symbol))

      abstract!

      include Comparable
      include ::Utils::Output::Mixin

      # T.anything or the union of all possible argument types would be better choice, but it's convenient to be
      # able to invoke `.inspect`, `.to_s`, etc. without the overhead of type guards.
      DirectivesType = T.type_alias { Object }
      sig { overridable.returns(String) }
      def self.english_name
        @english_name ||= to_s.sub(/^.*:/, "").gsub(/(.)([A-Z])/, '\1 \2')
      end

      sig { returns(String) }
      def self.english_article
        @english_article ||= /^[aeiou]/i.match?(english_name) ? "an" : "a"
      end

      sig { overridable.returns(Symbol) }
      def self.dsl_key
        @dsl_key ||= to_s.sub(/^.*:/, "").gsub(/(.)([A-Z])/, '\1_\2').downcase.to_sym
      end

      sig { overridable.returns(Symbol) }
      def self.dirmethod
        @dirmethod ||= T.let(:"#{dsl_key}dir", T.nilable(Symbol))
      end

      sig { abstract.returns(String) }
      def summarize; end

      # Whether installation always requires elevated privileges.
      sig { overridable.returns(T::Boolean) }
      def requires_sudo? = false

      sig { returns(T::Hash[T.class_of(AbstractArtifact), Integer]) }
      def sort_order
        return @sort_order if @sort_order

        sort_order = [
          PreflightSteps,
          UninstallPreflightSteps,
          PreflightBlock,
          # The `uninstall` stanza should be run first, as it may
          # depend on other artifacts still being installed.
          Uninstall,
          GeneratedScript,
          Installer,
          # `pkg` should be run before `binary`, so
          # targets are created prior to linking.
          # `pkg` should be run before `app`, since an `app` could
          # contain a nested installer (e.g. `wireshark`).
          Pkg,
          [
            App,
            AppImage,
            Suite,
            Artifact,
            Colorpicker,
            Prefpane,
            Qlplugin,
            Mdimporter,
            Dictionary,
            Font,
            Service,
            InputMethod,
            InternetPlugin,
            KeyboardLayout,
            AudioUnitPlugin,
            VstPlugin,
            Vst3Plugin,
            ScreenSaver,
          ],
          [
            Binary,
            CommandWrapper,
          ],
          Manpage,
          [
            BashCompletion,
            ZshCompletion,
            FishCompletion,
            PwshCompletion,
          ],
          GeneratedCompletion,
          PostflightSteps,
          UninstallPostflightSteps,
          PostflightBlock,
          Zap,
        ].each_with_index.flat_map { |classes, i| Array(classes).map { |c| [c, i] } }.to_h
        @sort_order = T.let(sort_order, T.nilable(T::Hash[T.class_of(AbstractArtifact), Integer]))
        sort_order
      end

      sig { override.params(other: BasicObject).returns(T.nilable(Integer)) }
      def <=>(other)
        case other
        when AbstractArtifact
          return 0 if instance_of?(other.class)

          (sort_order[self.class] <=> sort_order[other.class]).to_i
        end
      end

      sig { returns(Cask) }
      attr_reader :cask

      sig { params(cask: Cask, dsl_args: T.anything).void }
      def initialize(cask, *dsl_args)
        @cask = cask
        @dirmethod = T.let(nil, T.nilable(Symbol))
        @dsl_args = T.let(dsl_args.deep_dup, T::Array[T.anything])
        @dsl_key = T.let(nil, T.nilable(Symbol))
        @english_article = T.let(nil, T.nilable(String))
        @english_name = T.let(nil, T.nilable(String))
        @sort_order = T.let(nil, T.nilable(T::Hash[T.class_of(AbstractArtifact), Integer]))
      end

      sig { returns(Config) }
      def config
        cask.config
      end

      sig { returns(String) }
      def to_s
        "#{summarize} (#{self.class.english_name})"
      end

      sig { returns(T::Array[T.anything]) }
      def to_args
        @dsl_args.compact_blank
      end
    end

    require_relative "abstract_artifact/scripts"
  end
end
