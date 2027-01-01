# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(remote: String, path: String).returns(String) }
      def github_remote_path(remote, path)
        if remote =~ %r{^(?:https?://|git(?:@|://))github\.com[:/](.+)/(.+?)(?:\.git)?$}
          "https://github.com/#{Regexp.last_match(1)}/#{Regexp.last_match(2)}/blob/HEAD/#{path}"
        else
          "#{remote}/#{path}"
        end
      end

      sig { params(names: T::Array[String], build: T::Boolean).returns(T::Array[String]) }
      def self.installed_dependent_names(names, build: false)
        installed_kegs = cache[:installed_kegs] ||= Formula.racks.filter_map do |rack|
          keg = Keg.from_rack(rack)
          keg if keg && (keg/AbstractTab::FILENAME).file?
        rescue JSON::ParserError
          nil
        end
        installed_kegs.filter_map do |keg|
          # Only kegs built from source need their build dependencies again.
          next if build && keg.tab.poured_from_bottle

          dependency_names = keg_dependency_names(keg, build:)
          keg.name if dependency_names.any? { names.include?(Utils.name_from_full_name(it)) }
        rescue FormulaUnavailableError, TapFormulaAmbiguityError, Homebrew::UntrustedTapError,
               JSON::ParserError
          nil
        end.sort.uniq
      end

      sig { params(keg: Keg, build: T::Boolean).returns(T::Array[String]) }
      private_class_method def self.keg_dependency_names(keg, build:)
        if build
          keg.to_formula.deps.select(&:build?).map(&:name)
        elsif (tab_dependencies = keg.runtime_dependencies)
          # Loading every installed formula is slow, so read the receipt's list.
          tab_dependencies.filter_map { it["full_name"] }
        else
          keg.to_formula.runtime_dependencies(keg:).map(&:name)
        end
      end

      sig { params(quiet: T::Boolean).void }
      def print_info(quiet: false)
        resolved_info_packages.each_with_index do |(obj, shadowed_by), i|
          puts unless i.zero?

          if obj.is_a?(FormulaOrCaskUnavailableError)
            # The formula/cask could not be found
            ofail obj.message
            # No formula with this name, try a missing formula lookup
            require "missing_formula"
            if (reason = MissingFormula.reason(obj.name, show_info: true))
              $stderr.puts reason
            end
          else
            info_formula_or_cask(obj, quiet:, shadowed_by:)
          end
        end
      end

      sig { params(package: T.any(Formula, Cask::Cask)).returns([T.any(Formula, Cask::Cask), T.nilable(Tap)]) }
      def installed_resolution(package)
        installed = case package
        when Formula
          keg = package.installed_kegs.last
          name = keg.tab.other_tap_name(package, keg.name) if keg
          Formulary.factory(name) if name
        when Cask::Cask
          name = package.installed_name_from_other_tap
          Cask::CaskLoader.load_prefer_installed(name, config: package.config) if name
        end
        installed ? [installed, package.tap] : [package, nil]
      rescue FormulaUnavailableError, TapFormulaAmbiguityError
        [package, nil]
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(String) }
      def github_info(formula_or_cask)
        tap = T.let(nil, T.nilable(Tap))
        path = case formula_or_cask
        when Formula
          formula = formula_or_cask
          tap = formula.tap
          return formula.path.to_s if tap.blank? || tap.remote.blank?
          # The formula file may live outside the tap (e.g. loaded from a keg's
          # `.brew/` directory after the formula was removed from its tap), in
          # which case there is no meaningful upstream URL to link to.
          return formula.path.to_s unless formula.path.to_s.start_with?("#{tap.path}/")

          relative_path = formula.path.relative_path_from(tap.path)
          if !formula.loaded_from_api? && tracked_files(tap).exclude?(relative_path.to_s)
            installed_path = Formulary.keg_formula_path(formula.opt_prefix, formula.name)
            return installed_path.to_s if installed_path.file? && Tab.for_keg(formula.opt_prefix).tap == tap

            return formula.path.to_s
          end

          relative_path
        when Cask::Cask
          cask = formula_or_cask
          tap = cask.tap
          return cask.sourcefile_path.to_s if tap.blank? || tap.remote.blank?

          sourcefile_path = cask.sourcefile_path
          if !sourcefile_path || sourcefile_path.extname != ".rb"
            return "#{tap.default_remote}/blob/HEAD/#{tap.relative_cask_path(cask.token)}"
          end

          return sourcefile_path.to_s unless sourcefile_path.to_s.start_with?("#{tap.path}/")

          sourcefile_path.relative_path_from(tap.path)
        end

        remote = tap.remote
        raise "unexpected nil tap.remote" unless remote

        github_remote_path(remote, path.to_s)
      end

      private

      sig { params(tap: Tap).returns(T::Set[String]) }
      def tracked_files(tap)
        @tracked_files ||= T.let({}, T.nilable(T::Hash[Tap, T::Set[String]]))
        @tracked_files[tap] ||= Utils.popen_read(Utils::Git.git, "-C", tap.path, "ls-files",
                                                 "-z").split("\0").to_set
      end
    end
  end
end
