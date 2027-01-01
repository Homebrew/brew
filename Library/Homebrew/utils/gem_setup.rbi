# typed: strict
# frozen_string_literal: true

module Homebrew
  extend Utils::Output::Mixin
end

module Utils
  module GemSetup
    RUBY_BUNDLE_VENDOR_DIRECTORY = Pathname.new("").freeze
    GEM_GROUPS_FILE = Pathname.new("").freeze
    VENDOR_VERSION_FILE = Pathname.new("").freeze

    @bundle_installed_groups = T.let(nil, T.nilable(T::Array[String]))

    module Environment
      sig { returns(String) }
      def ruby_bindir; end

      sig { params(message: String).void }
      def ohai_if_defined(message); end

      sig { params(message: String).void }
      def opoo_if_defined(message); end

      sig { params(message: String).returns(T.noreturn) }
      def odie_if_defined(message); end

      sig { params(setup_path: T::Boolean).void }
      def setup_gem_environment!(setup_path: true); end

      sig { params(count: Integer).void }
      def remove_missing_bundler_load_paths!(count); end

      sig { void }
      def add_installed_bundler_load_paths!
        @bundler_load_paths = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { params(name: String, version: T.nilable(String), setup_gem_environment: T::Boolean).void }
      def install_gem!(name, version: nil, setup_gem_environment: true); end
    end

    module Groups
      sig { returns(T::Array[String]) }
      def valid_gem_groups; end

      sig { void }
      def forget_user_gem_groups!; end

      private

      sig { returns(String) }
      def gemfile; end

      sig { returns(Bundler::Definition) }
      def bundler_definition
        @bundler_definition = T.let(nil, T.nilable(Bundler::Definition))
      end

      sig { params(executable: String).returns(T.nilable(String)) }
      def find_in_path(executable); end

      sig { returns(T::Array[String]) }
      def user_gem_groups
        @user_gem_groups = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { params(groups: T::Array[String]).void }
      def write_user_gem_groups(groups); end

      sig { returns(Integer) }
      def user_vendor_version
        @user_vendor_version = T.let(nil, T.nilable(Integer))
      end
    end

    sig { params(only_warn_on_failure: T::Boolean, setup_path: T::Boolean, groups: T::Array[String]).void }
    def self.install_bundler_gems!(only_warn_on_failure: false, setup_path: true, groups: []); end

    sig { returns(Integer) }
    private_class_method def self.remove_incomplete_gem_specs; end
  end
end
