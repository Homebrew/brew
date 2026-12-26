# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class FetchCmd
      sig { params(ref: T.any(String, Pathname), os: Symbol, arch: Symbol).returns(T.nilable(Formula)) }
      def enqueue_formula(ref, os:, arch:)
        spec = args.HEAD? ? :head : :stable
        formula = if ref.is_a?(Pathname)
          Formulary.from_path(ref, spec)
        else
          Formulary.factory(ref, spec)
        end

        formula.print_tap_action verb: "Fetching"

        if args.test?
          formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?
          formula.enqueue_resources_and_patches(download_queue:, test: true)
        end

        if fetch_bottle?(
          formula,
          force_bottle:               args.force_bottle?,
          bottle_tag:                 args.bottle_tag&.to_sym,
          build_from_source_formulae: args.build_from_source_formulae,
          os:                         args.os&.to_sym,
          arch:                       args.arch&.to_sym,
        )
          begin
            formula.clear_cache if args.force?

            bottle_tag = Utils::Bottles::Tag.from_arg(args.bottle_tag&.to_sym, os:, arch:)

            bottle = formula.bottle_for_tag(bottle_tag)

            if bottle.nil?
              message = "The loaded metadata for #{formula.full_name} has no bottle for tag #{bottle_tag}."
              message += "\nAPI metadata covers only the host platform." if formula.loaded_from_internal_api?
              opoo message
              return
            end

            enqueue_bottle(bottle)
          rescue => e
            raise if Homebrew::EnvConfig.developer?

            onoe e.message
            opoo "Bottle fetch failed, fetching the source instead."
          else
            return
          end
        end

        formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?

        if (resource = formula.resource)
          download_queue.enqueue(resource)
        end

        formula.enqueue_resources_and_patches(download_queue:)
        formula
      end

      sig { params(cask: Cask::Cask).returns(T::Array[Cask::Download]) }
      def cask_downloads(cask)
        if args.all_platforms? && cask.loaded_from_api?
          opoo "Cask #{cask} was loaded from the API; cannot fetch all operating system and " \
               "architecture variants. Set `HOMEBREW_NO_INSTALL_FROM_API=1` to fetch them all."
        end

        # With `--all-platforms`, a cask without `on_system` blocks resolves
        # identically everywhere, so one combination covers the whole matrix.
        cask_combinations = args.os_arch_combinations

        if args.all_platforms? && !cask.on_system_blocks_exist?
          supports_all_platforms = cask_combinations.all? do |os, arch|
            tag = Utils::Bottles::Tag.from_arg(nil, os:, arch:)
            cask.platform_supported?(tag)
          end

          cask_combinations = cask_combinations.first(1) if supports_all_platforms
        end

        downloads = T.let([], T::Array[Cask::Download])
        enqueued_urls = Set.new

        cask_combinations.each do |os, arch|
          SimulateSystem.with(os:, arch:) do
            loaded_cask = begin
              cask.refresh_copy
            rescue Cask::CaskInvalidError, Cask::CaskUnreadableError
              raise unless cask.on_system_blocks_exist?
            end
            if loaded_cask.nil? || loaded_cask.depends_on.arch&.none? { |dep_arch| dep_arch[:type] == arch }
              opoo "Cask #{cask} is not supported on os #{os} and arch #{arch}"
              next
            end

            languages = loaded_cask.languages if args.all_platforms?
            (languages.presence || [nil]).each do |language|
              localized_cask = loaded_cask
              if language
                # Copy per language: `Cask::Download` reads `sha256`/`url`
                # lazily, so each download needs its own cask instance.
                localized_cask = loaded_cask.refresh_copy(
                  config: loaded_cask.config.merge(Cask::Config.new(explicit: { languages: [language] })),
                )
              end

              if localized_cask.url.nil? || localized_cask.sha256.nil?
                opoo "Cask #{cask} is not supported on os #{os} and arch #{arch}"
                next
              end

              next unless enqueued_urls.add?(localized_cask.url.to_s)

              downloads << Cask::Download.new(localized_cask, require_sha: Homebrew::EnvConfig.cask_opts_require_sha?)
            end
          end
        end

        downloads
      end

      private

      sig { params(bottle: Bottle).void }
      def enqueue_bottle(bottle)
        if (manifest_resource = bottle.github_packages_manifest_resource)
          download_queue.enqueue(manifest_resource)
        end
        download_queue.enqueue(bottle)
      end
    end
  end
end
