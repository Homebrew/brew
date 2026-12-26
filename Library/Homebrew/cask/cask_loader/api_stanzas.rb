# typed: strict
# frozen_string_literal: true

module Cask
  module CaskLoader
    class FromAPILoader
      sig { params(dsl: DSL, data: Homebrew::API::CaskStruct).void }
      def apply_install_stanzas(dsl, data)
        dsl.auto_updates data.auto_updates if data.auto_updates?
        dsl.conflicts_with(**data.conflicts_with_args) if data.conflicts?

        data.renames.each do |from, to|
          dsl.rename from, to
        end

        if data.depends_on?
          args = data.depends_on_args
          begin
            dsl.depends_on(**args)
          rescue MacOSVersion::Error => e
            odebug "Ignored invalid macOS version dependency in cask '#{token}': #{args.inspect} (#{e.message})"
            nil
          end
        end

        if data.container?
          dsl.container(nested: data.container_args[:nested],
                        type:   data.container_args[:type])
        end

        data.artifacts(appdir: dsl.appdir).each do |key, args, kwargs, block|
          unless DSL::ARTIFACT_DSL_METHODS.include?(key)
            odebug "Ignoring unsupported artifact stanza '#{key}' in cask '#{token}'"
            next
          end

          dsl.public_send(key, *args, **kwargs, &block)
        end

        if (caveats_string = data.caveats(appdir: dsl.appdir).presence)
          dsl.caveats caveats_string
        end

        return unless data.caveats_rosetta

        dsl.caveats do
          T.bind(self, DSL::Caveats)
          requires_rosetta
        end
      end

      private

      sig {
        params(
          config:       T.nilable(Config),
          cask_struct:  Homebrew::API::CaskStruct,
          api_source:   T::Hash[String, T.untyped],
          tap_git_head: T.nilable(String),
          internal_api: T::Boolean,
        ).returns(Cask)
      }
      def load_from_struct(config:, cask_struct:, api_source:, tap_git_head:, internal_api: false)
        cask_options = {
          loaded_from_api:          true,
          loaded_from_internal_api: internal_api,
          loaded_from_metadata:     @from_installed_caskfile,
          api_source:,
          sourcefile_path:          @sourcefile_path,
          source:                   JSON.pretty_generate(api_source),
          config:,
          loader:                   self,
        }

        if @from_installed_caskfile && (installed_tap = CaskLoader.load_installed_tab(token).tap)
          cask_options[:tap] = installed_tap
        elsif (tap_string = cask_struct.tap_string)
          cask_options[:tap] = Tap.fetch(tap_string)
        end

        loader = self
        api_cask = Cask.new(token, **cask_options) do
          data = if cask_struct.language_variations.empty?
            cask_struct
          else
            cask_struct.localise(cask.config.languages)
          end
          version data.version
          sha256 data.sha256

          url(*data.url_args, **data.url_kwargs)
          data.names.each do |cask_name|
            name cask_name
          end
          desc data.desc if data.desc?
          homepage data.homepage if data.homepage?

          deprecate!(**data.deprecate_args) if data.deprecate?
          disable!(**data.disable_args) if data.disable?

          if (reason = data.no_autobump_message)
            set_no_autobump(because: reason, from_metadata: cask.loaded_from_metadata?)
          end

          loader.apply_install_stanzas(self, data)
        end
        api_cask.populate_from_api!(cask_struct, tap_git_head:)
        api_cask
      end
    end
  end
end
