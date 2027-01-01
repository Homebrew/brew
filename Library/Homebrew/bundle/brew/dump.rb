# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      class << self
        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump(describe: false, no_restart: false)
          require "bundle/brew_services"

          requested_formula = formulae.select do |f|
            f[:installed_on_request?]
          end
          trusted_formulae = Homebrew::Trust.trusted_entries(:formula)
          requested_formula.map do |f|
            brewline = if describe && f[:desc].present?
              f[:desc].split("\n").map { |s| "# #{s}\n" }.join
            else
              ""
            end
            brewline += "brew \"#{f[:full_name]}\""

            args = f[:args].map { |arg| "\"#{arg}\"" }.sort.join(", ")
            brewline += ", args: [#{args}]" unless f[:args].empty?
            brewline += ", restart_service: :changed" if !no_restart && Services.started?(f[:full_name])
            brewline += ", link: #{f[:link?]}" unless f[:link?].nil?
            brewline += ", pin: true" if f[:pinned?]
            brewline += ", trusted: true" if trusted_formulae.include?(f[:full_name])
            brewline
          end.join("\n")
        end

        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump_output(describe: false, no_restart: false)
          dump(describe:, no_restart:)
        end

        private

        sig { params(formula: Formula).returns(T::Hash[Symbol, T.untyped]) }
        def add_formula(formula)
          hash = formula_to_hash formula

          raise "formulae_by_name is nil" if @formulae_by_name.nil?
          raise "formulae_by_full_name is nil" if @formulae_by_full_name.nil?

          @formulae_by_name[hash[:name]] = hash
          @formulae_by_full_name[hash[:full_name]] = hash

          hash
        end

        sig { params(formula: Formula).returns(T::Hash[Symbol, T.untyped]) }
        def formula_to_hash(formula)
          linked = formula.linked?
          # Only record a link setting when it differs from the default.
          link = linked if linked == formula.keg_only?
          keg = linked ? formula.linked_keg : formula.any_installed_prefix

          if keg
            require "tab"

            tab = Tab.for_keg(keg)
            args = tab.used_options.map(&:name)
            version = begin
              keg.realpath.basename
            rescue
              # silently handle broken symlinks
              nil
            end.to_s
            args << "HEAD" if version.start_with?("HEAD")
            installed_on_request = tab.installed_on_request if tab.installed_on_request_present?
          end

          bottled = if (stable = formula.stable) && stable.bottle_defined?
            bottle_hash = formula.bottle_hash.deep_symbolize_keys
            stable.bottled?
          end

          {
            name:                   formula.name,
            desc:                   formula.desc,
            oldnames:               formula.oldnames,
            full_name:              formula.full_name,
            aliases:                formula.aliases,
            any_version_installed?: formula.any_version_installed?,
            args:                   Array(args).uniq,
            version:,
            installed_on_request?:  installed_on_request != false,
            dependencies:           runtime_dependency_names(formula, tab),
            conflicts_with:         formula.conflicts.map(&:name),
            pinned?:                formula.pinned? || false,
            outdated?:              formula.outdated?,
            link?:                  link,
            bottle:                 bottle_hash || false,
            bottled:                bottled || false,
            official_tap:           formula.tap&.official? || false,
          }
        end

        sig { params(formula: Formula, tab: T.nilable(Tab)).returns(T::Array[String]) }
        def runtime_dependency_names(formula, tab)
          runtime_dependencies = if (runtime_deps = tab&.runtime_dependencies)
            runtime_deps.grep(Hash).filter_map { |dep| dep["full_name"] }
          end
          runtime_dependencies ||= formula.runtime_dependencies.map(&:name)
          runtime_dependencies.select do |name|
            name.is_a?(String) && Dependency.new(name).formula_name?
          end
        end
      end
    end
  end
end
