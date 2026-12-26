# typed: strict
# frozen_string_literal: true

require "json"
require "tsort"
require "utils"
require "utils/topological_hash"
require "utils/output"
require "bundle/package_type"
require "trust"

module Homebrew
  module Bundle
    class Brew < Homebrew::Bundle::PackageType
      extend Utils::Output::Mixin

      class << self
        sig {
          params(formulae_by_name: T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
            .returns(T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
        }
        attr_writer :formulae_by_name
      end

      sig { override.returns(Symbol) }
      def self.type = :brew

      sig { override.returns(String) }
      def self.check_label = "Formula"

      sig { override.params(subclass: T.class_of(Homebrew::Bundle::PackageType)).void }
      def self.inherited(subclass)
        return if subclass.name == "Homebrew::Bundle::Brew::Services"

        super
      end

      sig { override.void }
      def self.reset!
        require "bundle/brew_services"

        Homebrew::Bundle::Brew::Services.reset!
        @installed_formulae = T.let(nil, T.nilable(T::Array[String]))
        @outdated_formulae = T.let(nil, T.nilable(T::Array[String]))
        @pinned_formulae = T.let(nil, T.nilable(T::Array[String]))
        @formulae = T.let(nil, T.nilable(T::Array[T::Hash[Symbol, T.untyped]]))
        @formulae_by_full_name = T.let(nil, T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
        @formulae_by_name = T.let(nil, T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
        @formula_aliases = T.let(nil, T.nilable(T::Hash[String, String]))
        @formula_oldnames = T.let(nil, T.nilable(T::Hash[String, String]))
      end

      sig {
        override
          .params(name: String, no_upgrade: T::Boolean, verbose: T::Boolean, options: Homebrew::Bundle::EntryOption)
          .returns(T::Boolean)
      }
      def self.preinstall!(name, no_upgrade: false, verbose: false, **options)
        new(name, options).preinstall!(no_upgrade:, verbose:)
      end

      sig {
        override.params(name: String, preinstall: T::Boolean, no_upgrade: T::Boolean, verbose: T::Boolean,
                        force: T::Boolean, options: Homebrew::Bundle::EntryOption).returns(T::Boolean)
      }
      def self.install!(name, preinstall: true, no_upgrade: false, verbose: false, force: false, **options)
        new(name, options).install!(preinstall:, no_upgrade:, verbose:, force:)
      end

      # Override makes `name` a required argument unlike the parent's default-argument signature.
      # rubocop:disable Sorbet/AllowIncompatibleOverride
      sig {
        override(allow_incompatible: true).params(name: String, options: Homebrew::Bundle::EntryOptions).returns(String)
      }
      # rubocop:enable Sorbet/AllowIncompatibleOverride
      def self.install_verb(name, options = {})
        return "Reinstalling" if formula_tap_changed?(name)
        return "Pinning" if options[:pin] == true && formula_installed?(name) && !formula_pinned?(name)
        return "Installing" unless formula_upgradable?(name)

        "Upgrading"
      end

      sig { params(name: String, options: T::Hash[Symbol, T.untyped]).void }
      def initialize(name = "", options = {})
        @conflicts_with = T.let(nil, T.nilable(T::Array[String]))

        super()
        @full_name = name
        @name = T.let(Utils.name_from_full_name(name), String)
        args = options.fetch(:args, []).map { |arg| "--#{arg}" }
        @args = T.let(args, T::Array[String])
        @conflicts_with_arg = T.let(options.fetch(:conflicts_with, []), T::Array[String])
        @restart_service = T.let(options[:restart_service], T.nilable(T.any(Symbol, T::Boolean)))
        @start_service = T.let(options.fetch(:start_service, @restart_service), T.nilable(T.any(Symbol, T::Boolean)))
        @link = T.let(options.fetch(:link, nil), T.nilable(T.any(Symbol, T::Boolean)))
        @postinstall = T.let(options.fetch(:postinstall, nil), T.nilable(String))
        @version_file = T.let(options.fetch(:version_file, nil), T.nilable(String))
        @trusted = T.let(options.fetch(:trusted, false), T::Boolean)
        pin = options[:pin] == true
        @pin = T.let(pin, T::Boolean)
        @changed = T.let(nil, T.nilable(T::Boolean))
      end

      sig { override.params(name: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(name, no_upgrade:)
        formula = formula_name(name)
        options = formula_options(name)
        return super(formula, no_upgrade:) unless self.class.formula_installed_and_up_to_date?(formula, no_upgrade:)

        link_status = self.class.link_status_to_check(formula, options)
        return super(formula, no_upgrade:) if link_status.nil?

        link_status = link_status ? "linked" : "unlinked"
        "Formula #{formula} needs to be #{link_status}."
      end

      sig {
        override.params(
          entries:             T::Array[Dsl::Entry],
          exit_on_first_error: T::Boolean,
          no_upgrade:          T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Array[String])
      }
      def find_actionable(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        requested = instance_of?(Homebrew::Bundle::Brew) ? checkable_entries(entries) : format_checkable(entries)

        if exit_on_first_error
          exit_early_check(requested, no_upgrade:)
        else
          full_check(requested, no_upgrade:)
        end
      end
    end

    require_relative "brew/status"
    require_relative "brew/index"
    require_relative "brew/dump"
    require_relative "brew/dependencies"
    require_relative "brew/installation"
    require_relative "brew/changes"
    require_relative "brew/conflicts"
  end
end
