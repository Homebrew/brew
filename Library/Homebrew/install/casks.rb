# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    # Leave the cask downloads queued so the caller fetches them alongside
    # any formula bottles under one heading instead of draining them first.
    sig {
      params(
        cask_installers: T::Array[Cask::Installer],
        failed_casks:    T::Array[Cask::Cask],
      ).returns(T::Array[Cask::Installer])
    }
    def self.enqueue_cask_installers(cask_installers, failed_casks: [])
      cask_installers.select do |cask_installer|
        cask_installer.enqueue_downloads
        true
      rescue => e
        # A dependant cask keeps this installer, so stop it before it reports or installs this cask.
        cask_installer.download_failed!
        failed_casks << cask_installer.cask if e.is_a?(Cask::CaskError)
        ofail(e.message.start_with?("#{cask_installer.cask}: ") ? e : "#{cask_installer.cask}: #{e}")
        false
      end
    end

    # Cask dependencies are resolved from the downloaded container, so they
    # can only be queued once the cask downloads above have been fetched.
    sig { params(cask_installers: T::Array[Cask::Installer], download_queue: Homebrew::DownloadQueue).void }
    def self.fetch_cask_dependencies(cask_installers, download_queue:)
      return if cask_installers.empty?

      mark_failed_cask_downloads(cask_installers, download_queue:)
      cask_installers.each do |cask_installer|
        cask_installer.enqueue_dependency_downloads
      rescue => e
        ofail "#{cask_installer.cask}: #{e}"
      end
      download_queue.fetch(heading: "Fetching dependency downloads")
      mark_failed_cask_downloads(cask_installers, download_queue:)
    end

    sig { params(cask_installers: T::Array[Cask::Installer], download_queue: Homebrew::DownloadQueue).void }
    def self.mark_failed_cask_downloads(cask_installers, download_queue:)
      failed_downloads = download_queue.failed_downloads
      return if failed_downloads.empty?

      cask_installers.each do |cask_installer|
        next if cask_installer.download_failed?

        if failed_downloads.include?(cask_installer.downloader)
          cask_installer.download_failed!
        else
          mark_failed_cask_downloads(cask_installer.dependency_cask_installers, download_queue:)
        end
      end
    end

    sig {
      params(
        casks:          T::Array[Cask::Cask],
        action:         String,
        prompt:         T::Boolean,
        skip_cask_deps: T::Boolean,
      ).void
    }
    def self.ask_casks(casks, action: "installation", prompt: true, skip_cask_deps: false)
      return if casks.empty?

      cask_names = casks.map(&:full_name)
      dependency_names = print_dry_run_casks(casks, action: dry_run_action(action), skip_cask_deps:,
                                                  only_if_prompt_needed: prompt)

      ask_input(action:) if prompt && ask_prompt_needed?(
        planned_names:   cask_names + dependency_names,
        requested_names: cask_names,
      )
    end

    sig {
      params(
        casks:                 T::Array[Cask::Cask],
        action:                String,
        skip_cask_deps:        T::Boolean,
        include_installed:     T::Boolean,
        only_if_prompt_needed: T::Boolean,
      ).returns(T::Array[String])
    }
    def self.print_dry_run_casks(casks, action: "install", skip_cask_deps: false, include_installed: true,
                                 only_if_prompt_needed: false)
      dependencies = casks.to_h do |cask|
        dep_names = T.let([], T::Array[String])
        unless skip_cask_deps
          dep_names.concat(
            ::Utils::TopologicalHash.graph_package_dependencies([cask]).tsort.grep(Cask::Cask).filter_map do |dep|
              next if dep.full_name == cask.full_name || dep.installed?

              dep.full_name
            end,
          )
        end
        dep_names.concat(
          CaskDependent.new(cask)
                       .runtime_dependencies(read_from_tab: false, undeclared: false)
                       .reject(&:installed?)
                       .map(&:name),
        )
        dep_names.uniq!
        [cask, dep_names]
      end
      cask_names = casks.map(&:full_name)
      return [] if only_if_prompt_needed && !ask_prompt_needed?(
        planned_names:   cask_names + dependencies.values.flatten,
        requested_names: cask_names,
      )

      print_cask_installations(casks, action, include_installed:)

      dependencies.flat_map do |cask, dep_names|
        next [] if dep_names.blank?

        dependency_count = ::Utils.pluralize("dependency", dep_names.count, include_count: true)
        ohai "Would install #{dependency_count} for #{cask.full_name}:"
        puts dep_names.join(" ")
        dep_names
      end
    end

    sig { params(casks: T::Array[Cask::Cask], action: String, include_installed: T::Boolean).void }
    private_class_method def self.print_cask_installations(casks, action, include_installed:)
      if (casks_to_print = (include_installed ? casks : casks.reject(&:installed?)).presence)
        cask_count = ::Utils.pluralize("cask", casks_to_print.count, include_count: true)
        ohai "Would #{action} #{cask_count}:"
        puts casks_to_print.map(&:full_name).join(" ")
      end
    end
  end
end
