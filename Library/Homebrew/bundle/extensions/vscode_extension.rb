# typed: strict
# frozen_string_literal: true

require "bundle/extensions/extension"

module Homebrew
  module Bundle
    class VscodeExtension < Extension
      EXTENSION_ID_REGEX = /\A[a-z0-9][a-z0-9-]*\.[a-z0-9][a-z0-9._-]*\z/i

      sig { override.returns(Symbol) }
      def self.type = :vscode

      sig { override.returns(String) }
      def self.check_label = "VSCode Extension"

      sig { override.returns(String) }
      def self.banner_name = "VSCode (and forks/variants) extensions"

      sig { override.void }
      def self.reset!
        @extensions = T.let(nil, T.nilable(T::Array[String]))
        @installed_extensions = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { override.returns(T.nilable(String)) }
      def self.cleanup_heading
        "VSCode extensions"
      end

      sig { override.params(name: String, with: T.nilable(T::Array[String])).returns(Object) }
      def self.package_record(name, with: nil)
        _ = with

        name.downcase
      end

      sig { override.returns(T.nilable(Pathname)) }
      def self.package_manager_executable
        which("code", ORIGINAL_PATHS) ||
          which("codium", ORIGINAL_PATHS) ||
          which("cursor", ORIGINAL_PATHS) ||
          which("code-insiders", ORIGINAL_PATHS)
      end

      sig { returns(T::Array[String]) }
      def self.extensions
        extensions = @extensions
        return extensions if extensions

        @extensions = if (vscode = package_manager_executable)
          ENV["WSL_DISTRO_NAME"] = ENV.fetch("HOMEBREW_WSL_DISTRO_NAME", nil)
          command_output(vscode, args: ["--list-extensions"])
            .split("\n")
            .map(&:strip)
            .grep(EXTENSION_ID_REGEX, &:downcase)
        end
        return [] if @extensions.nil?

        @extensions
      end

      sig { override.returns(T::Array[String]) }
      def self.packages
        extensions
      end

      sig { override.returns(T::Array[String]) }
      def self.installed_packages
        installed_extensions
      end

      sig { returns(T::Array[String]) }
      def self.installed_extensions
        installed_extensions = @installed_extensions
        return installed_extensions if installed_extensions

        @installed_extensions = extensions.dup
      end

      sig { override.params(name: String, with: T.nilable(T::Array[String])).returns(T::Boolean) }
      def self.package_installed?(name, with: nil)
        _ = with

        installed_extensions.include?(name.downcase)
      end

      sig { params(entries: T::Array[Object]).returns(T::Array[String]) }
      def self.cleanup_items(entries)
        kept_extensions = entries.filter_map do |entry|
          entry = T.cast(entry, Dsl::Entry)
          entry.name.downcase if entry.type == type
        end

        return [].freeze if kept_extensions.empty?

        packages - kept_extensions
      end

      sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        Kernel.system(executable.to_s, "--uninstall-extension", name) == true
      end
    end

    require_relative "vscode_extension/installation"
  end
end
