# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      MAX_VULN_FETCH_THREADS = 15
      private_constant :MAX_VULN_FETCH_THREADS

      # OSV `querybatch` returns id/modified stubs. Warm `@vuln_cache` with the
      # full records for a chunk's stub ids before per-formula processing so
      # {#resolve_upstream} reads mostly from cache.
      sig { params(ids: T::Array[String]).void }
      def prefetch_vulnerabilities(ids)
        missing = ids.uniq.reject { |id| @vuln_cache.key?(id) || @vuln_errors.key?(id) }
        missing.each_slice(MAX_VULN_FETCH_THREADS) do |slice|
          threads = slice.map do |id|
            [id, Thread.new do
              load_vulnerability(id)
            rescue OSV::Error => e
              e
            end]
          end
          threads.each do |id, thread|
            result = thread.value
            if result.is_a?(OSV::Error)
              @vuln_errors[id] = result
            else
              @vuln_cache[id] = result
            end
          end
        end
      end

      sig { params(id: String, formula_name: T.nilable(String)).returns(T.nilable(Vulnerability)) }
      def corrected_vulnerability(id, formula_name:)
        record = fetch_vulnerability(id)
        excluded = @overrides&.excluded_aliases(formula_name, id) if formula_name
        return record if record.nil? || excluded.blank?

        record.excluding_aliases(excluded)
      end

      sig { params(id: String).returns(T.nilable(Vulnerability)) }
      def fetch_vulnerability(id)
        error = @vuln_errors[id]
        raise error if error

        @vuln_cache.fetch(id) { @vuln_cache[id] = load_vulnerability(id) }
      rescue OSV::Error => e
        @vuln_errors[id] = e
        raise
      end

      sig { params(id: String).returns(T.nilable(Vulnerability)) }
      def load_vulnerability(id)
        Vulnerability.new(OSV.vulnerability(id))
      rescue OSV::Error => e
        raise if @strict_upstream

        odebug "OSV.vulnerability(#{id}) failed: #{e.message}"
        nil
      end

      sig { params(hits: T::Array[Hit]).returns(T::Array[Hit]) }
      def dedup_by_aliases(hits)
        groups = T.let([], T::Array[T::Array[Hit]])
        pending = hits.dup
        until pending.empty?
          first = pending.shift
          raise ArgumentError, "Cannot start an empty alias group" if first.nil?

          # Evidence provenance can legitimately lead to several vulnerabilities,
          # so only the vulnerability's own identifiers connect hits.
          identifiers = T.let({}, T::Hash[String, T::Boolean])
          first.vulnerability.identifiers.each { |identifier| identifiers[identifier] = true }
          group = T.let([first], T::Array[Hit])
          loop do
            connected, remaining = pending.partition do |hit|
              hit.vulnerability.identifiers.any? { |identifier| identifiers.key?(identifier) }
            end
            break if connected.empty?

            connected.each do |hit|
              hit.vulnerability.identifiers.each { |identifier| identifiers[identifier] = true }
            end
            group.concat(connected)
            pending = remaining
          end
          groups << group
        end

        groups.map do |group|
          next group.fetch(0) if group.one?

          # Members of one alias family usually share a `canonical_id`, so the
          # record id is what actually settles the order for most groups. Rank
          # once so the merged evidence order is fixed too, not just the primary.
          ranked = group.sort_by { |h| [-STRATEGY_PRECISION.fetch(h.strategy), h.canonical_id, h.vulnerability.id] }
          Hit.new(vulnerability: ranked.fetch(0).vulnerability,
                  evidence:      ranked.flat_map(&:evidence).uniq)
        end
      end
    end
  end
end
