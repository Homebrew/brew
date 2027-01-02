# typed: strict
# frozen_string_literal: true

require "cask/caskroom"
require "dependents_message"
require "utils/output"

module Cask
  class Uninstall
    extend ::Utils::Output::Mixin

    sig {
      params(
        casks:    ::Cask::Cask,
        binaries: T::Boolean,
        force:    T::Boolean,
        verbose:  T::Boolean,
        dry_run:  T::Boolean,
      ).returns(T::Array[::Cask::Cask])
    }
    def self.uninstall_casks(*casks, binaries: false, force: false, verbose: false, dry_run: false)
      require "cask/installer"

      caught_exceptions = []
      casks_to_uninstall = []

      casks.each do |cask|
        odebug "Uninstalling Cask #{cask}"

        if !cask.installed? && !force
          if dry_run
            ofail CaskNotInstalledError.new(cask)
            next
          end

          raise CaskNotInstalledError, cask
        end

        next unless unpin_for_removal?(cask, force:, dry_run:)

        Installer.new(cask, binaries:, force:, verbose:).uninstall(dry_run:)
        casks_to_uninstall << cask
      rescue => e
        if dry_run
          ofail e
        else
          caught_exceptions << e
        end
        next
      end

      return casks_to_uninstall if dry_run
      return casks_to_uninstall if caught_exceptions.empty?

      raise MultipleCaskErrors, caught_exceptions if caught_exceptions.count > 1

      raise caught_exceptions.fetch(0)
    end

    sig { params(cask: ::Cask::Cask, force: T::Boolean, dry_run: T::Boolean).returns(T::Boolean) }
    def self.unpin_for_removal?(cask, force:, dry_run: false)
      return true unless cask.pinned?

      unless force
        onoe "#{cask.full_name} is pinned. You must unpin it to uninstall."
        return false
      end

      return true if dry_run

      cask.unpin
      true
    end

    sig { params(casks: ::Cask::Cask, named_args: T::Array[String]).void }
    def self.check_dependent_casks(*casks, named_args: [])
      return if casks.empty?

      dependents = []
      requireds = Set.new
      all_installed = Caskroom.casks
      # `Caskroom.casks` gives a renamed cask its new token even if it is still installed under its old one.
      targets = casks.to_h { |cask| [cask.installed_caskfile, cask] }.except(nil)
      remaining = all_installed.reject do |installed|
        targets.key?(installed.installed_caskfile) || casks.any? do |target|
          target.token == installed.token && (target.tap.nil? || target.tap == installed.tap)
        end
      end
      installed = Caskroom.casks_by_name(casks + all_installed)
      remaining_names = remaining.to_set(&:full_name)

      remaining.each do |dependent|
        dependencies = dependent.depends_on.cask.filter_map { |ref| installed[ref.downcase] }
        required = dependencies.reject { |dependency| remaining_names.include?(dependency.full_name) }
        next if required.empty?

        requireds.merge(required.map { |cask| targets.fetch(cask.installed_caskfile, cask).token })
        dependents << dependent.token
      end

      return if dependents.empty?

      DependentsMessage.new(requireds.to_a, dependents, named_args:).output
    end
  end
end
