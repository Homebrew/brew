# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(formula: Formula, kegs: T::Array[Keg]).returns(T.nilable(T::Array[String])) }
      def formula_binaries(formula, kegs)
        binaries_keg = kegs.find(&:linked?) || kegs.last
        if binaries_keg
          binary_files = [binaries_keg/"bin", binaries_keg/"sbin"].select(&:directory?).flat_map do |dir|
            dir.children.select { |child| child.file? && child.executable? }
          end
          binary_files.map { |path| path.basename.to_s }
        elsif (path_exec_files = formula.bottle&.path_exec_files)
          path_exec_files.map { |path| File.basename(path) }
        end
      end

      sig { params(formula: Formula, installed: T::Boolean, verbose: T::Boolean).returns(T::Array[String]) }
      def formula_installation_status(formula, installed:, verbose:)
        return [Utils::InfoDisplay.installation_status(Tab.for_formula(formula))] if installed

        installation_status = ["Not installed"]
        if (bottle = formula.bottle)
          begin
            bottle.fetch_tab(quiet: !args.debug?) if verbose
            bottle_size = bottle.bottle_size
            installed_size = bottle.installed_size
            installation_status << "Bottle Size: #{Formatter.disk_usage_readable(bottle_size)}" if bottle_size
            if installed_size
              installation_status << "Installed Size: #{Formatter.disk_usage_readable(installed_size)}"
            end
          rescue RuntimeError => e
            odebug e
          end
        end

        installation_status
      end
    end
  end
end
