# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      sig { params(formula: Formula).void }
      def annotate_added_dependencies(formula)
        return unless GitHub::Actions.env_set?
        return if @added_formulae.include?(formula.name)
        return if (git = self.git).nil?

        direct_runtime_dependencies = formula.deps.reject do |dependency|
          dependency.build? || dependency.optional? || dependency.test?
        end

        line = added_dependency_line(git, formula, direct_runtime_dependencies)
        return unless line

        formula_tap = formula.tap!
        previous_formula_paths = Utils.safe_popen_read(
          git, "-C", repository, "diff", "--no-ext-diff", "--no-renames", "--name-only", "--diff-filter=MD",
          "-z", "origin/HEAD", "HEAD"
        ).split("\0").select { |path| formula_tap.formula_file?(path) }.to_h do |path|
          [formula_tap.formula_file_to_name(repository/path), repository/path]
        end
        previous_dependency_names = recursive_runtime_dependency_names(
          dependency_impact_formula(
            formula.full_name, previous_formula_paths:, spec: formula.active_spec_sym
          ).deps.to_a,
          previous_formula_paths:,
        )
        current_dependency_names = recursive_runtime_dependency_names(direct_runtime_dependencies)
        added_dependency_names = (current_dependency_names - previous_dependency_names).sort
        removed_dependency_names = (previous_dependency_names - current_dependency_names).sort
        return if added_dependency_names.empty? && removed_dependency_names.empty?

        message = dependency_change_message(added_dependency_names, removed_dependency_names)
        puts GitHub::Actions::Annotation.new(
          :warning,
          message,
          file:  formula.path.to_s.delete_prefix("#{repository}/"),
          line:,
          title: "#{formula}: dependency impact",
        )
      rescue => e
        opoo "Failed to determine dependency impact for #{formula.full_name}: #{e}"
      end

      private

      sig {
        params(added_dependency_names: T::Array[String], removed_dependency_names: T::Array[String])
          .returns(String)
      }
      def dependency_change_message(added_dependency_names, removed_dependency_names)
        size_changes = (added_dependency_names + removed_dependency_names).map do |formula_name|
          size = dependency_installed_size(formula_name)
          next if size.nil?

          added_dependency_names.include?(formula_name) ? size : -size
        rescue DownloadError, FormulaUnavailableError, Resource::BottleManifest::Error
          nil
        end
        dependency_change = added_dependency_names.count - removed_dependency_names.count
        message = "Recursive runtime dependencies on #{Utils::Bottles.tag}: " \
                  "#{added_dependency_names.count} added, #{removed_dependency_names.count} removed " \
                  "(net change: #{dependency_change}). Installed size change: "
        unknown_size_count = size_changes.count(&:nil?)
        message << if size_changes.drop(added_dependency_names.count).any?(&:nil?)
          "unknown"
        else
          size = size_changes.compact.sum
          size_qualifier = unknown_size_count.positive? ? "at least " : ""
          size_sign = size.positive? ? "+" : ""
          "#{size_qualifier}#{size_sign}#{Formatter.disk_usage_readable(size)}"
        end
        if unknown_size_count.positive?
          unknown_sizes = Utils.pluralize("unknown size", unknown_size_count, include_count: true)
          message << " (#{unknown_sizes})"
        end
        message << "."
        message << " Added: `#{added_dependency_names.join("`, `")}`." if added_dependency_names.present?
        message << " Removed: `#{removed_dependency_names.join("`, `")}`." if removed_dependency_names.present?
        message
      end

      sig { params(formula_name: String).returns(T.nilable(Integer)) }
      def dependency_installed_size(formula_name)
        installed_sizes = @dependency_impact_installed_sizes ||=
          T.let({}, T.nilable(T::Hash[String, T.nilable(Integer)]))
        unless installed_sizes.key?(formula_name)
          installed_sizes[formula_name] =
            if (bottle = Formulary.factory(formula_name).bottle_for_tag(Utils::Bottles.tag))
              bottle.fetch_tab(quiet: true)
              bottle.installed_size
            end
        end
        installed_sizes[formula_name]
      end

      sig { params(git: String, formula: Formula, dependencies: T::Array[Dependency]).returns(T.nilable(Integer)) }
      def added_dependency_line(git, formula, dependencies)
        new_line = T.let(nil, T.nilable(Integer))
        Utils.safe_popen_read(
          git, "-C", repository, "diff", "--no-ext-diff", "--unified=0", "origin/HEAD", "HEAD", "--",
          formula.path.relative_path_from(repository).to_s
        ).each_line.lazy.filter_map do |diff_line|
          if (match = diff_line.match(/^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/))
            new_line = match[1]&.to_i
            next
          end

          number = new_line
          next if number.nil?

          if diff_line.start_with?("+") && !diff_line.start_with?("+++")
            dependency_name = diff_line[/^\+\s*depends_on\s+["']([^"']+)["']/, 1]
            new_line = number + 1
          elsif !diff_line.start_with?("-", "\\ No newline at end of file")
            new_line = number + 1
            next
          else
            next
          end
          next if dependency_name.blank?

          next unless dependencies.any? do |runtime_dependency|
            dependency_name_match?(runtime_dependency, dependency_name)
          end

          number
        end.first
      end
    end
  end
end
