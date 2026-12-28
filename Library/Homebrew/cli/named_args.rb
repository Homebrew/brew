# typed: strict
# frozen_string_literal: true

require "cask/caskroom"
require "cli/args"
require "utils"
require "utils/output"

module Homebrew
  module CLI
    # Helper class for loading formulae/casks from named arguments.
    class NamedArgs < Array
      include Utils::Output::Mixin
      extend T::Generic

      Elem = type_member(:out) { { fixed: String } }

      sig { returns(Args) }
      attr_reader :parent

      sig {
        params(
          args:          String,
          parent:        Args,
          override_spec: T.nilable(Symbol),
          force_bottle:  T::Boolean,
          flags:         T::Array[String],
          cask_options:  T::Boolean,
          without_api:   T::Boolean,
        ).void
      }
      def initialize(
        *args,
        parent: Args.new,
        override_spec: nil,
        force_bottle: false,
        flags: [],
        cask_options: false,
        without_api: false
      )
        super(args)

        @override_spec = override_spec
        @force_bottle = force_bottle
        @flags = flags
        @cask_options = cask_options
        @without_api = without_api
        @parent = parent
      end

      private

      sig { type_parameters(:U).params(block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U)) }
      def with_api_env(&block)
        require "api/env"

        Homebrew::API.with_no_api_env_if_needed(@without_api, &block)
      end

      sig { params(method: Symbol).returns(T::Array[Keg]) }
      def formula_kegs(method)
        require "missing_formula"

        kegs = to_formulae_and_casks(only: :formula, method:).freeze
        T.cast(kegs, T::Array[Keg])
      rescue NoSuchKegError => e
        if (reason = MissingFormula.suggest_command(e.name, "uninstall"))
          $stderr.puts reason
        end
        raise
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config))
          .returns(T.nilable(Cask::Cask))
      }
      def load_untrusted_installed_cask(name, config: nil)
        return unless Homebrew::EnvConfig.require_tap_trust?

        require "trust"

        requested_tap, token = Tap.with_cask_token(name) || [nil, name]
        token = ::Utils.name_from_full_name(token)
        installed_cask = Cask::Cask.new(token, config:)
        installed_caskfile = installed_cask.installed_caskfile
        return unless installed_caskfile&.exist?

        installed_tap = installed_cask.tab.tap
        return unless installed_tap
        return if requested_tap && requested_tap != installed_tap
        return if Homebrew::Trust.trusted?(:cask, "#{installed_tap.name}/#{token}")

        if installed_caskfile.extname == ".json"
          return Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile, config:, api_fallback: false)
        end

        installed_cask_placeholder(name, config:)
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config), installed_caskfile: T.nilable(Pathname))
          .returns(Cask::Cask)
      }
      def installed_cask_placeholder(name, config:, installed_caskfile: nil)
        requested_tap, token = Tap.with_cask_token(name) || [nil, name]
        # A renamed cask can be installed under another token.
        installed_token = installed_caskfile ? Cask::CaskLoader.token_from_path(installed_caskfile) : token
        installed_tap = Cask::Cask.new(installed_token).tab.tap
        check_cask_tap(requested_tap, token, installed_tap) if requested_tap

        cask_version = Cask::Caskroom.cask_installed_version(installed_token)
        Cask::Cask.new(installed_token, tap: installed_tap || requested_tap, config:) do
          version cask_version if cask_version
        end
      end

      sig { params(requested_tap: Tap, token: String, installed_tap: T.nilable(Tap)).void }
      def check_cask_tap(requested_tap, token, installed_tap)
        return if !installed_tap || installed_tap == requested_tap

        raise Cask::TapCaskUnavailableError.new(requested_tap, token)
      end

      sig { params(name: String).returns(Formula) }
      def resolve_formula(name)
        Formulary.resolve(name, spec: @override_spec, force_bottle: @force_bottle, flags: @flags)
      end
    end

    require_relative "named_args/packages"
    require_relative "named_args/resolution"
    require_relative "named_args/paths"
    require_relative "named_args/kegs"
    require_relative "named_args/loading"
    require_relative "named_args/conflicts"
  end
end
