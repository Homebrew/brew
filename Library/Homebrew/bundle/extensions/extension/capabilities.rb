# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Extension
      sig { returns(String) }
      def self.package_description
        check_label.downcase
      end

      sig { returns(T::Boolean) }
      def self.dump_supported?
        true
      end

      sig { returns(String) }
      def self.dump_disable_description
        "`dump` without #{banner_name}."
      end

      sig { returns(Symbol) }
      def self.dump_disable_env
        :"bundle_dump_no_#{type}"
      end

      sig { returns(Symbol) }
      def self.cleanup_disable_env
        :"bundle_cleanup_no_#{type}"
      end

      sig { returns(T::Boolean) }
      def self.dump_disable_supported?
        true
      end

      sig { returns(String) }
      def self.cleanup_disable_description
        "`cleanup` without #{banner_name}."
      end

      sig { returns(Symbol) }
      def self.dump_disable_predicate_method
        disable_predicate_method
      end

      sig { returns(Symbol) }
      def self.disable_predicate_method
        :"no_#{type}?"
      end

      sig { returns(T::Boolean) }
      def self.add_supported?
        true
      end

      sig { returns(T::Boolean) }
      def self.remove_supported?
        true
      end

      sig { returns(T::Boolean) }
      def self.install_supported?
        true
      end

      sig { override.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(String) }
      def self.install_verb(_name = "", _options = {})
        "Installing"
      end

      sig { returns(T.nilable(String)) }
      def self.cleanup_heading
        nil
      end

      sig { returns(T::Boolean) }
      def self.cleanup_supported?
        !cleanup_heading.nil?
      end
    end
  end
end
