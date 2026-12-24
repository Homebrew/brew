# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpCaskPr
      sig {
        params(cask: Cask::Cask, new_version: BumpVersionParser).returns(T::Array[[Symbol, Symbol, Symbol, Symbol]])
      }
      def generate_system_options(cask, new_version)
        systems = { macos: default_cask_os, linux: :linux }
        system_versions = BumpVersionParser::VERSION_PLATFORMS.filter_map do |version_type, (system, arch)|
          version = new_version.public_send(version_type)
          next unless version

          [systems.fetch(system), arch, system, version_type, version]
        end
        if system_versions.present?
          # Sort platform-specific values in descending version order
          # to avoid replacing a value that is still needed to identify another platform's stanza.
          # For example, if ARM is 1.2.3, Intel moves to 1.2.3 and ARM moves to 1.2.4,
          # processing Intel first could replace both 1.2.3 stanzas.
          sorted_system_versions = system_versions.sort_by do |_, _, _, _, version|
            Livecheck::LivecheckVersion.create(cask, Version.new(version))
          end
          return sorted_system_versions.reverse_each.map do |os, arch, system, version_type, _|
            [os, arch, system, version_type]
          end
        end

        # NOTE: We substitute the newest macOS (e.g. `:sequoia`) in place of
        # `:macos` values (when used), as a generic `:macos` value won't apply
        # to on_system blocks referencing macOS versions.
        os_values = []

        arch_values = []
        if cask.on_system_blocks_exist?
          OnSystem::BASE_OS_OPTIONS.each do |system|
            os_values << [systems.fetch(system), system]
          end

          # `depends_on arch:` may be scoped to an `on_os` block, so arch
          # filtering is deferred to `replace_version_and_checksum`.
          arch_values = OnSystem::ARCH_OPTIONS.dup
        else
          # Architecture is only relevant if on_system blocks are present or
          # the cask uses `depends_on arch`, otherwise we default to ARM for
          # consistency.
          os_values << [systems.fetch(:macos), :macos]
          depends_on_archs = cask.depends_on.arch&.filter_map { |arch| arch[:type] }&.uniq
          arch_values = depends_on_archs.presence || [:arm]
        end

        os_values.product(arch_values).map do |(os, system), arch|
          [os, arch, system, :general]
        end
      end

      private

      sig { returns(Symbol) }
      def default_cask_os
        current_os = Homebrew::SimulateSystem.current_os
        return current_os if MacOSVersion::SYMBOLS.include?(current_os)

        MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
      end

      sig { params(contents: String, name: Symbol, system: Symbol).returns(T::Boolean) }
      def unsupported_nested_system_stanza?(contents, name, system)
        cask_ast = Utils::AST::CaskAST.new(contents)
        scope = :"on_#{system}"

        cask_ast.stanza_anywhere?(name, within: scope) && !cask_ast.stanza?(name, within: scope)
      end
    end
  end
end
