# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Outdated
      private

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).void }
      def print_outdated(formula_or_cask)
        unless formula_or_cask.is_a?(Formula)
          c = formula_or_cask

          if minimum_version.present?
            if verbose?
              pinned_version = " [pinned at #{c.pinned_version}]" if c.pinned?

              puts "#{c.token} (#{c.installed_version}) < #{minimum_version}#{pinned_version}"
            else
              puts c.token
            end
          else
            puts c.outdated_info(upgrade_greedy_cask?(args.greedy?, formula_or_cask), verbose?,
                                 false, args.greedy_latest?, args.greedy_auto_updates?)
          end

          return
        end

        f = formula_or_cask

        if verbose?
          outdated_kegs = formula_outdated_kegs(f)
          latest_formula = f.latest_formula

          current_version = if minimum_version.present?
            minimum_version
          elsif f.alias_changed? && !latest_formula.latest_version_installed?
            "#{latest_formula.name} (#{latest_formula.pkg_version})"
          elsif f.head?
            latest_head_version = f.latest_head_pkg_version(fetch_head: args.fetch_HEAD?)
            if outdated_kegs.any? { |k| k.version.to_s == latest_head_version.to_s }
              # There is a newer HEAD but the version number has not changed.
              "latest HEAD"
            else
              latest_head_version.to_s
            end
          else
            latest_formula.pkg_version.to_s
          end

          outdated_versions = outdated_kegs.group_by { |keg| Formulary.current_from_keg(keg).full_name }
                                           .sort_by { |full_name, _kegs| full_name }
                                           .map do |full_name, kegs|
            versions = kegs.map(&:version).join(", ")
            "#{full_name} (#{versions})"
          end.join(", ")

          pinned_version = " [pinned at #{f.pinned_version}]" if f.pinned?

          puts "#{outdated_versions} < #{current_version}#{pinned_version}"
        else
          puts f.full_installed_specified_name
        end
      end

      sig {
        params(
          formulae_or_casks: T::Array[T.any(Formula, Cask::Cask)],
        ).returns(T::Array[T::Hash[Symbol, T.untyped]])
      }
      def json_info(formulae_or_casks)
        formulae_or_casks.map do |formula_or_cask|
          if formula_or_cask.is_a?(Formula)
            f = formula_or_cask

            outdated_versions = formula_outdated_kegs(f).map(&:version)
            current_version = if minimum_version.present?
              minimum_version
            elsif f.head? && outdated_versions.any? { |v| v.to_s == f.pkg_version.to_s }
              "HEAD"
            else
              f.pkg_version.to_s
            end

            { name:               f.full_name,
              installed_versions: outdated_versions.map(&:to_s),
              current_version:,
              pinned:             f.pinned?,
              pinned_version:     f.pinned_version }
          else
            c = formula_or_cask

            if (minimum_version = self.minimum_version.presence)
              installed_version = c.installed_version
              raise Cask::CaskNotInstalledError, c if installed_version.nil?

              { name:               c.token,
                installed_versions: [installed_version],
                current_version:    minimum_version,
                pinned:             c.pinned?,
                pinned_version:     c.pinned_version }
            else
              greedy = upgrade_greedy_cask?(args.greedy?, formula_or_cask)
              info = c.outdated_info(greedy,
                                     verbose?, true, args.greedy_latest?, args.greedy_auto_updates?)
              T.cast(info, T::Hash[Symbol, T.untyped])
            end
          end
        end
      end

      sig { returns(T::Boolean) }
      def verbose?
        ($stdout.tty? || Context.current.verbose?) && !Context.current.quiet?
      end

      sig { params(version: T.nilable(T.any(TrueClass, String))).returns(T.nilable(Symbol)) }
      def json_version(version)
        version_hash = {
          nil  => nil,
          true => :default,
          "v1" => :v1,
          "v2" => :v2,
        }
        version_hash.fetch(version) { raise UsageError, "invalid JSON version: #{version}" }
      end
    end
  end
end
