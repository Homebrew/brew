# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig {
        params(
          current_version:   BumpVersionParser,
          new_version:       BumpVersionParser,
          multiple_versions: T::Hash[Symbol, T::Boolean],
          name:              String,
        ).returns(T::Array[String])
      }
      def version_args_for_bump(current_version:, new_version:, multiple_versions:, name:)
        version_args = T.let([], T::Array[String])

        if multiple_versions[:new]
          append_arch_version_args(version_args, current_version, new_version, multiple_versions)
        elsif multiple_versions[:current]
          if (new_version_general = new_version.general) && !message?(new_version_general)
            (BumpVersionParser::VERSION_SYMBOLS - [:general]).each do |arch|
              current_arch_version = current_version.public_send(arch)
              next if current_arch_version.blank? || new_version_general <= current_arch_version

              arch_flag = arch.to_s.tr("_", "-")
              version_args << "--version-#{arch_flag}=#{new_version_general}"
            end
          end

          opoo "`#{name}` needs to be manually updated using one version" if version_args.blank?
        elsif new_version.general
          version_args << "--version=#{new_version.general}"
        end

        version_args
      end

      sig {
        params(
          current_version: BumpVersionParser,
          new_version:     BumpVersionParser,
          formula_or_cask: T.any(Formula, Cask::Cask),
        ).returns(T::Hash[Symbol, T::Hash[Symbol, T::Boolean]])
      }
      def compare_versions(current_version, new_version, formula_or_cask)
        current_versions = {}
        new_versions = {}
        BumpVersionParser::VERSION_SYMBOLS.each do |type|
          current_version_value = current_version.public_send(type)
          if current_version_value
            current_versions[type] = Livecheck::LivecheckVersion.create(formula_or_cask, current_version_value)
          end

          new_version_value = new_version.public_send(type)
          if message?(new_version_value)
            # Store a string, so we can easily tell when a value is a message
            # rather than a version
            new_versions[type] = new_version_value.to_s
          elsif new_version_value
            new_versions[type] = Livecheck::LivecheckVersion.create(formula_or_cask, new_version_value)
          end
        end

        multiple_versions = {
          current: current_versions.length > 1,
          new:     new_versions.length > 1,
        }

        compare_version_types(current_versions, new_versions, multiple_versions)
      end

      sig { params(value: T.nilable(T.any(Version, Cask::DSL::Version, String))).returns(T::Boolean) }
      def message?(value)
        return false if !value.is_a?(Cask::DSL::Version) && !value.is_a?(String)

        value.match?(LIVECHECK_MESSAGE_REGEX)
      end

      private

      sig {
        params(version_args: T::Array[String], current_version: BumpVersionParser, new_version: BumpVersionParser,
               multiple_versions: T::Hash[Symbol, T::Boolean])
          .void
      }
      def append_arch_version_args(version_args, current_version, new_version, multiple_versions)
        (BumpVersionParser::VERSION_SYMBOLS - [:general]).each do |arch|
          new_arch_version = new_version.public_send(arch)
          next if new_arch_version.blank? || message?(new_arch_version)

          current_arch_version = if multiple_versions[:current]
            current_version.public_send(arch)
          else
            current_version.general
          end
          next if current_arch_version.blank? || new_arch_version <= current_arch_version

          arch_flag = arch.to_s.tr("_", "-")
          version_args << "--version-#{arch_flag}=#{new_arch_version}"
        end
      end

      sig {
        params(current_versions:  T::Hash[Symbol, Livecheck::LivecheckVersion],
               new_versions:      T::Hash[Symbol, T.any(String, Livecheck::LivecheckVersion)],
               multiple_versions: T::Hash[Symbol, T::Boolean])
          .returns(T::Hash[Symbol, T::Hash[Symbol, T::Boolean]])
      }
      def compare_version_types(current_versions, new_versions, multiple_versions)
        current_version_types = current_versions.keys
        new_version_types = new_versions.keys
        comparison_pairs = {}

        # Compare the same version types when shared by current/new versions
        (current_version_types & new_version_types).each do |type|
          comparison_pairs[type] = [current_versions[type], new_versions[type]]
        end

        # Compare current versions to `new_version.general` when the current
        # version differs by arch but the new version does not
        if multiple_versions[:current] && new_versions.key?(:general)
          (current_version_types - new_version_types).each do |type|
            comparison_pairs[type] ||= [current_versions[type], new_versions[:general]]
          end
        end

        # Compare `current_version.general` to the highest new version when the
        # current version does not differ by arch but the new version does
        if !comparison_pairs.key?(:general) &&
           current_versions.key?(:general) &&
           multiple_versions[:new]
          highest_new_version = (new_version_types - current_version_types).filter_map do |type|
            version = new_versions[type]
            next unless version.is_a?(Livecheck::LivecheckVersion)

            version
          end.max
          comparison_pairs[:general] = [current_versions[:general], highest_new_version]
        end

        newer_than_upstream = {}
        comparison_pairs.each do |version_type, (current_value, new_value)|
          newer_than_upstream[version_type] = if new_value.is_a?(Livecheck::LivecheckVersion)
            (current_value > new_value)
          else
            false
          end
        end

        { multiple_versions:, newer_than_upstream: }
      end
    end
  end
end
