# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      # Prepare one formula's source changes and pull request details.
      sig {
        params(
          formula_name: String, formula: Formula, tap: Tap, tap_remote_repo: String,
          added_release_info: T::Set[String], patch_inclusion: GitHub::PatchInclusion, undo: T::Array[T.proc.void]
        ).returns(PreparedBump)
      }
      def prepare_formula_bump(formula_name, formula, tap, tap_remote_repo, added_release_info:, patch_inclusion:,
                               undo: [])
        commit_formula, commit_formula_spec = formula_for_bump(formula_name, tap_remote_repo)
        new_url = args.url
        new_version = args.version

        old_mirrors = commit_formula_spec.mirrors
        new_mirrors = updated_mirrors(commit_formula.name, old_mirrors, new_url)

        new_hash = args.sha256
        new_tag = args.tag
        new_revision = args.revision
        old_url = commit_formula_spec.url
        odie "#{commit_formula}: no stable URL found!" if old_url.nil?
        old_tag = commit_formula_spec.specs[:tag]
        old_formula_version = formula_version(commit_formula)
        old_version = old_formula_version.to_s
        forced_version = new_version.present?
        if new_url.present? && new_hash.present?
          check_new_version(commit_formula, tap_remote_repo, url: new_url)
        elsif new_tag.present? && new_revision.present?
          check_new_version(commit_formula, tap_remote_repo, url: old_url, tag: new_tag)
          new_hash = nil
        elsif commit_formula_spec.checksum&.hexdigest.blank?
          new_tag, new_revision, forced_version = tag_revision(formula, commit_formula, tap_remote_repo, old_url,
                                                               old_tag, old_version:)
          new_hash = nil
        else
          new_url, new_mirrors = updated_urls(commit_formula, old_url, old_version, old_mirrors, new_mirrors)
          check_new_version(commit_formula, tap_remote_repo, url: new_url)
          resource_path, forced_version = fetch_resource_and_forced_version(commit_formula, new_version, new_url)
          Utils::Tar.validate_file(resource_path)
          new_hash = resource_path.sha256
        end

        sourcefile_path = commit_formula.path
        old_contents = sourcefile_path.read
        formula_ast = Utils::AST::FormulaAST.new(old_contents)

        update_source_stanzas(formula_ast, commit_formula, url: new_url, sha256: new_hash,
                              tag: new_tag, revision: new_revision, mirrors: new_mirrors,
                              version: forced_version ? new_version : nil)
        new_formula_version = formula_version(commit_formula, formula_ast.process)
        check_version_increase(old_formula_version, new_formula_version)

        formula_pr_message = remove_included_patches(formula_ast, patch_inclusion, url: new_url || old_url,
                                                     tag: new_tag, revision: new_revision)
        new_contents = formula_ast.process
        unless args.dry_run?
          undo << -> { sourcefile_path.atomic_write(old_contents) }
          sourcefile_path.atomic_write(new_contents)
        end

        alias_rename, review_message = review_formula_changes(commit_formula, new_contents, new_formula_version)
        formula_pr_message += review_message

        PreparedBump.new(
          sourcefile_path:,
          old_contents:,
          commit_message:     "#{commit_formula.name} #{new_formula_version}",
          additional_files:   alias_rename&.map { |name| tap.alias_dir/name },
          formula_pr_message: formula_pr_message + github_release_notes(new_url, added_release_info),
          formula_name:       commit_formula.full_name,
          new_version:        new_formula_version,
        )
      end

      private

      sig { params(formula_name: String, tap_remote_repo: String).returns([Formula, SoftwareSpec]) }
      def formula_for_bump(formula_name, tap_remote_repo)
        commit_formula = Formula[formula_name]
        raise FormulaUnspecifiedError if commit_formula.blank?

        commit_formula_spec = commit_formula.stable
        odie "#{commit_formula}: no stable specification found!" if commit_formula_spec.blank?

        new_version = args.version

        check_new_version(commit_formula, tap_remote_repo, version: new_version) if new_version.present?

        if commit_formula.resources.any? { |resource| !resource.name.start_with?("homebrew-") }
          opoo "This formula has resources that may need to be updated."
        end

        [commit_formula, commit_formula_spec]
      end

      sig {
        params(commit_formula: Formula, old_url: String, old_version: String,
               old_mirrors: T::Array[String], new_mirrors: T.nilable(T::Array[String]))
          .returns([String, T.nilable(T::Array[String])])
      }
      def updated_urls(commit_formula, old_url, old_version, old_mirrors, new_mirrors)
        new_url = args.url
        new_version = args.version
        if new_url.blank? && new_version.blank?
          raise UsageError, "#{commit_formula}: no `--url` or `--version` argument specified!"
        end

        new_url ||= PyPI.update_pypi_url(old_url, new_version) if new_version.present?

        if new_url.blank? && new_version.present?
          new_url = update_url(old_url, old_version, new_version)
          if new_mirrors.blank? && old_mirrors.present?
            new_mirrors = old_mirrors.map do |old_mirror|
              update_url(old_mirror, old_version, new_version)
            end
          end
        end
        if new_url == old_url
          odie <<~EOS
            You need to bump this formula manually since the new URL
            and old URL are both:
              #{new_url}
          EOS
        end
        if new_url.blank?
          # Unreachable: `update_url` only replaces the version within the old URL, which is never blank.
          # simplecov:disable
          odie "There was an issue generating the updated url, you may need to create the PR manually"
          # simplecov:enable
        end

        [new_url, new_mirrors]
      end

      sig {
        params(formula: Formula, commit_formula: Formula, tap_remote_repo: String, old_url: String,
               old_tag: T.nilable(String),
               old_version: String)
          .returns([T.nilable(String), String, T.nilable(T::Boolean)])
      }
      def tag_revision(formula, commit_formula, tap_remote_repo, old_url, old_tag, old_version:)
        new_version = args.version
        new_tag = args.tag
        if [new_tag, new_version, args.revision].all?(&:blank?)
          raise UsageError, "#{formula}: no `--tag` or `--version` argument specified!"
        end

        if old_tag.blank?
          new_revision = args.revision
          if new_revision.blank?
            odie "#{commit_formula}: the current URL requires specifying a `--revision=` argument."
          end
          return [new_tag, new_revision, new_version.present?]
        end
        unless new_tag
          raise UsageError, "#{commit_formula}: no `--tag` or `--version` argument specified!" unless new_version

          new_tag = old_tag.gsub(old_version, new_version)
        end
        if new_tag == old_tag
          odie <<~EOS
            You need to bump this formula manually since the new tag
            and old tag are both #{new_tag}.
          EOS
        end
        check_new_version(commit_formula, tap_remote_repo, url: old_url, tag: new_tag)
        resource_path, forced_version = fetch_resource_and_forced_version(commit_formula, new_version, old_url,
                                                                          tag: new_tag)
        new_revision = Utils.popen_read("git", "-C", resource_path.to_s, "rev-parse", "-q", "--verify",
                                        "HEAD").strip
        [new_tag, new_revision, forced_version]
      end

      sig {
        params(commit_formula: Formula, new_contents: String,
               new_formula_version: Version).returns([T.nilable(T::Array[String]), String])
      }
      def review_formula_changes(commit_formula, new_contents, new_formula_version)
        formula_checkboxes = []

        if Utils::AST::FormulaAST.new(new_contents).contains_call?(:patch)
          opoo "This formula has patches that may be resolved upstream."
          formula_checkboxes << "- [ ] `patch` blocks have been checked."
        end

        alias_rename = Homebrew::Bump.alias_update_pair(commit_formula.aliases, new_formula_version)
        ohai "Renaming alias #{alias_rename.first} to #{alias_rename.last}" if alias_rename.present?

        formula_checkboxes.concat(resource_checkboxes(commit_formula, new_contents, new_formula_version))

        message = formula_checkboxes.empty? ? "" : "\n\n#{formula_checkboxes.join("\n")}\n"
        [alias_rename, message]
      end

      sig { params(name: String, old_mirrors: T::Array[String], new_url: T.nilable(String)).returns(T.nilable(T::Array[String])) }
      def updated_mirrors(name, old_mirrors, new_url)
        new_mirrors = args.mirror
        if new_url.present? && (new_mirror = URL.automatic_mirror(new_url))
          new_mirrors ||= [new_mirror]
          check_for_mirrors(name, old_mirrors, new_mirrors)
        end
        new_mirrors
      end
    end
  end
end
