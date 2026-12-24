# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      CVE_ID = /\ACVE-\d{4}-\d+\z/
      private_constant :CVE_ID

      MAX_UPSTREAM_HOPS = 5
      private_constant :MAX_UPSTREAM_HOPS

      # Turn `id => [Evidence, ...]` into `[Hit, ...]`, resolving each record to
      # the CVE(s) it derives from. `upstream` is walked transitively with a
      # per-walk visited set (chains like `USN -> UBUNTU-CVE-* -> CVE-*` occur
      # in practice). `related` links to different vulnerabilities per the OSV
      # schema and is only consulted for its bare CVE ids when `upstream` is
      # empty (AlmaLinux ALSA records use it that way). A record that is
      # already a CVE by id or alias, or that reaches no CVE within the hop
      # budget, is kept as-is. Each resolved hit gains synthesised evidence
      # pointing at our own identity so {#range_status} can check the CVE
      # record's `affected[]` against our version.
      sig {
        params(id_evidence: T::Hash[String, T::Array[Evidence]], identity: Identity, formula_name: T.nilable(String))
          .returns(T::Array[Hit])
      }
      def resolve_upstream(id_evidence, identity, formula_name: nil)
        own = own_evidence(identity)
        hits = T.let([], T::Array[Hit])

        id_evidence.each do |id, evidence|
          record = corrected_vulnerability(id, formula_name:)
          next if record.nil?

          resolved = resolve_to_cves(record, Set[id], MAX_UPSTREAM_HOPS, formula_name:)
          if resolved.empty?
            hits << Hit.new(vulnerability: record, evidence:)
            next
          end

          resolved.each do |cve_record|
            ev = if cve_record.equal?(record)
              evidence
            else
              evidence + own
            end
            hits << Hit.new(vulnerability: cve_record, evidence: ev)
          end
        end

        hits
      end

      # AlmaLinux ALSA-* records list their source CVEs in `related` rather than
      # `upstream`. That is a data-source quirk; per the OSV schema `related`
      # otherwise names *different* vulnerabilities and must not be traversed.
      RELATED_AS_UPSTREAM_PREFIX = "ALSA-"
      private_constant :RELATED_AS_UPSTREAM_PREFIX

      # Returns the set of CVE records `record` derives from. `[record]` if it
      # is one already; `[]` if the walk exhausts without reaching a CVE (the
      # caller then keeps `record` itself as a low-confidence hit).
      sig {
        params(record: Vulnerability, seen: T::Set[String], budget: Integer, formula_name: T.nilable(String))
          .returns(T::Array[Vulnerability])
      }
      def resolve_to_cves(record, seen, budget, formula_name: nil)
        return [record] if record.cve_ids.any?
        return [] if budget.zero?

        follow = record.upstream.presence
        follow ||= record.related.grep(CVE_ID) if record.id.start_with?(RELATED_AS_UPSTREAM_PREFIX)
        Array(follow).uniq.flat_map do |ref|
          next [] unless seen.add?(ref)

          upstream = corrected_vulnerability(ref, formula_name:)
          if upstream
            resolve_to_cves(upstream, seen, budget - 1, formula_name:)
          else
            []
          end
        rescue OSV::NotFoundError
          # A dangling upstream link supplies no record. Keep the cached error
          # so fetching this ID directly from query results still fails closed.
          []
        end.uniq(&:id)
      end

      # Evidence rows pointing at our own identity keys (git repo, primary
      # registry package) with the formula/package version as subject. Attached
      # to distro-resolved upstream hits so {#range_status} can evaluate the
      # upstream CVE record's `affected[]` against something comparable.
      sig { params(identity: Identity).returns(T::Array[Evidence]) }
      def own_evidence(identity)
        result = T.let([], T::Array[Evidence])
        if (repo = identity.git_repo)
          result << Evidence.new(strategy: :distro, ecosystem: "GIT", name: repo,
                                 subject_version: identity.git_tag, key: "upstream:#{repo}").freeze
        end
        if (pkg = identity.primary_package)
          result << Evidence.new(strategy: :distro, ecosystem: pkg.ecosystem, name: pkg.name,
                                 subject_version: pkg.version, key: "upstream:#{pkg.purl}").freeze
        end
        result
      end

      # Bulk mode (the `--all` sweep) trusts the published index; only a
      # single-formula run (the PR bot, or an explicit named check) may hit the
      # live Repology API for a formula the index doesn't yet cover.
      sig { params(name: String).returns(Repology::DistroMap) }
      def distro_packages_for(name)
        indexed = repology.distro_packages_for(name)
        return indexed if indexed.any? || @bulk

        Repology.lookup(name)
      rescue CachedFeed::Error => e
        odebug "Repology lookup for #{name} failed: #{e.message}"
        {}
      end
    end
  end
end
