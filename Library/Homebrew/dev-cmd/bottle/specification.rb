# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bottle
      sig { params(formula: Formula).returns(Integer) }
      def bottle_rebuild(formula)
        if args.no_rebuild?
          0
        elsif args.keep_old?
          formula.bottle_specification.rebuild
        else
          ohai "Determining #{formula.full_name} bottle rebuild..."
          FormulaVersions.new(formula).formula_at_revision("origin/HEAD") do |upstream_formula|
            if formula.pkg_version == upstream_formula.pkg_version
              upstream_formula.bottle_specification.rebuild + 1
            else
              0
            end
          end || 0
        end
      end

      sig {
        params(
          bottle_tag: Utils::Bottles::Tag, cellar: String, relocatable: T::Boolean, skip_relocation: T::Boolean,
          padded: T::Boolean
        ).returns(T.any(Symbol, String))
      }
      def bottle_cellar(bottle_tag, cellar, relocatable:, skip_relocation:, padded:)
        if relocatable
          if skip_relocation
            BottleSpecification::ANY_SKIP_RELOCATION_CELLAR
          else
            BottleSpecification::ANY_CELLAR
          end
        elsif padded
          # Padded-prefix eligibility belongs in the tab, not formulae.
          bottle_tag.default_cellar
        else
          cellar
        end
      end

      private

      sig { params(old_spec: BottleSpecification, bottle: BottleSpecification, bottle_path: Pathname).void }
      def check_bottle_specification(old_spec, bottle, bottle_path)
        return if old_spec.checksums.empty?

        mismatches = [:root_url, :rebuild].reject do |key|
          old_spec.public_send(key) == bottle.public_send(key)
        end
        return if mismatches.empty?

        bottle_path.unlink if bottle_path.exist?

        mismatches.map! do |key|
          old_value = old_spec.public_send(key).inspect
          value = bottle.public_send(key).inspect
          "#{key}: old: #{old_value}, new: #{value}"
        end

        odie <<~EOS
          `--keep-old` was passed but there are changes in:
          #{mismatches.join("\n")}
        EOS
      end
    end
  end
end
