# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpCaskPr
      sig {
        params(
          cask:        Cask::Cask,
          new_hash:    T.nilable(T.any(String, Symbol)),
          new_version: BumpVersionParser,
          contents:    String,
        ).returns(String)
      }
      def replace_version_and_checksum(cask, new_hash, new_version, contents)
        cask_sourcefile_path = cask.sourcefile_path
        raise "unexpected nil cask.sourcefile_path" unless cask_sourcefile_path

        contents = split_root_version_and_checksum(cask, new_version, contents)

        old_cask = Homebrew::SimulateSystem.with(os: default_cask_os, arch: :arm) do
          Cask::CaskLoader.from_path(cask_sourcefile_path)
        end
        generate_system_options(cask, new_version).each do |os, arch, system, version_type|
          tag = Utils::Bottles::Tag.new(system: os, arch:)
          old_cask.refresh_for_tag(tag) do
            contents = bump_for_tag(contents, cask, old_cask, tag, system:, version_type:, new_version:, new_hash:)
          end
        end
        contents
      end

      sig {
        params(
          contents:  String,
          name:      Symbol,
          old_value: T.any(Numeric, String, Symbol),
          new_value: T.any(Numeric, String, Symbol),
          within:    T.nilable(Symbol),
        ).returns(String)
      }
      def replace_cask_stanza_value(contents, name, old_value, new_value, within: nil)
        return contents if old_value == new_value

        cask_ast = Utils::AST::CaskAST.new(contents)
        replacement_count = cask_ast.replace_stanza_value(name, old_value, new_value, within:)
        if replacement_count.zero?
          # Treat an already-applied replacement as a successful no-op so the
          # per-(os, arch) loop in `replace_version_and_checksum` can yield the
          # same general version more than once without raising.
          return contents if cask_ast.replace_stanza_value(name, new_value, new_value, within:).positive?

          raise "Could not find '#{name}' stanza with value #{old_value.inspect}!"
        end

        cask_ast.process
      end

      private

      sig { params(version: Cask::DSL::Version, cask: Cask::Cask).returns(Cask::DSL::Version) }
      def shortened_version(version, cask:)
        if version.before_comma == cask.version&.before_comma
          version
        else
          version.before_comma
        end
      end

      sig {
        params(
          cask:        Cask::Cask,
          new_version: BumpVersionParser,
          contents:    String,
        ).returns(String)
      }
      def split_root_version_and_checksum(cask, new_version, contents)
        return contents unless arch_specific_version_bump?(new_version)

        cask_ast = Utils::AST::CaskAST.new(contents)
        root_version = cask_ast.first_stanza_value(:version, within: :root)
        if root_version && cask.on_os_blocks_exist? && cask.supports_linux?
          raise Cask::CaskError,
                "Platform-specific bumps require existing platform-scoped `version` stanzas."
        end
        if root_version &&
           !cask_ast.stanza_anywhere?(:version, within: :on_arm) &&
           !cask_ast.stanza_anywhere?(:version, within: :on_intel)
          cask_ast.replace_root_stanza_with_arch_blocks(:version, root_version)
          contents = cask_ast.process
        end

        cask_ast = Utils::AST::CaskAST.new(contents)
        root_sha256 = cask_ast.first_stanza_value(:sha256, within: :root)
        if root_sha256.is_a?(String) &&
           !cask_ast.stanza_anywhere?(:sha256, within: :on_arm) &&
           !cask_ast.stanza_anywhere?(:sha256, within: :on_intel)
          cask_ast.replace_root_stanza_with_arch_blocks(:sha256, root_sha256)
          contents = cask_ast.process
        end

        contents
      end

      sig { params(new_version: BumpVersionParser).returns(T::Boolean) }
      def arch_specific_version_bump?(new_version)
        new_version.arm.present? || new_version.intel.present?
      end
    end
  end
end
