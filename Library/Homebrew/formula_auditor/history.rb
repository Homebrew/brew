# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { params(tap: Tap, only_names: T::Array[String]).returns(T::Array[Pathname]) }
    def changed_formulae_paths(tap, only_names: [].freeze)
      return [] unless tap.git?

      base_ref = git_audit_base_ref(tap)
      changed_paths = Utils.safe_popen_read(Utils::Git.git, "-C", tap.path, "diff", "--name-only", base_ref)
                           .lines
                           .filter_map do |line|
        relative_path = line.chomp
        next unless relative_path.end_with?(".rb")

        absolute_path = tap.path/relative_path
        next unless absolute_path.exist?
        next unless absolute_path.to_s.start_with?(tap.formula_dir.to_s)

        absolute_path
      end
      return changed_paths if only_names.blank?

      expected_paths = only_names.filter_map do |name|
        formula_name = name.to_s.delete_prefix("#{tap.name}/")
        formula_name = formula_name.delete_suffix(".rb")
        tap.formula_files_by_name[formula_name]&.expand_path
      end.map(&:to_s)

      changed_paths.select { |path| expected_paths.include?(path.expand_path.to_s) }
    end

    # Both are empty without `--git`, a tap with Git history or a stable version.
    sig { params(formula: Formula).returns([T::Hash[Symbol, T.untyped], T::Hash[Symbol, T.untyped]]) }
    def committed_version_info(formula: @formula)
      empty_result = [{}, {}]
      return empty_result unless @git

      tap = formula.tap
      return empty_result unless tap # skip formula not from core or any taps
      return empty_result unless tap.git? # git log is required

      stable_spec = formula.stable
      return empty_result if stable_spec.blank?

      if @committed_version_info_cache.key?(formula.full_name)
        return @committed_version_info_cache.fetch(formula.full_name)
      end

      previous_version_info = {}
      base_ref_version_info = {}

      current_version = stable_spec.version
      current_revision = formula.revision

      fv = FormulaVersions.new(formula)
      fv.rev_list(git_audit_base_ref(tap)) do |revision, path|
        begin
          fv.formula_at_revision(revision, path) do |f|
            stable = f.stable
            next if stable.blank?

            previous_version_info[:version]  = stable.version
            previous_version_info[:checksum] = stable.checksum
            previous_version_info[:revision] = f.revision
            previous_version_info[:version_scheme] = f.version_scheme
            previous_version_info[:compatibility_version] = f.compatibility_version

            base_ref_version_info[:url] ||= stable.url
            base_ref_version_info[:version]  ||= previous_version_info[:version]
            base_ref_version_info[:checksum] ||= previous_version_info[:checksum]
            base_ref_version_info[:revision] ||= previous_version_info[:revision]
            base_ref_version_info[:version_scheme] ||= previous_version_info[:version_scheme]
            base_ref_version_info[:compatibility_version] ||= previous_version_info[:compatibility_version]
            base_ref_version_info[:dependency_names] ||= f.deps.map(&:name)
          end
        rescue MacOSVersion::Error, LegacyDSLError
          break
        end

        break if previous_version_info[:version]  && current_version  != previous_version_info[:version]
        break if previous_version_info[:revision] && current_revision != previous_version_info[:revision]
      end

      previous_version_info.compact!
      base_ref_version_info.compact!

      @committed_version_info_cache[formula.full_name] = [previous_version_info, base_ref_version_info]
    end

    private

    sig { params(tap: Tap).returns(String) }
    def git_audit_base_ref(tap)
      @git_audit_base_ref_cache ||= T.let({}, T.nilable(T::Hash[Pathname, T.nilable(String)]))
      @git_audit_base_ref_cache[tap.path] ||= Utils.popen_read(Utils::Git.git, "-C", tap.path, "merge-base",
                                                               "origin/HEAD", "HEAD").chomp.presence
      @git_audit_base_ref_cache[tap.path] ||= "origin/HEAD"
    end
  end
end
