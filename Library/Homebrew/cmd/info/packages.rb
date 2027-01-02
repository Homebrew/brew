# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(formula: Formula).void }
      def info_formula_summary(formula)
        kegs = formula.installed_kegs(from_tap: true)
        tab = Tab.for_formula(formula)
        version = kegs.sort_by(&:scheme_and_version)
                      .map { |keg| keg.version.to_s }
                      .join(", ")
        version = "-" if version.blank?

        puts oh1_title(info_summary_title(formula.full_name, formula.desc, installed: kegs.any?))
        if kegs.empty?
          puts "Formula from #{github_info(formula)}"
          puts "Not installed"
        else
          source = formula.tap&.name ||
                   T.cast(tab.source["tap"], T.nilable(String)) ||
                   T.cast(tab.source["path"], T.nilable(String)) ||
                   github_info(formula)
          puts "Formula from #{source}"
          puts Utils::InfoDisplay.installation_summary(version, tab)
        end
      end

      private

      sig {
        params(only: T.nilable(Symbol))
          .returns(T::Array[[T.any(Formula, Cask::Cask, FormulaOrCaskUnavailableError), T.nilable(Tap)]])
      }
      def resolved_info_packages(only: args.only_formula_or_cask)
        objects = args.named.to_formulae_and_casks_and_unavailable(only:, method: :resolve_cask, uniq: false)
        resolved = args.named.downcased_unique_named.zip(objects).map do |name, obj|
          case obj
          when Formula, Cask::Cask
            name.include?("/") ? [obj, nil] : installed_resolution(obj)
          when FormulaOrCaskUnavailableError then [obj, nil]
          when NoSuchKegError then raise obj
          else raise TypeError, "Unexpected package for #{name}"
          end
        end
        resolved.uniq { |obj, _| obj.is_a?(FormulaOrCaskUnavailableError) ? obj : Utils.fully_qualified_name(obj) }
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), quiet: T::Boolean, shadowed_by: T.nilable(Tap)).void }
      def info_formula_or_cask(formula_or_cask, quiet:, shadowed_by: nil)
        case formula_or_cask
        when Formula
          if quiet
            info_formula_summary(formula_or_cask)
          else
            info_formula(formula_or_cask, shadowed_by:)
          end
        when Cask::Cask
          if quiet
            installed_version = formula_or_cask.installed_version(from_tap: true)
            installed = installed_version.present?
            tab = Cask::Tab.for_cask(formula_or_cask)

            puts oh1_title(info_summary_title(
                             formula_or_cask.full_name,
                             formula_or_cask.desc.presence&.then do |desc|
                               display_names = if formula_or_cask.name.present?
                                 "(#{formula_or_cask.name.join(", ")}) "
                               end
                               "#{display_names}#{desc}"
                             end,
                             installed:,
                           ))
            if installed
              source = installed_cask_source(formula_or_cask, tab)
              puts "Cask from #{source}"
              puts Utils::InfoDisplay.installation_summary(installed_version, tab)
            else
              puts "Cask from #{github_info(formula_or_cask)}"
              puts "Not installed"
            end
          else
            info_cask(formula_or_cask, shadowed_by:)
          end
        end
      end

      sig { params(formula_or_cask: Cask::Cask, tab: Cask::Tab).returns(String) }
      def installed_cask_source(formula_or_cask, tab)
        formula_or_cask.tap&.name ||
          T.cast(tab.source["tap"], T.nilable(String)) ||
          formula_or_cask.sourcefile_path&.to_s ||
          T.cast(tab.source["path"], T.nilable(String)) ||
          github_info(formula_or_cask)
      end

      sig { params(name: String, description: T.nilable(String), installed: T::Boolean).returns(String) }
      def info_summary_title(name, description, installed:)
        name = pretty_installed(name) if installed

        description_suffix = description.present? ? ": #{description}" : ""
        "#{name}#{description_suffix}"
      end

      sig { params(cask: Cask::Cask, shadowed_by: T.nilable(Tap)).void }
      def info_cask(cask, shadowed_by:)
        require "cask/info"

        Cask::Info.info(cask, args:, shadowed_by:)
      end
    end
  end
end
