# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Scanner
      sig { params(vuln: Vulnerability, target: Target).returns(T::Boolean) }
      def fixed_in_release?(vuln, target)
        return false unless @patch_inclusion.available?
        return false unless (repository = target.repo_url[%r{\Ahttps://github\.com/([\w.-]+/[\w.-]+)\z}, 1])

        fixes = vuln.git_fix_commits(target.repo_url)
        return false if fixes.empty?
        return false unless (tag = target.release_tag)
        return false if vuln.lists_version?(target.version, target.tag, tag)
        return false if target.revision && !target.revision.match?(/\A\h{40}\z/)

        ref = target.revision || "refs/tags/#{tag}"
        fixes.all? do |alternatives|
          alternatives.any? { |sha| @patch_inclusion.included_in_ref(repository, sha, ref:) }
        end
      rescue GitHub::API::Error, ErrorDuringExecution => e
        if @patch_inclusion.available?
          odebug "Could not check #{vuln.id} against #{target.repo_url} tag #{tag}: #{e.message}"
        else
          opoo "GitHub commit checks stopped. Findings with unverified fixes remain open.\n#{e.message}"
        end
        false
      end

      sig { params(ids: T::Array[T::Hash[String, T.untyped]]).returns(T::Array[Vulnerability]) }
      def fetch_vulnerabilities(ids)
        records = ids.each_slice(MAX_VULN_FETCH_THREADS).flat_map do |slice|
          slice
            .map { |v| Thread.new { OSV.vulnerability(v.fetch("id")) } }
            .map { |t| T.cast(t.value, T::Hash[String, T.untyped]) }
        end
        Vulnerability.from_osv_list(records)
      end

      sig {
        params(formula: Formula, target: Target, vulns: T::Array[Vulnerability])
          .returns([T::Array[Vulnerability], T::Array[Vulnerability]])
      }
      def partition_patched(formula, target, vulns)
        return [vulns, []] unless @ignore_patches
        # The current formula's `serialized_patches` reflects the recipe on
        # disk. If the scanned keg was built from an older recipe it may lack a
        # patch the recipe has since gained, so its `resolves` must not
        # suppress findings.
        return [vulns, []] unless target.current_recipe_applies

        resolved = self.class.resolved_ids(formula.serialized_patches).map(&:upcase)
        return [vulns, []] if resolved.empty?

        patched, open = vulns.partition do |v|
          v.identifiers.any? { |id| resolved.include?(id.to_s.upcase) }
        end
        [open, patched]
      end
    end
  end
end
