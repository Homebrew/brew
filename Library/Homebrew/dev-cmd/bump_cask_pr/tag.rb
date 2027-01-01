# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpCaskPr
      sig {
        params(contents: String, cask: Cask::Cask, old_cask: Cask::Cask, tag: Utils::Bottles::Tag,
               system: Symbol, version_type: Symbol, new_version: BumpVersionParser,
               new_hash: T.nilable(T.any(String, Symbol))).returns(String)
      }
      def bump_for_tag(contents, cask, old_cask, tag, system:, version_type:, new_version:, new_hash:)
        return contents unless supports_tag?(old_cask, tag)

        arch = tag.arch
        old_version = old_cask.version
        return contents unless old_version

        return contents if [system, arch].any? do |scope|
          unsupported_nested_system_stanza?(contents, :version, scope) ||
          unsupported_nested_system_stanza?(contents, :sha256, scope)
        end

        bump_version = new_version.public_send(version_type)
        return contents unless bump_version

        version_scope = cask_stanza_scope(contents, :version, [system, arch])
        unless new_version.general
          validate_version_scope(cask, arch, version_scope)
        end
        contents = replace_cask_stanza_value(
          contents, :version,
          old_version.latest? ? :latest : old_version.to_s,
          bump_version.latest? ? :latest : bump_version.to_s,
          within: version_scope
        )

        bump_checksum_for_tag(contents, cask, tag, system:, new_version:, new_hash:)
      end

      private

      sig { params(cask: Cask::Cask, arch: Symbol, version_scope: T.nilable(Symbol)).void }
      def validate_version_scope(cask, arch, version_scope)
        if version_scope.nil?
          raise Cask::CaskError,
                "Platform-specific bumps require existing platform-scoped `version` stanzas."
        elsif version_scope == :"on_#{arch}" &&
              cask.on_os_blocks_exist? && cask.supports_macos? && cask.supports_linux?
          raise Cask::CaskError,
                "Cannot update one platform because its `version` stanza is shared across operating systems."
        end
      end

      sig {
        params(contents: String, cask: Cask::Cask, tag: Utils::Bottles::Tag, system: Symbol,
               new_version: BumpVersionParser, new_hash: T.nilable(T.any(String, Symbol)))
          .returns(String)
      }
      def bump_checksum_for_tag(contents, cask, tag, system:, new_version:, new_hash:)
        arch = tag.arch
        tmp_cask = Cask::CaskLoader.from_content(contents)
        old_hash = tmp_cask.sha256
        if old_hash.nil?
          raise Cask::CaskError, "#{cask}: No checksum is defined for #{tag.to_sym.inspect}. " \
                                 "Add `depends_on arch:` or an operating system `depends_on` to " \
                                 "declare unsupported platforms."
        end
        return contents if new_hash.is_a?(String) && old_hash.to_s == new_hash

        checksum_scope = cask_stanza_scope(contents, :sha256, [system, arch])
        if skip_checksum?(new_hash, tmp_cask)
          opoo "Ignoring specified `--sha256=` argument." if new_hash.is_a?(String)
          if old_hash != :no_check
            contents = replace_cask_stanza_value(contents, :sha256, old_hash.to_s, :no_check,
                                                 within: checksum_scope)
          end
        elsif old_hash == :no_check
          if new_hash.is_a?(String) && (!arch_specific_version_bump?(new_version) || checksum_scope)
            contents = replace_cask_stanza_value(contents, :sha256, :no_check, new_hash, within: checksum_scope)
          end
        elsif new_hash && single_checksum?(cask, checksum_scope, new_version)
          contents = replace_cask_stanza_value(contents, :sha256, old_hash.to_s, new_hash.to_s,
                                               within: checksum_scope)
        else
          opoo "Multiple checksum replacements required; ignoring specified `--sha256` argument." if new_hash
          contents = download_checksums(contents, cask, tmp_cask, checksum_scope)
        end
        contents
      end

      sig { params(cask: Cask::Cask, scope: T.nilable(Symbol), new_version: BumpVersionParser).returns(T::Boolean) }
      def single_checksum?(cask, scope, new_version)
        return false if cask.languages.present?

        !cask.on_system_blocks_exist? || !scope.nil? || arch_specific_version_bump?(new_version)
      end

      sig {
        params(contents: String, cask: Cask::Cask, tmp_cask: Cask::Cask, checksum_scope: T.nilable(Symbol))
          .returns(String)
      }
      def download_checksums(contents, cask, tmp_cask, checksum_scope)
        (cask.languages.presence || [nil]).each do |language|
          new_cask = Cask::CaskLoader.from_content(contents)
          next unless new_cask.url

          new_cask.config = if language.blank?
            tmp_cask.config
          else
            tmp_cask.config.merge(Cask::Config.new(explicit: { languages: [language] }))
          end
          download = Cask::Download.new(new_cask).fetch(verify_download_integrity: false)
          Utils::Tar.validate_file(download)

          if new_cask.sha256.to_s != download.sha256
            contents = replace_cask_stanza_value(contents, :sha256, new_cask.sha256.to_s, download.sha256,
                                                 within: checksum_scope)
          end
        end
        contents
      end

      sig { params(old_cask: Cask::Cask, tag: Utils::Bottles::Tag).returns(T::Boolean) }
      def supports_tag?(old_cask, tag)
        return false if tag.macos? && !old_cask.supports_macos?
        return false if tag.linux? && !old_cask.supports_linux?

        # Skip archs excluded by the cask's `depends_on arch:`.
        archs = old_cask.depends_on.arch&.filter_map { |a| a[:type] }&.uniq
        archs.blank? || archs.include?(tag.arch)
      end

      sig { params(contents: String, name: Symbol, systems: T::Array[Symbol]).returns(T.nilable(Symbol)) }
      def cask_stanza_scope(contents, name, systems)
        cask_ast = Utils::AST::CaskAST.new(contents)
        systems.each do |system|
          scope = :"on_#{system}"
          return scope if cask_ast.stanza?(name, within: scope)
        end

        nil
      end

      sig { params(new_hash: T.nilable(T.any(String, Symbol)), tmp_cask: Cask::Cask).returns(T::Boolean) }
      def skip_checksum?(new_hash, tmp_cask)
        tmp_cask.version&.latest? || new_hash == :no_check
      end
    end
  end
end
