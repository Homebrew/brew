# typed: strict
# frozen_string_literal: true

require "utils/data"

require "timeout"

require "services/system"
require "utils/user"
require "cask/artifact/abstract_artifact"
require "cask/pkg"
require "cask/utils"
require "cask/utils/trash"
require "extend/hash/keys"
require "system_command"

module Cask
  module Artifact
    # Abstract superclass for uninstall artifacts.
    class AbstractUninstall < AbstractArtifact
      include SystemCommand::Mixin

      ORDERED_DIRECTIVES = [
        :early_script,
        :launchctl,
        :quit,
        :signal,
        :login_item,
        :kext,
        :script,
        :pkgutil,
        :delete,
        :trash,
        :rmdir,
      ].freeze

      METADATA_KEYS = [
        :on_upgrade,
      ].freeze

      UPGRADE_REINSTALL_SKIP_DIRECTIVES = [:signal].freeze

      LAUNCHCTL_SERVICE_NOT_FOUND_EXIT_CODE = 113

      sig { params(cask: Cask, directives: DirectivesType).returns(AbstractUninstall) }
      def self.from_args(cask, **directives)
        new(cask, **directives)
      end

      # Dispatches the directives of one or more `uninstall`/`zap` stanzas in a single
      # `ORDERED_DIRECTIVES` pass, the earlier stanza's first at each step, so that
      # zapping runs `zap` directives alongside the `uninstall` stanza's. Each stanza's
      # `deferred_directives` are skipped, and are the only ones run when `deferred:`.
      sig {
        params(
          artifacts: T::Array[AbstractUninstall],
          command:   T.class_of(SystemCommand),
          deferred:  T::Boolean,
          force:     T::Boolean,
          successor: T.nilable(Cask),
          upgrade:   T::Boolean,
          reinstall: T::Boolean,
          quit:      T::Boolean,
        ).void
      }
      def self.dispatch_directives(artifacts, command:, deferred: false, force: false, successor: nil,
                                   upgrade: false, reinstall: false, quit: true)
        ORDERED_DIRECTIVES.each do |directive_sym|
          next if directive_sym == :quit && !quit

          artifacts.each do |artifact|
            next if artifact.deferred_directives.include?(directive_sym) != deferred

            if (upgrade || reinstall) &&
               UPGRADE_REINSTALL_SKIP_DIRECTIVES.include?(directive_sym) &&
               Array(artifact.directives[:on_upgrade]).map { |name| name.to_s.to_sym }.exclude?(directive_sym)
              next
            end

            artifact.dispatch_uninstall_directive(directive_sym, command:, force:, successor:, upgrade:)
          end
        end
      end

      # Directives that wait until the cask's artifacts have been removed and its
      # `uninstall_postflight` steps have run, so that directories which held only
      # those artifacts are seen as empty.
      sig { overridable.returns(T::Array[Symbol]) }
      def deferred_directives = [:rmdir]

      sig { returns(T::Hash[Symbol, DirectivesType]) }
      attr_reader :directives

      sig { params(cask: Cask, directives: DirectivesType).void }
      def initialize(cask, **directives)
        @running_bundle_ids = T.let(nil, T.nilable(T::Array[String]))

        ::Utils::Data.assert_valid_keys(directives, *ORDERED_DIRECTIVES, *METADATA_KEYS)

        super
        directives[:signal] = Array(directives[:signal]).flatten.each_slice(2).to_a
        @directives = directives

        # This is already included when loading from the API.
        return if cask.loaded_from_api?
        return unless directives.key?(:kext)

        cask.caveats do
          T.bind(self, ::Cask::DSL::Caveats)
          kext
        end
      end

      sig { returns(T::Hash[Symbol, DirectivesType]) }
      def to_h
        directives.to_h
      end

      sig { override.returns(String) }
      def summarize
        to_h.flat_map { |key, val| Array(val).map { |v| "#{key.inspect} => #{v.inspect}" } }.join(", ")
      end

      sig { returns(T::Array[String]) }
      def bundle_ids_to_reopen
        @bundle_ids_to_reopen ||= T.let([], T.nilable(T::Array[String]))
      end

      # Runs this stanza's `directive_sym` directive, if it has one.
      # The `uninstall_*` methods are dispatched dynamically, so they take these
      # options uniformly and ignore the ones they do not need.
      sig {
        params(
          directive_sym: Symbol,
          command:       T.class_of(SystemCommand),
          force:         T::Boolean,
          successor:     T.nilable(Cask),
          upgrade:       T::Boolean,
        ).void
      }
      def dispatch_uninstall_directive(directive_sym, command:, force: false, successor: nil, upgrade: false)
        return unless directives.key?(directive_sym)

        args = directives[directive_sym]

        send(:"uninstall_#{directive_sym}", *(args.is_a?(Hash) ? [args] : args),
             command:, force:, successor:, upgrade:)
      end

      private

      sig { returns(Symbol) }
      def stanza
        self.class.dsl_key
      end
    end

    require_relative "abstract_uninstall/processes"
    require_relative "abstract_uninstall/launchctl"
    require_relative "abstract_uninstall/system"
    require_relative "abstract_uninstall/scripts"
    require_relative "abstract_uninstall/files"
  end
end

require "extend/os/cask/artifact/abstract_uninstall"
