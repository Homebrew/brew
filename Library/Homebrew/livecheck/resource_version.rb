# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Identifies the latest version of a resource and returns a Hash containing the
    # version information. Returns nil if a latest version couldn't be found.
    sig {
      params(
        resource:       Resource,
        formula_latest: String,
        json:           T::Boolean,
        full_name:      T::Boolean,
        debug:          T::Boolean,
        quiet:          T::Boolean,
        verbose:        T::Boolean,
      ).returns(T::Hash[Symbol, T.untyped])
    }
    def self.resource_version(
      resource,
      formula_latest,
      json: false,
      full_name: false,
      debug: false,
      quiet: false,
      verbose: false
    )
      livecheck_defined = resource.livecheck_defined?

      if debug
        puts "\n\n"
        puts "Resource:         #{resource.name}"
        defined_label = livecheck_defined ? "Yes" : "No"
        puts "livecheck block?: #{defined_label}"
      end

      resource_version_info = {}

      error = find_versions(resource, formula_latest:, full_name:, json:, quiet:, debug:,
                            verbose:) do |matches, meta, _|
        res_current = current_version(resource)
        return status_hash(resource, "error", [NO_CURRENT_VERSION_MSG], verbose:) if res_current.nil?

        res_latest = latest_match(resource, matches)

        return status_hash(resource, "error", [NO_VERSIONS_MSG], verbose:) if res_latest.blank?

        resource_version_info = {
          resource: resource.name,
          version:  {
            current:             res_current.to_s,
            latest:              res_latest.to_s,
            outdated:            res_current < res_latest,
            newer_than_upstream: res_current > res_latest,
          },
          meta:     { livecheck_defined: },
        }
        resource_version_info[:meta].merge!(meta)
      end
      error || resource_version_info
    end
  end
end
