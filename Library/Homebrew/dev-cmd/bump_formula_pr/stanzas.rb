# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      sig {
        params(
          formula_ast: Utils::AST::FormulaAST, commit_formula: Formula, url: T.nilable(String),
          sha256: T.nilable(String), tag: T.nilable(String), revision: T.nilable(String),
          mirrors: T.nilable(T::Array[String]), version: T.nilable(String)
        ).void
      }
      def update_source_stanzas(formula_ast, commit_formula, url:, sha256: nil, tag: nil, revision: nil, mirrors: nil,
                                version: nil)
        formula_ast.remove_stanza(:revision) if commit_formula.revision.nonzero?
        formula_ast.remove_stable_stanzas(:mirror) if commit_formula.stable&.mirrors.present?

        if sha256.present?
          odie "#{commit_formula}: no new URL found!" if url.nil?

          formula_ast.replace_stable_stanza_value(:url, url)
          formula_ast.replace_stable_stanza_value(:sha256, sha256)
        else
          odie "#{commit_formula}: no new revision found!" if revision.nil?

          if tag.present?
            formula_ast.replace_stable_stanza_hash_value(:url, :tag, tag)
          elsif url.present?
            formula_ast.replace_stable_stanza_value(:url, url)
          end
          formula_ast.replace_stable_stanza_hash_value(:url, :revision, revision)
        end

        update_mirrors_and_version(formula_ast, url.present? ? mirrors : nil, version)
      end

      sig { params(old_formula_version: Version, new_formula_version: Version).void }
      def check_version_increase(old_formula_version, new_formula_version)
        if new_formula_version < old_formula_version
          odie <<~EOS
            You need to bump this formula manually since changing the version
            from #{old_formula_version} to #{new_formula_version} would be a downgrade.
          EOS
        elsif new_formula_version == old_formula_version
          odie <<~EOS
            You need to bump this formula manually since the new version
            and old version are both #{new_formula_version}.
          EOS
        end
      end

      sig {
        params(
          formula_ast: Utils::AST::FormulaAST, patch_inclusion: GitHub::PatchInclusion,
          url: String, tag: T.nilable(String), revision: T.nilable(String)
        ).returns(String)
      }
      def remove_included_patches(formula_ast, patch_inclusion, url:, tag: nil, revision: nil)
        return "" if patch_source_ambiguous?(formula_ast)

        formula_pr_message = +""
        formula_ast.remove_patches do |patch_node|
          formula_ast.patches_for_removal(patch_node) do |patch_urls|
            reasons = patch_urls.to_h do |patch_url|
              [patch_url, patch_inclusion.removal_reason(patch_url, source_url: url,
                                                                  tag:, revision:)]
            end
            next false if reasons.value?(nil)

            reasons.each do |patch_url, reason|
              ohai(args.dry_run? ? "Would remove patch: #{patch_url}" : "Removing patch: #{patch_url}")
              puts reason
              formula_pr_message << "\n\n#{reason}"
            end
            true
          end
        end
        formula_pr_message
      end

      private

      sig {
        params(formula_ast: Utils::AST::FormulaAST, mirrors: T.nilable(T::Array[String]), version: T.nilable(String))
          .void
      }
      def update_mirrors_and_version(formula_ast, mirrors, version)
        stanzas_to_add = []
        mirrors&.each { |mirror| stanzas_to_add << [:mirror, "mirror #{mirror.inspect}"] }
        if version && version != "0"
          if formula_ast.stable_stanza?(:version)
            formula_ast.replace_stable_stanza_value(:version, version)
          else
            stanzas_to_add << [:version, "version #{version.inspect}"]
          end
        elsif version == "0"
          formula_ast.remove_stable_stanza(:version) if formula_ast.stable_stanza?(:version)
        end
        formula_ast.add_stable_stanzas_after(:url, stanzas_to_add) if stanzas_to_add.present?
      end
    end
  end
end
