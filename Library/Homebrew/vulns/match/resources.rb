# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      sig {
        params(id_evidence: T::Hash[String, T::Array[Evidence]], identity: Identity, formula_name: T.nilable(String))
          .returns(T::Array[Hit])
      }
      def hits_from(id_evidence, identity, formula_name: nil)
        hits = resolve_upstream(id_evidence, identity, formula_name:)
        cpan_evidence(identity).each do |ev|
          cpan_sec.advisories_for(ev.name).each do |adv|
            annotated = Evidence.new(**ev.to_h, advisory: adv).freeze
            if adv.cves.any?
              adv.cves.each do |cve|
                record = begin
                  corrected_vulnerability(cve, formula_name:)
                rescue OSV::NotFoundError
                  nil
                end
                record ||= cpansa_vulnerability(adv, id: cve)
                hits << Hit.new(vulnerability: record, evidence: [annotated])
              end
            else
              hits << Hit.new(vulnerability: cpansa_vulnerability(adv, id: adv.id.to_s),
                              evidence:      [annotated])
            end
          end
        end
        dedup_by_aliases(hits)
      end

      # Synthesise a {Vulnerability} for a CPANSA advisory when OSV has no
      # record. `id` is scoped to the single CVE (or CPANSA id) being handled
      # so a multi-CVE advisory whose CVEs are absent from OSV yields distinct
      # records instead of collapsing under the lowest CVE in dedup.
      sig { params(adv: CPANSec::Advisory, id: String).returns(Vulnerability) }
      def cpansa_vulnerability(adv, id:)
        summary = adv.description.to_s.lines.first&.strip
        Vulnerability.new({
          "id"         => id,
          "summary"    => summary,
          "details"    => adv.description,
          "references" => adv.references.map { |u| { "type" => "WEB", "url" => u } },
        }.compact)
      end

      # Rediscover stored resource subjects using fresh versionless queries.
      # Stored versions only reproduce the candidate's range basis. The history
      # walk must establish every version and witness each resource's identity.
      sig { params(records: T::Array[ResourceRecord], formula_name: T.nilable(String)).returns(T::Array[Hit]) }
      def resource_advisories_for(records, formula_name: nil)
        evidence = records.flat_map(&:evidence).uniq
        return [] if evidence.empty?

        subjects = evidence.group_by { |ev| [ev.ecosystem, ev.name] }
        packages = subjects.keys.map { |ecosystem, name| { ecosystem:, name:, version: nil } }
        results = OSV.query_batch(packages)
        id_evidence = T.let({}, T::Hash[String, T::Array[Evidence]])
        subjects.values.zip(results).each do |rows, stubs|
          Array(stubs).each do |stub|
            id = stub["id"]
            next unless id.is_a?(String)

            (id_evidence[id] ||= []).concat(rows)
          end
        end
        prefetch_vulnerabilities(id_evidence.keys)
        identity = Identity.new(resource_packages: [], distro_packages: {})
        hits = dedup_by_aliases(resolve_upstream(id_evidence, identity, formula_name:))
        hits.select { |hit| records.any? { |record| record.upstream.intersect?(hit.identifiers) } }
      end

      sig { params(identity: Identity).returns(T::Array[Evidence]) }
      def cpan_evidence(identity)
        result = T.let([], T::Array[Evidence])
        primary = identity.primary_package
        if primary&.ecosystem == "CPAN"
          result << Evidence.new(strategy: :cpansa, ecosystem: "CPAN", name: primary.name,
                                 subject_version: primary.version, key: primary.purl)
        end
        identity.resource_packages.each do |resource, pkg|
          next if pkg.ecosystem != "CPAN"

          result << Evidence.new(strategy: :cpansa, ecosystem: "CPAN", name: pkg.name,
                                 subject_version: pkg.version, key: pkg.purl, resource:)
        end
        result
      end
    end
  end
end
