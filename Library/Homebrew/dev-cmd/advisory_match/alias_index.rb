# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        sig { params(record_id: String).returns(String) }
        def record_path(record_id)
          File.join(@dir, "#{record_id}.json")
        end

        sig { params(record_id: String).returns(T::Array[String]) }
        def alias_target_paths(record_id)
          @alias_targets.fetch(record_id) { [record_path(record_id)] }
        end

        sig { params(path: String).returns(T.untyped) }
        def alias_record(path)
          return @alias_records[path] if @alias_records.key?(path)

          @alias_records[path] = JSON.parse(File.read(path))
        rescue JSON::ParserError
          @alias_records[path] = :malformed
        end

        sig { params(record: T::Hash[String, T.untyped]).returns(T::Array[String]) }
        def affected_formula_names(record)
          Array(record["affected"]).filter_map do |entry|
            next unless entry.is_a?(Hash)

            package = entry["package"]
            next unless package.is_a?(Hash)
            next if package["ecosystem"] != Homebrew::Vulns::OsvExport::ECOSYSTEM

            package["name"]
          end.uniq
        end

        sig { void }
        def ensure_alias_index
          return if @alias_index_loaded

          Dir.glob(File.join(@dir, "BREW-*.json")).each do |path|
            existing = alias_record(path)
            next unless existing.is_a?(Hash)

            formula_names = affected_formula_names(existing)
            next unless formula_names.one?

            identities = Array(existing["upstream"]).grep(String).map do |id|
              "BREW-#{formula_names.fetch(0)}-#{id}"
            end.uniq
            @path_identities[path] = identities
            identities.each { |identity| (@identity_paths[identity] ||= []) << path }
          end
          @alias_index_loaded = true
        end

        sig { params(record_ids: T::Array[String]).returns(T::Array[String]) }
        def matching_alias_paths(record_ids)
          pending = record_ids.dup
          identities = T.let({}, T::Hash[String, T::Boolean])
          paths = T.let({}, T::Hash[String, T::Boolean])
          until pending.empty?
            identity = pending.shift
            next if identity.nil? || identities[identity]

            identities[identity] = true
            direct = record_path(identity)
            linked = [direct, *@identity_paths.fetch(identity, [])]
            linked.each do |path|
              next unless File.file?(path)
              next if paths[path]

              paths[path] = true
              pending.concat(@path_identities.fetch(path, []))
            end
          end
          paths.keys.sort
        end
      end
    end
  end
end
