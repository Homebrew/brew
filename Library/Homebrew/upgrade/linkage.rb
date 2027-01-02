# typed: strict
# frozen_string_literal: true

module Homebrew
  module Upgrade
    sig { params(dry_run: T::Boolean).returns(T.nilable(T::Array[Formula])) }
    def self.check_broken_dependents(dry_run:)
      # Update non-core installed formulae for linkage checks after upgrading
      # Don't need to check core formulae because we do so at CI time.
      installed_non_core_formulae = FormulaInstaller.installed.to_a.reject(&:core_formula?)
      return if installed_non_core_formulae.blank?

      # Assess the dependents tree again now we've upgraded.
      unless dry_run
        oh1 "Checking for dependents of upgraded formulae..."
        puts_no_installed_dependents_check_disable_message_if_not_already!
      end

      broken_dependents = find_broken_dependents(installed_non_core_formulae)
      if broken_dependents.blank?
        if dry_run
          ohai "No currently broken dependents found."
          opoo "If they are broken by the upgrade they will also be upgraded or reinstalled."
          return
        end
        ohai "No broken dependents found."
        return
      end

      outdated, current = broken_dependents.partition(&:outdated?)
      reinstallable_broken_dependents = current.reject(&:pinned?).sort { |a, b| depends_on(a, b) }
      outdated_pinned_broken_dependents = outdated.select(&:pinned?).sort { |a, b| depends_on(a, b) }

      # Print the pinned dependents.
      if outdated_pinned_broken_dependents.present?
        count = outdated_pinned_broken_dependents.count
        plural = Utils.pluralize("dependent", count)
        onoe "Not reinstalling #{count} broken and outdated, but pinned #{plural}:"
        $stderr.puts(outdated_pinned_broken_dependents.map do |f|
          "#{f.full_specified_name} #{f.pkg_version}"
        end.join(", "))
      end

      # Print the broken dependents.
      if reinstallable_broken_dependents.empty?
        ohai "No broken dependents to reinstall."
        return reinstallable_broken_dependents
      end

      dependent_count = Utils.pluralize("dependent", reinstallable_broken_dependents.count,
                                        include_count: true)
      ohai "Reinstalling #{dependent_count} with broken linkage from source:"
      puts_no_installed_dependents_check_disable_message_if_not_already!
      puts reinstallable_broken_dependents.map(&:full_specified_name)
                                          .join(", ")

      reinstallable_broken_dependents
    end
    private_class_method :check_broken_dependents

    sig { params(installed_non_core_formulae: T::Array[Formula]).returns(T::Array[Formula]) }
    private_class_method def self.find_broken_dependents(installed_non_core_formulae)
      CacheStoreDatabase.use(:linkage) do |db|
        installed_non_core_formulae.flat_map(&:runtime_installed_formula_dependents)
                                   .uniq
                                   .select do |f|
          keg = f.any_installed_keg
          next unless keg&.directory?

          LinkageChecker.new(
            keg,
            cache_db: T.cast(db, CacheStoreDatabase[String, T::Hash[String, T.anything]]),
          ).broken_library_linkage?
        end.compact
      end
    end
  end
end
