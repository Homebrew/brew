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
      downloader = head_downloader(formula_or_cask)

      name = package_or_resource_name(formula_or_cask, full_name:)

      referenced_formula_or_cask, livecheck_references =
        resolve_livecheck_reference(formula_or_cask, full_name:, debug:)

      puts(first ? "" : "\n----------\n\n") if debug

      skip_info = package_skip_information(formula_or_cask, referenced_formula_or_cask, name,
                                           full_name:, extract_plist:)
      if skip_info
        return report_skip_info(skip_info, newer_only:, json:, quiet:)
      end

      # Use the `stable` version for comparison except for installed
      # HEAD-only formulae. A formula with `stable` and `head` that's
      # installed using `--head` will still use the `stable` version for
      # comparison.
      current = current_version(formula_or_cask)
      unless current
        return version_error(formula_or_cask, NO_CURRENT_VERSION_MSG, json:, quiet:, full_name:)
      end

      latest = if downloader
        Version.new(downloader.fetch_last_commit)
      else
        version_info = latest_version(formula_or_cask, referenced_formula_or_cask:, livecheck_references:,
                                      json:, full_name:, verbose:, debug:)
        version_info&.fetch(:latest, nil)
      end

      if check_resources && formula_or_cask.is_a?(Formula)
        resource_version_info = resource_versions(formula_or_cask, latest.to_s, json:, full_name:, debug:, quiet:,
                                                  verbose:).presence
      end

      if latest.blank?
        return version_error(formula_or_cask, NO_VERSIONS_MSG, json:, quiet:, full_name:,
                             version_info:, resources: resource_version_info)
      end

      info = package_version_info(formula_or_cask, name, current, latest, version_info:,
                                  resource_version_info:, newer_only:)
      return unless info

      report_package_version(info, resource_version_info, progress, json:, verbose:, debug:, ambiguous_cask:)
    rescue => e
      Homebrew.failed = true
      progress.increment if json
      report_error(formula_or_cask, e, json:, quiet:, debug:, full_name:, ambiguous_cask:).tap do
        report_resource_errors(resource_version_info, json:, quiet:, verbose:)
      end
    end

    sig {
      params(resources: T.nilable(T::Array[T::Hash[Symbol, T.anything]]), json: T::Boolean,
             quiet: T::Boolean, verbose: T::Boolean).void
    }
    private_class_method def self.report_resource_errors(resources, json:, quiet:, verbose:)
      print_resources_info(resources, verbose:) if !json && !quiet && resources
    end

    sig {
      params(skip_info: T::Hash[Symbol, T.anything], newer_only: T::Boolean, json: T::Boolean, quiet: T::Boolean)
        .returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    private_class_method def self.report_skip_info(skip_info, newer_only:, json:, quiet:)
      return if newer_only
      return skip_info if json

      SkipConditions.print_skip_information(skip_info) unless quiet
      nil
    end

    sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(VCSDownloadStrategy)) }
    private_class_method def self.head_downloader(formula_or_cask)
      return unless formula_or_cask.is_a?(Formula)

      downloader = formula_or_cask.head&.downloader
      downloader&.quiet!
      downloader if formula_or_cask.head_only? && downloader.is_a?(VCSDownloadStrategy)
    end

    sig {
      params(info: T::Hash[Symbol, T.anything],
             resource_version_info: T.nilable(T::Array[T::Hash[Symbol, T.anything]]),
             progress: Progress, json: T::Boolean, verbose: T::Boolean, debug: T::Boolean, ambiguous_cask: T::Boolean)
        .returns(T.any(T::Boolean, T::Hash[Symbol, T.anything]))
    }
    def self.report_package_version(info, resource_version_info, progress, json:, verbose:, debug:, ambiguous_cask:)
      if json
        progress.increment
        info.delete(:meta) unless verbose
        return info
      end
      puts if debug
      print_latest_version(info, verbose:, ambiguous_cask:)
      print_resources_info(resource_version_info, verbose:) if resource_version_info
      true
    end
    private_class_method :report_package_version

    sig {
      params(formula_or_cask: T.any(Formula, Cask::Cask), name: String, current: Version,
             latest: Version, version_info: T.nilable(T::Hash[Symbol, T.anything]),
             resource_version_info: T.nilable(T::Array[T::Hash[Symbol, T.anything]]), newer_only: T::Boolean)
        .returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def self.package_version_info(formula_or_cask, name, current, latest, version_info:,
                                  resource_version_info:, newer_only:)
      formula = formula_or_cask if formula_or_cask.is_a?(Formula)
      head_only = formula&.head_only?
      current_str = current.to_s
      current = LivecheckVersion.create(formula_or_cask, current)

      if (m = latest.to_s.match(/(.*)-release$/)) && !current.to_s.match(/.*-release$/)
        latest = Version.new(m[1].to_s)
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
      info[:meta].merge!(version_info.to_h.fetch(:meta, {}))

      info[:resources] = resource_version_info if resource_version_info
      info
    end
    private_class_method :package_version_info

    sig {
      params(package: T.any(Formula, Cask::Cask), message: String, json: T::Boolean, quiet: T::Boolean,
             full_name: T::Boolean, version_info: T.nilable(T::Hash[Symbol, T.anything]),
             resources: T.nilable(T::Array[T::Hash[Symbol, T.anything]]))
        .returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def self.version_error(package, message, json:, quiet:, full_name:, version_info: nil, resources: nil)
      raise Livecheck::Error, message unless json
      return if quiet
      return version_info if version_info && version_info[:status] && version_info[:messages]

      info = status_hash(package, "error", [message], full_name:)
      info[:resources] = resources if resources
      info
    end
    private_class_method :version_error

    sig {
      params(formula_or_cask: T.any(Formula, Cask::Cask), reference: T.nilable(T.any(Formula, Cask::Cask)),
             name: String, full_name: T::Boolean, extract_plist: T::Boolean).returns(T.nilable(Output::StatusHash))
    }
    def self.package_skip_information(formula_or_cask, reference, name, full_name:, extract_plist:)
      # Check skip conditions for a referenced formula/cask
      skip_info = SkipConditions.referenced_skip_information(reference, name, full_name:, extract_plist:) if reference
      skip_info || SkipConditions.skip_information(formula_or_cask, full_name:, extract_plist:)
    end
    private_class_method :package_skip_information
  end
end
