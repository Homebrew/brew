# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrUpload
      private

      sig { params(bottles_hash: T::Hash[String, T.untyped]).void }
      def check_bottle_commits!(bottles_hash)
        # Check the bottle commits did not break `brew audit`
        if !args.upload_only? && !args.no_commit?
          audit_args = ["audit", "--skip-style"]
          audit_args << "--verbose" if args.verbose?
          audit_args << "--debug" if args.debug?
          audit_args += bottles_hash.keys
          Utils::BrewCommand.run!(*audit_args)
        end

        check_transition_bottles!(bottles_hash)
      end

      sig { params(bottles_hash: T::Hash[String, T.untyped]).void }
      def check_transition_bottles!(bottles_hash)
        # Reload the bottle block written by `brew bottle --merge`.
        Formulary.clear_cache
        transition = BottleTransition.new
        bottles_hash.each do |name, bottle_hash|
          formula = Utils::Bottles.formula_from_bottle_metadata(name, bottle_hash.fetch("formula").fetch("path"))
          next unless transition.required?(formula)

          spec = formula.bottle_specification
          transition.check!(formula, tags: spec.collector.tags)
          bottle = bottle_hash.fetch("bottle")
          tags = bottle.fetch("tags").keys.map { |tag| Utils::Bottles.tag(tag.to_sym) }
          if !args.keep_old? && tags.exclude?(BottleTransition.tag) && tags.exclude?(Utils::Bottles.tag(:all))
            raise UsageError, <<~EOS
              #{formula.full_name} #{formula.pkg_version}: upload set is missing
              #{BottleTransition.tag} or `all` bottle artifacts.
              Restore the matching bottle artifacts and JSON files before retrying.
            EOS
          end

          root_url = bottle.fetch("root_url")
          metadata_matches = bottle_hash.fetch("formula").fetch("pkg_version") == formula.pkg_version.to_s &&
                             bottle.fetch("rebuild", 0).to_i == spec.rebuild &&
                             (GitHubPackages.root_url_if_match(root_url) || root_url) == spec.root_url &&
                             bottle.fetch("tags").all? do |tag, tag_hash|
                               tag_spec = spec.collector.specification_for(Utils::Bottles.tag(tag.to_sym),
                                                                           no_older_versions: true)
                               tag_spec && tag_spec.checksum.hexdigest == tag_hash.fetch("sha256")
                             end
          next if metadata_matches

          raise UsageError, "#{formula.full_name}: bottle metadata does not match the committed formula."
        end
      end

      sig { params(bottles_hash: T::Hash[String, T.untyped]).void }
      def check_bottled_formulae!(bottles_hash)
        bottles_hash.each do |name, bottle_hash|
          formula_version = Utils::Bottles.formula_from_bottle_metadata(
            name, bottle_hash.fetch("formula").fetch("path")
          ).pkg_version
          bottle_version = PkgVersion.parse bottle_hash["formula"]["pkg_version"]
          next if formula_version == bottle_version

          odie "Bottles are for #{name} #{bottle_version} but formula is version #{formula_version}!"
        end
      end
    end
  end
end
