# typed: strict
# frozen_string_literal: true

require "bundle/dsl"

module Homebrew
  module Bundle
    class PackageType
      extend T::Helpers

      abstract!

      sig { params(subclass: T.class_of(Homebrew::Bundle::PackageType)).void }
      def self.inherited(subclass)
        super
        return if subclass.name == "Homebrew::Bundle::Extension"

        Homebrew::Bundle.register_package_type(subclass)
      end

      sig { abstract.returns(Symbol) }
      def self.type; end

      sig { abstract.returns(String) }
      def self.check_label; end

      sig { returns(T::Boolean) }
      def self.dump_supported?
        true
      end

      sig { returns(T::Boolean) }
      def self.install_supported?
        true
      end

      sig { overridable.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(String) }
      def self.install_verb(_name = "", _options = {})
        "Installing"
      end

      sig { params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.batch_installable?(_name, _options = {})
        false
      end

      sig { params(_entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
      def self.install_batch!(_entries, verbose: false)
        _ = verbose

        raise NotImplementedError
      end

      sig { abstract.void }
      def self.reset!; end

      sig {
        abstract.params(
          name:       String,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.preinstall!(name, no_upgrade: false, verbose: false, **options); end

      sig {
        abstract.params(
          name:       String,
          preinstall: T::Boolean,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          options:    Homebrew::Bundle::EntryOption,
        ).returns(T::Boolean)
      }
      def self.install!(name, preinstall: true, no_upgrade: false, verbose: false, force: false, **options); end

      sig { abstract.returns(String) }
      def self.dump; end

      sig { params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
      def self.dump_output(describe: false, no_restart: false)
        _ = describe
        _ = no_restart

        dump
      end
    end

    require_relative "package_type/checks"

    sig { params(package_type: T.class_of(PackageType)).void }
    def self.register_package_type(package_type)
      @package_types ||= T.let([], T.nilable(T::Array[T.class_of(PackageType)]))
      @package_types.reject! { |registered| registered.name == package_type.name }
      @package_types << package_type
    end

    sig { returns(T::Array[T.class_of(PackageType)]) }
    def self.package_types
      @package_types ||= T.let([], T.nilable(T::Array[T.class_of(PackageType)]))
      @package_types
    end

    sig { params(type: T.any(Symbol, String)).returns(T.nilable(T.class_of(PackageType))) }
    def self.package_type(type)
      requested_type = type.to_sym
      package_types.find { |registered| registered.type == requested_type }
    end

    sig { returns(T::Array[T.class_of(PackageType)]) }
    def self.dump_package_types
      core_package_types = [:tap, :brew, :cask].filter_map { |type| package_type(type) }
      (core_package_types + (package_types - core_package_types)).uniq
    end
  end
end
