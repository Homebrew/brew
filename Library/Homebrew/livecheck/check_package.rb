# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Check one formula or cask, returning its result when printing JSON.
    sig {
      params(formula_or_cask: T.any(Formula, Cask::Cask), progress: Progress, full_name: T::Boolean,
             ambiguous_cask: T::Boolean, first: T::Boolean, check_resources: T::Boolean, json: T::Boolean,
             newer_only: T::Boolean, extract_plist: T::Boolean, debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean)
        .returns(T.nilable(T.any(T::Boolean, T::Hash[Symbol, T.anything])))
    }
    def self.check_package(formula_or_cask, progress:, full_name: false, ambiguous_cask: false, first: true,
                           check_resources: false, json: false, newer_only: false, extract_plist: false,
                           debug: false, quiet: false, verbose: false)
      formula = formula_or_cask if formula_or_cask.is_a?(Formula)
      head = formula&.head
      head&.downloader&.quiet!

      name = package_or_resource_name(formula_or_cask, full_name:)

      referenced_formula_or_cask, livecheck_references =
        resolve_livecheck_reference(formula_or_cask, full_name:, debug:)

      puts(first ? "" : "\n----------\n\n") if debug

      # Check skip conditions for a referenced formula/cask
      skip_options = { full_name:, extract_plist: }
      if referenced_formula_or_cask
        skip_info = SkipConditions.referenced_skip_information(referenced_formula_or_cask, name, **skip_options)
      end

      skip_info ||= SkipConditions.skip_information(formula_or_cask, **skip_options)
      if skip_info
        return skip_info if json && !newer_only

        SkipConditions.print_skip_information(skip_info) if !newer_only && !quiet
        return
      end

      # Use the `stable` version for comparison except for installed
      # HEAD-only formulae. A formula with `stable` and `head` that's
      # installed using `--head` will still use the `stable` version for
      # comparison.
      current = current_version(formula_or_cask)
      unless current
        raise Livecheck::Error, NO_CURRENT_VERSION_MSG unless json
        return if quiet

        return status_hash(formula_or_cask, "error", [NO_CURRENT_VERSION_MSG], full_name:)
      end

      current_str = current.to_s
      current = LivecheckVersion.create(formula_or_cask, current)

      head_only = formula&.head_only?
      latest = if head_only && (downloader = head&.downloader).is_a?(VCSDownloadStrategy)
        Version.new(downloader.fetch_last_commit)
      else
        version_info = latest_version(formula_or_cask, referenced_formula_or_cask:, livecheck_references:,
                                      json:, full_name:, verbose:, debug:)
        version_info[:latest] if version_info.present?
      end

      if check_resources && formula && formula.resources.present?
        resource_version_info = formula.resources.map do |resource|
          res_skip_info = SkipConditions.skip_information(resource)
          next res_skip_info if res_skip_info.present?

          res_version_info = resource_version(resource, latest.to_s, json:, full_name:, debug:, quiet:, verbose:)
          res_version_info.presence || status_hash(resource, "error", [NO_VERSIONS_MSG])
        end.compact_blank
        Homebrew.failed = true if resource_version_info.any? { |info| info[:status] == "error" }
        resource_version_info.each { |info| info.delete(:meta) } if json && !verbose
      end

      if latest.blank?
        raise Livecheck::Error, NO_VERSIONS_MSG unless json
        return if quiet

        return version_info if version_info.is_a?(Hash) && version_info[:status] && version_info[:messages]

        latest_info = status_hash(formula_or_cask, "error", [NO_VERSIONS_MSG], full_name:)
        latest_info[:resources] = resource_version_info if resource_version_info

        return latest_info
      end

      if (m = latest.to_s.match(/(.*)-release$/)) && !current.to_s.match(/.*-release$/)
        latest = Version.new(m[1])
      end

      latest_str = latest.to_s
      latest = LivecheckVersion.create(formula_or_cask, latest)

      # HEAD-only formulae compare commit hashes rather than ordered versions.
      outdated = current != latest && (head_only || current < latest)
      return if newer_only && !outdated

      info = {
        (formula ? :formula : :cask) => name,
        version: {
          current:             current_str,
          latest:              latest_str,
          latest_throttled:    version_info&.dig(:latest_throttled),
          outdated:,
          newer_than_upstream: (current > latest if !formula || formula.stable?),
        }.compact,
        meta:    { livecheck_defined: formula_or_cask.livecheck_defined? },
      }
      info[:meta][:head_only] = true if head_only
      info[:meta].merge!(version_info[:meta]) if version_info.present? && version_info.key?(:meta)

      info[:resources] = resource_version_info if resource_version_info

      if json
        progress.increment
        info.delete(:meta) unless verbose
        return info
      end
      puts if debug
      print_latest_version(info, verbose:, ambiguous_cask:)
      print_resources_info(resource_version_info, verbose:) if resource_version_info
      true
    rescue => e
      Homebrew.failed = true
      progress.increment if json
      report_error(formula_or_cask, e, json:, quiet:, debug:, full_name:, ambiguous_cask:).tap do
        print_resources_info(resource_version_info, verbose:) if !json && !quiet && resource_version_info
      end
    end
  end
end
