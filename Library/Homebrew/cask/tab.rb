# typed: strict
# frozen_string_literal: true

require "tab"
require "utils/topological_hash"

module Cask
  class Tab < ::AbstractTab
    Cache = type_template { { fixed: T::Hash[Pathname, T.untyped] } }

    sig { returns(T.nilable(T::Boolean)) }
    attr_accessor :uninstall_flight_blocks

    sig { returns(T.nilable(T::Array[T.untyped])) }
    attr_accessor :uninstall_artifacts

    # Formulae needed to unpack the cask. Older receipts lack this information.
    sig { returns(T.nilable(T::Array[String])) }
    attr_accessor :unpack_dependencies

    sig {
      params(
        uninstall_flight_blocks:  T.nilable(T::Boolean),
        uninstall_artifacts:      T.nilable(T::Array[T.untyped]),
        unpack_dependencies:      T.nilable(T::Array[String]),
        homebrew_version:         T.nilable(String),
        tabfile:                  T.nilable(T.any(Pathname, String)),
        loaded_from_api:          T.nilable(T::Boolean),
        loaded_from_internal_api: T.nilable(T::Boolean),
        installed_on_request:     T.nilable(T::Boolean),
        time:                     T.nilable(Integer),
        arch:                     T.nilable(T.any(String, Symbol)),
        source:                   T.nilable(T::Hash[String, T.untyped]),
        built_on:                 T.nilable(T::Hash[String, T.untyped]),
        runtime_dependencies:     RuntimeDependencies,
        rest:                     T.anything,
      ).void
    }
    def initialize(uninstall_flight_blocks: nil, uninstall_artifacts: nil, unpack_dependencies: nil,
                   homebrew_version: nil, tabfile: nil,
                   loaded_from_api: nil, loaded_from_internal_api: nil, installed_on_request: nil, time: nil,
                   arch: nil, source: nil, built_on: nil, runtime_dependencies: nil, **rest)
      @uninstall_flight_blocks = uninstall_flight_blocks
      @uninstall_artifacts = uninstall_artifacts
      @unpack_dependencies = unpack_dependencies

      super(homebrew_version:, tabfile:, loaded_from_api:, loaded_from_internal_api:, installed_on_request:, time:,
            arch:, source:, built_on:, runtime_dependencies:, **rest)
    end

    # Instantiates a {Tab} for a new installation of a cask.
    sig { override.params(formula_or_cask: T.any(Formula, Cask)).returns(T.attached_class) }
    def self.create(formula_or_cask)
      cask = T.cast(formula_or_cask, Cask)
      tab = super

      tab.runtime_dependencies = Tab.runtime_deps_hash(cask)
      tab.update_caskfile(cask)
      # An adopted app keeps its own version, which can differ from the cask's.
      return tab if !cask.auto_updates_app? ||
                    cask.artifacts.any? { |artifact| artifact.is_a?(Artifact::App) && artifact.adopted? }

      begin
        # While the app still reports these, the recorded cask version is the installed one.
        tab.source = tab.source.merge({ "bundle_short_version" => cask.bundle_short_version,
                                        "bundle_version"       => cask.bundle_long_version }.compact)
      rescue ErrorDuringExecution
        nil
      end
      tab
    end

    # Update the recorded definition while preserving the installation history.
    sig { params(cask: Cask).void }
    def update_caskfile(cask)
      self.tabfile ||= cask.metadata_main_container_path/FILENAME
      self.uninstall_flight_blocks = cask.uninstall_flight_blocks?
      self.uninstall_artifacts = cask.artifacts_list(uninstall_only: true)
      # The app's versions recorded at installation don't describe a refreshed cask version.
      self.source = source.except("bundle_short_version", "bundle_version")
                          .merge("version" => cask.version.to_s, "path" => cask.sourcefile_path.to_s,
                                 "tap_git_head" => (cask.tap_git_head if source["tap"]))
    end

    # Returns a {Tab} for an already installed cask,
    # or a fake one if the cask is not installed.
    sig { params(cask: Cask).returns(T.attached_class) }
    def self.for_cask(cask)
      path = cask.metadata_main_container_path/FILENAME

      return from_file(path) if path.exist?

      tab = empty
      tab.source["path"] = cask.sourcefile_path.to_s
      tab.source["version"] = cask.version.to_s
      tab.uninstall_artifacts = cask.artifacts_list(uninstall_only: true)

      tab
    end

    sig { returns(T.attached_class) }
    def self.empty
      tab = super
      tab.uninstall_flight_blocks = false
      tab.uninstall_artifacts = []
      tab.source["version"] = nil

      tab
    end

    sig { params(cask: Cask).returns(T::Hash[Symbol, T::Array[T::Hash[String, T.untyped]]]) }
    def self.runtime_deps_hash(cask)
      cask_and_formula_dep_graph = ::Utils::TopologicalHash.graph_package_dependencies(cask)
      dependencies_by_type = cask_and_formula_dep_graph.values.flatten.uniq.partition do |dep|
        dep.is_a?(Cask)
      end
      cask_deps, formula_deps = T.cast(dependencies_by_type, [T::Array[Cask], T::Array[Formula]])

      runtime_deps = {}

      if cask_deps.any?
        runtime_deps[:cask] = cask_deps.map do |dep|
          {
            "full_name"         => dep.full_name,
            "version"           => dep.version.to_s,
            "declared_directly" => cask.depends_on.cask.include?(dep.full_name),
          }
        end
      end

      if formula_deps.any?
        runtime_deps[:formula] = formula_deps.map do |dep|
          formula_to_dep_hash(dep, cask.depends_on.formula)
        end
      end

      runtime_deps
    end

    sig { returns(T.nilable(String)) }
    def version
      source["version"]
    end

    sig { params(_args: T.untyped).returns(String) }
    def to_json(*_args)
      attributes = {
        "homebrew_version"         => homebrew_version,
        "loaded_from_api"          => loaded_from_api,
        "loaded_from_internal_api" => loaded_from_internal_api,
        "uninstall_flight_blocks"  => uninstall_flight_blocks,
        "installed_on_request"     => installed_on_request,
        "time"                     => time,
        "runtime_dependencies"     => runtime_dependencies,
        "unpack_dependencies"      => unpack_dependencies,
        "source"                   => source,
        "arch"                     => arch,
        "uninstall_artifacts"      => uninstall_artifacts,
        "built_on"                 => built_on,
      }

      JSON.pretty_generate(attributes)
    end

    sig { returns(String) }
    def to_s
      s = ["Installed"]
      if loaded_from_internal_api
        s << "using the internal formulae.brew.sh API"
      elsif loaded_from_api
        s << "using the formulae.brew.sh API"
      end
      if (t = time)
        s << Time.at(t).strftime("on %Y-%m-%d at %H:%M:%S")
      end
      s.join(" ")
    end
  end
end
