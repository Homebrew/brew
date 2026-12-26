# typed: strict
# frozen_string_literal: true

require "bundle/package_type"

module Homebrew
  module Bundle
    ExtensionTypes = T.type_alias { T::Hash[Symbol, T::Boolean] }

    class Extension < Homebrew::Bundle::PackageType
      extend T::Helpers
      extend Utils::Output::Mixin

      abstract!

      sig { override.params(subclass: T.class_of(Homebrew::Bundle::PackageType)).void }
      def self.inherited(subclass)
        super
        Homebrew::Bundle.register_extension(T.cast(subclass, T.class_of(Homebrew::Bundle::Extension)))
      end

      sig {
        params(
          executable:   T.any(String, Pathname),
          args:         T::Array[String],
          print_stderr: T::Boolean,
        ).returns(String)
      }
      def self.command_output(executable, args:, print_stderr: false)
        SystemCommand.run!(executable, args:, print_stderr:).stdout
      end
      private_class_method :command_output

      sig { abstract.returns(String) }
      def self.banner_name; end

      sig { params(description: String).returns(String) }
      def self.switch_description(description)
        description
      end

      sig { params(name: String, options: Homebrew::Bundle::EntryInputOptions).returns(Dsl::Entry) }
      def self.entry(name, options = {})
        raise "unknown options(#{options.keys.inspect}) for #{type}" if options.present?

        Dsl::Entry.new(type, name)
      end

      sig { returns(String) }
      def self.flag
        type.to_s.tr("_", "-")
      end

      sig { returns(Symbol) }
      def self.predicate_method
        :"#{type}?"
      end

      sig { returns(String) }
      def self.package_manager_name
        flag
      end

      sig { returns(T::Boolean) }
      def self.package_manager_installed?
        package_manager_executable.present?
      end

      sig { returns(T.nilable(Pathname)) }
      def self.package_manager_executable
        which(package_manager_name, ORIGINAL_PATHS)
      end

      sig { returns(Pathname) }
      def self.package_manager_executable!
        package_manager_executable || raise("#{package_manager_name} is not installed")
      end

      sig { params(_executable: Pathname).returns(T::Hash[String, String]) }
      def self.package_manager_env(_executable)
        {}
      end

      sig {
        type_parameters(:U)
          .params(_blk: T.proc.params(executable: Pathname).returns(T.type_parameter(:U)))
          .returns(T.type_parameter(:U))
      }
      def self.with_package_manager_env(&_blk)
        executable = package_manager_executable!
        with_env(package_manager_env(executable)) { yield executable }
      end
    end

    require_relative "extension/capabilities"
    require_relative "extension/packages"
    require_relative "extension/installation"

    sig { params(extension: T.class_of(Extension)).void }
    def self.register_extension(extension)
      @extensions ||= T.let([], T.nilable(T::Array[T.class_of(Extension)]))
      @extensions.reject! { |registered| registered.name == extension.name }
      @extensions << extension
    end

    sig { returns(T::Array[T.class_of(Extension)]) }
    def self.extensions
      @extensions ||= T.let([], T.nilable(T::Array[T.class_of(Extension)]))
      @extensions
    end

    sig { params(type: T.any(Symbol, String)).returns(T.nilable(T.class_of(Extension))) }
    def self.extension(type)
      requested_type = type.to_sym
      extensions.find { |registered| registered.type == requested_type }
    end

    sig {
      params(
        type: T.any(Symbol, String),
      ).returns(T.nilable(T.class_of(PackageType)))
    }
    def self.installable(type)
      package_type(type) || extension(type)
    end
  end
end
