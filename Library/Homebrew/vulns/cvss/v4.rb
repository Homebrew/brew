# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module CVSS
      # CVSS v4.0 base score.
      # See https://www.first.org/cvss/v4-0/specification-document.
      module V4
        # Steps of each base metric value below the most severe one.
        LEVELS = T.let(
          {
            "AV" => { "N" => 0, "A" => 1, "L" => 2, "P" => 3 },
            "AC" => { "L" => 0, "H" => 1 },
            "AT" => { "N" => 0, "P" => 1 },
            "PR" => { "N" => 0, "L" => 1, "H" => 2 },
            "UI" => { "N" => 0, "P" => 1, "A" => 2 },
            "VC" => { "H" => 0, "L" => 1, "N" => 2 },
            "VI" => { "H" => 0, "L" => 1, "N" => 2 },
            "VA" => { "H" => 0, "L" => 1, "N" => 2 },
            "SC" => { "H" => 0, "L" => 1, "N" => 2 },
            "SI" => { "H" => 0, "L" => 1, "N" => 2 },
            "SA" => { "H" => 0, "L" => 1, "N" => 2 },
          }.freeze,
          T::Hash[String, T::Hash[String, Integer]],
        )
        private_constant :LEVELS

        # The MacroVector scores that base metrics can reach, from
        # https://github.com/FIRSTdotorg/cvss-v4-calculator/blob/main/cvss_lookup.js.
        # The digits are the levels of the equivalence classes EQ1 to EQ6.
        MACROVECTOR_SCORES = T.let(
          {
            "000100" => 10.0, "000101" => 9.6, "000200" => 9.3, "000201" => 9.0,
            "001100" => 9.3, "001101" => 9.2, "001200" => 8.8, "001201" => 8.0,
            "002101" => 7.9, "002201" => 6.9, "010100" => 9.5, "010101" => 9.1,
            "010200" => 9.2, "010201" => 8.1, "011100" => 9.2, "011101" => 8.2,
            "011200" => 8.4, "011201" => 7.0, "012101" => 7.1, "012201" => 6.3,
            "100100" => 9.4, "100101" => 8.9, "100200" => 8.7, "100201" => 7.5,
            "101100" => 8.6, "101101" => 7.6, "101200" => 7.2, "101201" => 5.7,
            "102101" => 6.5, "102201" => 5.3, "110100" => 9.0, "110101" => 7.7,
            "110200" => 7.7, "110201" => 6.6, "111100" => 7.4, "111101" => 5.9,
            "111200" => 6.1, "111201" => 5.2, "112101" => 5.8, "112201" => 2.3,
            "200100" => 8.6, "200101" => 7.4, "200200" => 7.0, "200201" => 5.4,
            "201100" => 7.2, "201101" => 5.7, "201200" => 5.3, "201201" => 3.6,
            "202101" => 4.7, "202201" => 2.4, "210100" => 7.3, "210101" => 5.5,
            "210200" => 5.4, "210201" => 4.3, "211100" => 6.1, "211101" => 5.1,
            "211200" => 4.6, "211201" => 1.8, "212101" => 2.4, "212201" => 1.0
          }.freeze,
          T::Hash[String, Float],
        )
        private_constant :MACROVECTOR_SCORES

        # Threat and environmental metrics are ignored, as for v3.x, which leaves
        # EQ5 at 0 and makes EQ6 depend on EQ3 alone.
        sig { params(vector: String).returns(T.nilable(Float)) }
        def self.base_score(vector)
          levels = parse(vector)
          return if levels.nil?

          exploitability = levels.fetch_values("AV", "PR", "UI")
          vulnerable_impact = levels.fetch_values("VC", "VI", "VA")
          subsequent_impact = levels.fetch_values("SC", "SI", "SA")
          return 0.0 if (vulnerable_impact + subsequent_impact).all?(2)

          eq1 = exploitability_level(levels, exploitability)
          eq2 = levels.fetch_values("AC", "AT").max
          eq3 = if vulnerable_impact.first(2).all?(0)
            0
          elsif vulnerable_impact.include?(0)
            1
          else
            2
          end
          eq4 = subsequent_impact.include?(0) ? 1 : 2
          eq6 = eq3 / 2

          score = macrovector_score(eq1, eq2, eq3, eq4, eq6)
          return if score.nil?

          lower_eq1 = macrovector_score(eq1 + 1, eq2, eq3, eq4, eq6)
          lower_eq2 = macrovector_score(eq1, eq2 + 1, eq3, eq4, eq6)
          lower_eq3_eq6 = [
            macrovector_score(eq1, eq2, eq3, eq4, eq6 + 1),
            macrovector_score(eq1, eq2, eq3 + 1, eq4, eq6),
          ].compact.max
          lower_eq4 = macrovector_score(eq1, eq2, eq3, eq4 + 1, eq6)

          # How far the vector is from the most severe one in its MacroVector,
          # as a share of the score difference to the next lower MacroVector.
          # EQ2 and EQ5 have a lower MacroVector but no distance within it.
          reductions = [
            ((score - lower_eq1) * (exploitability.sum - eq1) / 4 if lower_eq1),
            (0.0 if lower_eq2),
            ((score - lower_eq3_eq6) * (vulnerable_impact.sum - eq3) / (7 + eq3) if lower_eq3_eq6),
            ((score - lower_eq4) * subsequent_impact.sum / 5 if lower_eq4),
            0.0,
          ].compact

          (score - (reductions.sum / reductions.length)).round(1).to_f
        end

        sig { params(levels: T::Hash[String, Integer], exploitability: T::Array[Integer]).returns(Integer) }
        private_class_method def self.exploitability_level(levels, exploitability)
          if exploitability.all?(0)
            0
          elsif exploitability.include?(0) && levels.fetch("AV") < 3
            1
          else
            2
          end
        end

        sig { params(vector: String).returns(T.nilable(T::Hash[String, Integer])) }
        private_class_method def self.parse(vector)
          metrics = vector.split("/").to_h do |part|
            name, value = part.split(":", 2)
            [name.to_s, value.to_s]
          end
          levels = LEVELS.to_h { |metric, values| [metric, values[metrics[metric].to_s]] }.compact
          levels if levels.length == LEVELS.length
        end

        sig {
          params(eq1: Integer, eq2: Integer, eq3: Integer, eq4: Integer, eq6: Integer).returns(T.nilable(Float))
        }
        private_class_method def self.macrovector_score(eq1, eq2, eq3, eq4, eq6)
          MACROVECTOR_SCORES["#{eq1}#{eq2}#{eq3}#{eq4}0#{eq6}"]
        end
      end
    end
  end
end
