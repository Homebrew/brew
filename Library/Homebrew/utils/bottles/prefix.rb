# typed: strict
# frozen_string_literal: true

module Utils
  module Bottles
    class Tag
      sig { returns(String) }
      def default_prefix
        prefix = if linux?
          HOMEBREW_LINUX_DEFAULT_PREFIX
        elsif standardized_arch == :arm64
          HOMEBREW_MACOS_ARM_DEFAULT_PREFIX
        else
          HOMEBREW_DEFAULT_PREFIX
        end
        raise "No default prefix is known for #{self}: HOMEBREW_*_DEFAULT_PREFIX is unset" if prefix.nil?

        prefix
      end

      sig { returns(String) }
      def default_cellar
        if linux?
          Homebrew::DEFAULT_LINUX_CELLAR
        elsif standardized_arch == :arm64
          Homebrew::DEFAULT_MACOS_ARM_CELLAR
        else
          Homebrew::DEFAULT_MACOS_CELLAR
        end
      end

      sig { returns(T.nilable(String)) }
      def padded_prefix
        if linux?
          case standardized_arch
          when :arm64 then Homebrew::LINUX_ARM64_BOTTLE_PREFIX
          when :x86_64 then Homebrew::LINUX_X86_64_BOTTLE_PREFIX
          end
        elsif macos? && standardized_arch == :arm64
          Homebrew::MACOS_ARM64_BOTTLE_PREFIX
        end
      end
    end
  end
end
