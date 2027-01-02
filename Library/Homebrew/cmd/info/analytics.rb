# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      private

      sig { void }
      def print_statistics
        return unless HOMEBREW_CELLAR.exist?

        count = Formula.racks.length
        keg_count = Utils.pluralize("keg", count, include_count: true)
        puts "#{keg_count}, #{HOMEBREW_CELLAR.dup.abv}"
      end

      sig { void }
      def print_analytics
        if args.days.present? && VALID_DAYS.exclude?(args.days)
          raise UsageError, "`--days` must be one of #{VALID_DAYS.join(", ")}."
        end

        if args.category.present?
          if args.named.present? && VALID_FORMULA_CATEGORIES.exclude?(args.category)
            raise UsageError,
                  "`--category` must be one of #{VALID_FORMULA_CATEGORIES.join(", ")} when querying formulae."
          end

          unless VALID_CATEGORIES.include?(args.category)
            raise UsageError, "`--category` must be one of #{VALID_CATEGORIES.join(", ")}."
          end
        end

        if args.no_named?
          Utils::Analytics.output(args:)
          return
        end

        resolved_info_packages.each_with_index do |(obj, _), i|
          puts unless i.zero?

          case obj
          when Formula
            Utils::Analytics.formula_output(obj, args:) if obj.core_formula?
          when Cask::Cask
            Utils::Analytics.cask_output(obj, args:) if obj.tap&.core_cask_tap?
          when FormulaOrCaskUnavailableError
            Utils::Analytics.output(filter: obj.name, args:)
          end
        end
      end

      sig { params(title: String, items: T::Array[NameSize]).void }
      def print_sizes_table(title, items)
        return if items.blank?

        ohai title

        total_size = items.sum(&:size)
        total_size_str = Formatter.disk_usage_readable(total_size)

        name_width = (items.map { |item| item.name.length } + [5]).max
        size_width = (items.map do |item|
          Formatter.disk_usage_readable(item.size).length
        end + [total_size_str.length]).max

        items.each do |item|
          puts format("%-#{name_width}s %#{size_width}s", item.name,
                      Formatter.disk_usage_readable(item.size))
        end

        puts format("%-#{name_width}s %#{size_width}s", "Total", total_size_str)
      end

      sig { params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask]).void }
      def print_sizes(formulae: [], casks: [])
        if formulae.blank? &&
           (args.formulae? || (!args.casks? && args.no_named?))
          formulae = Formula.installed
        end

        if casks.blank? &&
           (args.casks? || (!args.formulae? && args.no_named?))
          casks = Cask::Caskroom.casks
        end

        unless args.casks?
          formula_sizes = formulae.map do |formula|
            kegs = formula.installed_kegs(from_tap: true)
            size = kegs.sum(&:disk_usage)
            NameSize.new(name: formula.full_name, size:)
          end
          formula_sizes.sort_by! { |f| -f.size }
          print_sizes_table("Formulae sizes:", formula_sizes)
        end

        print_cask_sizes(casks)
      end

      sig { params(casks: T::Array[Cask::Cask]).void }
      def print_cask_sizes(casks)
        return if casks.blank? || args.formulae?

        cask_sizes = casks.filter_map do |cask|
          installed_version = cask.installed_version(from_tap: true)
          next if installed_version.blank?

          versioned_staged_path = cask.caskroom_path.join(installed_version)
          next unless versioned_staged_path.exist?

          size = versioned_staged_path.children.sum(&:disk_usage)
          NameSize.new(name: cask.full_name, size:)
        end
        cask_sizes.sort_by! { |c| -c.size }
        print_sizes_table("Casks sizes:", cask_sizes)
      end
    end
  end
end
