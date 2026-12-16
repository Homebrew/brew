# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      # True only when every range has a terminal `fixed`, `last_affected`, or
      # `limit` event. Invalid/empty ranges deliberately return false so the
      # selective matcher repairs them instead of treating them as reviewed.
      sig { params(ranges: T.untyped).returns(T::Boolean) }
      def self.ranges_terminal?(ranges)
        return false unless ranges.is_a?(Array)
        return false if ranges.empty?

        !!ranges.all? { |range| range_state(range) == :terminal }
      end

      sig {
        params(formula: Formula, vuln_id: String, patches: T::Array[T::Hash[String, T.untyped]],
               fixed: String, upstream: T.nilable(T::Hash[String, T.untyped]), now: Time)
          .returns(T::Hash[Symbol, T.untyped])
      }
      def self.record_for(formula, vuln_id, patches: formula.serialized_patches,
                          fixed: formula.pkg_version.to_s, upstream: nil, now: Time.now.utc)
        timestamp = now.strftime("%Y-%m-%dT%H:%M:%SZ")
        id = record_id(formula, vuln_id)
        entry = affected_entry(formula, vuln_id, patches, fixed)
        record = T.let({
          schema_version:    SCHEMA_VERSION,
          id:,
          published:         timestamp,
          modified:          timestamp,
          upstream:          [vuln_id],
          affected:          [entry],
          database_specific: { source: "generated" },
        }, T::Hash[Symbol, T.untyped])

        if upstream
          record[:summary] = upstream["summary"] if upstream["summary"]
          record[:details] = upstream["details"] if upstream["details"]
          record[:severity] = upstream["severity"] if upstream["severity"]
          record[:upstream] = ([vuln_id] + Array(upstream["aliases"])).uniq
          if (refs = upstream["references"])
            # OSV.dev merges NVD and cve.org reference lists without normalising
            # percent-encoding, so the same URL can appear twice (e.g. `%40` vs
            # `@`). Collapse those while keeping the same URL under distinct
            # `type` values, which the schema allows and which carries meaning.
            record[:references] = refs.uniq do |r|
              [r["type"], URI::RFC2396_PARSER.unescape(r["url"].to_s)]
            end
          end
        end

        record
      end

      sig { params(formula: Formula, vuln_id: String).returns(String) }
      def self.record_id(formula, vuln_id)
        "#{ID_PREFIX}-#{formula.name}-#{vuln_id}"
      end

      sig {
        params(formula: Formula, vuln_id: String, patches: T::Array[T::Hash[String, T.untyped]], fixed: String)
          .returns(T::Hash[Symbol, T.untyped])
      }
      def self.affected_entry(formula, vuln_id, patches, fixed)
        {
          package:            {
            ecosystem: ECOSYSTEM,
            name:      formula.name,
            purl:      purl(formula.name),
          },
          ranges:             [
            {
              type:   "ECOSYSTEM",
              events: [{ introduced: "0" }, { fixed: }],
            },
          ],
          ecosystem_specific: {
            fix:     "patch",
            patches: patches_resolving(patches, vuln_id).filter_map { |p| patch_ref(p) },
          },
        }
      end

      # Formula names use `[a-z0-9._+@-]`. Of those, `@` and `+` fall outside the
      # purl-spec unreserved set for the name component and must be
      # percent-encoded (`@` would otherwise be read as the name/version
      # separator; `+` is disallowed unencoded in a canonical purl name).
      PURL_NAME_ENCODE = T.let({ "@" => "%40", "+" => "%2B" }.freeze, T::Hash[String, String])
      private_constant :PURL_NAME_ENCODE

      sig { params(name: String).returns(String) }
      def self.purl(name)
        "pkg:brew/#{name.gsub(/[@+]/, PURL_NAME_ENCODE)}"
      end

      sig {
        params(serialized_patches: T::Array[T::Hash[String, T.untyped]], vuln_id: String)
          .returns(T::Array[T::Hash[String, T.untyped]])
      }
      def self.patches_resolving(serialized_patches, vuln_id)
        target = vuln_id.upcase
        serialized_patches.select do |p|
          Array(p["resolves"]).any? { |r| r.is_a?(Hash) && r["type"] == "security" && r["id"].to_s.upcase == target }
        end
      end

      PatchRef = T.type_alias { T::Hash[Symbol, T.any(String, T::Array[String])] }

      sig { params(patch: T::Hash[String, T.untyped]).returns(T.nilable(PatchRef)) }
      def self.patch_ref(patch)
        ref = T.let({}, PatchRef)
        ref[:type] = patch["type"] if patch["type"]
        ref[:url] = patch["url"] if patch["url"]
        ref[:file] = patch["file"] if patch["file"]
        ref[:apply] = patch["apply"] if patch["apply"]
        ref.presence
      end
    end
  end
end
