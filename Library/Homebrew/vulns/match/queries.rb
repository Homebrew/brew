# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Returns one {Hit} per distinct vulnerability reached by any strategy,
      # grouped by its connected id/alias family. Distro-ecosystem records are
      # resolved to their `upstream` CVE(s), so multi-CVE advisories split into
      # per-CVE hits and collapse onto the same CVE reached via GIT/registry.
      # All queries are versionless so historic bump-fixed advisories are returned;
      # {#range_status} evaluates each hit against the shipped version.
      sig { params(formula: Formula).returns(T::Array[Hit]) }
      def advisories_for(formula)
        result = T.let([], T::Array[Hit])
        each_advisory_batch([formula]) { |_, hits| result = hits }
        result
      end

      BULK_CHUNK = 200
      private_constant :BULK_CHUNK

      # Bulk form of {#advisories_for}: builds the labelled queries for a chunk
      # of formulae at once, sends them through a single {OSV.query_batch}
      # (which itself slices at `BATCH_SIZE`), then yields `(formula, hits)` in
      # input order. Per-formula query counts vary widely (one distro entry per
      # ecosystem×srcname), so chunking bounds memory without accumulating the
      # whole tap's queries or records; the `@vuln_cache` still spans chunks.
      sig {
        params(formulae: T::Enumerable[Formula],
               on_error: T.nilable(T.proc.params(formula: Formula, error: OSV::Error).void),
               _blk:     T.proc.params(formula: Formula, hits: T::Array[Hit]).void).void
      }
      def each_advisory_batch(formulae, on_error: nil, &_blk)
        e = T.let(nil, T.nilable(OSV::Error))
        formulae.each_slice(BULK_CHUNK) do |chunk|
          begin
            identities, by_formula = query_advisories(chunk)
          rescue OSV::Error => e
            raise unless on_error

            chunk.each { |formula| on_error.call(formula, e) }
            next
          end

          prefetch_vulnerabilities(by_formula.each_value.flat_map(&:keys))

          chunk.each do |f|
            identity = identities[f]
            next yield f, [] unless identity&.identifiable?

            begin
              hits = hits_from(by_formula[f] || {}, identity, formula_name: f.name)
            rescue OSV::Error => e
              raise unless on_error

              on_error.call(f, e)
              next
            end
            yield f, hits
          end
        end
      end

      sig {
        params(chunk: T::Array[Formula])
          .returns([T::Hash[Formula, Identity], T::Hash[Formula, T::Hash[String, T::Array[Evidence]]]])
      }
      def query_advisories(chunk)
        identities = T.let({}, T::Hash[Formula, Identity])
        chunk.each do |formula|
          next if skip_formula?(formula.name)

          identities[formula] = identify(formula)
        end
        labelled = T.let([], T::Array[[OSV::Package, [Formula, Evidence]]])
        identities.each do |f, identity|
          next unless identity.identifiable?

          build_osv_queries(identity, f.version.to_s).each do |query, evidence|
            labelled << [query, [f, evidence]]
          end
        end
        by_formula = T.let({}, T::Hash[Formula, T::Hash[String, T::Array[Evidence]]])
        if labelled.any?
          responses = OSV.query_batch(labelled.map(&:first))
          responses.each_with_index do |stubs, i|
            formula, evidence = labelled.fetch(i).last
            id_evidence = by_formula[formula] ||= {}
            stubs.each { |stub| (id_evidence[stub.fetch("id")] ||= []) << evidence }
          end
        end
        [identities, by_formula]
      end
      private :query_advisories

      sig {
        params(identity: Identity, formula_version: String).returns(T::Array[[OSV::Package, Evidence]])
      }
      def build_osv_queries(identity, formula_version)
        queries = T.let([], T::Array[[OSV::Package, Evidence]])

        if (repo = identity.git_repo)
          queries << [{ ecosystem: "GIT", name: repo, version: nil },
                      Evidence.new(strategy: :git, ecosystem: "GIT", name: repo,
                                   subject_version: identity.git_tag || formula_version,
                                   key: repo).freeze]
        end

        if (pkg = identity.primary_package) && pkg.ecosystem != "CPAN"
          queries << [{ ecosystem: pkg.ecosystem, name: pkg.name, version: nil },
                      Evidence.new(strategy: :registry, ecosystem: pkg.ecosystem, name: pkg.name,
                                   subject_version: pkg.version, key: pkg.purl).freeze]
        end

        identity.resource_packages.each do |resource, pkg|
          next if pkg.ecosystem == "CPAN"

          queries << [{ ecosystem: pkg.ecosystem, name: pkg.name, version: nil },
                      Evidence.new(strategy: :registry, ecosystem: pkg.ecosystem, name: pkg.name,
                                   subject_version: pkg.version, key: pkg.purl, resource:).freeze]
        end

        identity.distro_packages.each do |ecosystem, srcnames|
          srcnames.each do |srcname|
            queries << [{ ecosystem:, name: srcname, version: nil },
                        Evidence.new(strategy: :distro, ecosystem:, name: srcname,
                                     key: "#{ecosystem}/#{srcname}").freeze]
          end
        end

        queries
      end
    end
  end
end
