# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        sig {
          override.params(formula_name: String, groups: T::Hash[String, T::Array[String]])
                  .returns(T::Array[String])
        }
        def prepare_aliases(formula_name, groups)
          ensure_alias_index
          errors = T.let([], T::Array[String])
          targets = T.let({}, T::Hash[String, T::Array[String]])
          protected = T.let({}, T::Hash[String, T::Boolean])
          owners = T.let({}, T::Hash[String, String])
          identity_owners = T.let({}, T::Hash[String, String])
          generated_paths = T.let([], T::Array[String])

          groups.each do |canonical_id, record_ids|
            check_alias_owners(record_ids, canonical_id, identity_owners, "identity", errors)
            paths = matching_alias_paths(record_ids)
            check_alias_owners(paths, canonical_id, owners, "alias family", errors)

            writable = T.let([], T::Array[String])
            generated = T.let([], T::Array[String])
            paths.each do |path|
              case alias_source(path, canonical_id, formula_name, errors)
              when "generated" then generated << path
              when "matched" then writable << path
              end
            end

            if generated.any?
              targets[canonical_id] = []
              protected[canonical_id] = true
              generated_paths.concat(generated)
              next
            end
            if writable.length > 1
              errors << "#{canonical_id}: multiple alias records found; consolidate the family before matching"
              next
            end

            targets[canonical_id] = writable.one? ? writable : [record_path(canonical_id)]
            protected[canonical_id] = false
          end
          return errors.uniq if errors.any?

          @alias_targets.merge!(targets)
          @protected_aliases.merge!(protected)
          @skipped_generated += generated_paths.uniq.length
          []
        end

        sig {
          params(path: String, canonical_id: String, formula_name: String, errors: T::Array[String])
            .returns(T.nilable(String))
        }
        def alias_source(path, canonical_id, formula_name, errors)
          existing = alias_record(path)
          if existing == :malformed
            errors << "#{canonical_id}: malformed alias #{path}; leaving family unchanged"
            return
          end
          unless existing.is_a?(Hash)
            errors << "#{canonical_id}: invalid alias #{path}; leaving family unchanged"
            return
          end
          if existing["id"] != File.basename(path, ".json")
            errors << "#{canonical_id}: #{path} has a mismatched id; leaving family unchanged"
            return
          end

          affected = existing["affected"]
          names = affected_formula_names(existing)
          if !affected.is_a?(Array) || !affected.one? || names != [formula_name]
            errors << "#{canonical_id}: #{path} has unsupported affected entries for " \
                      "#{formula_name}; leaving family unchanged"
            return
          end

          database_specific = existing["database_specific"]
          source = database_specific["source"] if database_specific.is_a?(Hash)
          return source if %w[generated matched].include?(source)

          errors << "#{canonical_id}: #{path} has unsupported source " \
                    "#{source.inspect}; leaving family unchanged"
          nil
        end
        private :alias_source

        sig {
          params(keys: T::Array[String], canonical_id: String, owners: T::Hash[String, String],
                 kind: String, errors: T::Array[String]).void
        }
        def check_alias_owners(keys, canonical_id, owners, kind, errors)
          keys.each do |key|
            owner = owners[key] ||= canonical_id
            next if owner == canonical_id

            errors << "#{canonical_id}: #{kind} also belongs to #{owner}; leaving both unchanged"
          end
        end
        private :check_alias_owners

        sig { override.params(record_id: String).returns(T::Boolean) }
        def alias_protected?(record_id)
          @protected_aliases.fetch(record_id, false)
        end
      end
    end
  end
end
