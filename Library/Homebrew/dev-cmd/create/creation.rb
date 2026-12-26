# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Create
      # Create a formula from a tarball URL.
      sig { override.void }
      def run
        if args.cask?
          url = args.named.fetch(0)
          set_name = args.set_name&.strip
          name = if set_name.blank?
            stem = Pathname.new(url).stem.rpartition("=").last
            print "Cask name [#{stem}]: "
            __gets || stem
          else
            set_name
          end
          token = Cask::Utils.token_from(name)
          Cask::TokenGenerator.warnings(token).each { |warning| opoo warning }

          cask_tap = Tap.fetch(args.tap || "homebrew/cask")
          raise TapUnavailableError, cask_tap.name unless cask_tap.installed?

          path = cask_tap.new_cask_path(token)
          path.dirname.mkpath unless path.dirname.exist?
          raise Cask::CaskAlreadyCreatedError, token if path.exist?

          set_version = args.set_version
          version = if set_version
            Version.new(set_version)
          else
            Version.detect(url.gsub(token, "").gsub(/x86(?:_64)?/, ""))
          end

          interpolated_url, sha256 = if version.null?
            [url, ""]
          else
            sha256 = if args.no_fetch?
              ""
            else
              strategy = DownloadStrategyDetector.detect(url)
              downloader = strategy.new(url, token, version.to_s, cache: Cask::Cache.path)
              downloader.fetch
              download = downloader.cached_location
              Downloadable.verification_cache.sha256(download)
            end

            [url.gsub(version.to_s, "\#{version}"), sha256]
          end

          app, appcast = find_app_in(download) if download
          installed_app = Pathname("/Applications")/(app&.basename || "#{name}.app")
          appcast ||= find_appcast_for(installed_app)
          livecheck_url = appcast ? appcast.url.inspect : "\"\""
          livecheck_strategy = appcast ? appcast.strategy.inspect : "\"\""
          zap_comment, zap = if (generated_zap = generate_zap_for(installed_app))
            ["Check that each path belongs to the app.", generated_zap.gsub("\n", "\n  ")]
          else
            ["Install and launch the app, then run `brew generate-zap #{token}`.", 'zap trash: ""']
          end

          path.atomic_write <<~RUBY
            # Documentation: https://docs.brew.sh/Cask-Cookbook
            # PLEASE REMOVE ALL GENERATED COMMENTS BEFORE SUBMITTING YOUR PULL REQUEST.
            cask "#{token}" do
              version "#{version}"
              sha256 "#{sha256}"

              url "#{interpolated_url}"
              name "#{name}"
              desc ""
              homepage ""

              # Documentation: https://docs.brew.sh/Brew-Livecheck
              livecheck do
                url #{livecheck_url}
                strategy #{livecheck_strategy}
              end

              depends_on macos: ""

              app "#{app}"

              # #{zap_comment}
              # Documentation: https://docs.brew.sh/Cask-Cookbook#zap-creation
              #{zap}
            end
          RUBY

          puts "Please run `brew audit --cask --new #{token}` before submitting, thanks."
        else
          modes = [:autotools, :cmake, :crystal, :go, :cabal, :meson, :node, :perl, :python, :ruby, :rust, :zig]
          mode = modes.find { |name| args.public_send(:"#{name}?") }

          formula_creator = FormulaCreator.new(
            url:     args.named.fetch(0),
            name:    args.set_name,
            version: args.set_version,
            tap:     args.tap,
            mode:,
            license: args.set_license,
            fetch:   !args.no_fetch?,
            head:    args.HEAD?,
          )

          # ask for confirmation if name wasn't passed explicitly
          if args.set_name.blank?
            unless formula_creator.name_error
              print "Formula name [#{formula_creator.name}]: "
              formula_creator.name = __gets || formula_creator.name
            end

            while (error = formula_creator.name_error)
              opoo error
              print "Formula name: "
              formula_creator.name = $stdin.gets&.chomp || odie("Supply a formula name with `--set-name`.")
            end
          end

          formula_creator.verify_tap_available!

          # Check for disallowed formula, or names that shadow aliases,
          # unless --force is specified.
          unless args.force?
            if (reason = MissingFormula.disallowed_reason(formula_creator.name))
              odie <<~EOS
                The formula '#{formula_creator.name}' is not allowed to be created.
                #{reason}
                To create it anyway, pass `--force`.
              EOS
            end

            Homebrew::API.with_no_api_env do
              if Formula.aliases.include?(formula_creator.name)
                realname = Formulary.canonical_name(formula_creator.name)
                odie <<~EOS
                  The formula '#{realname}' is already aliased to '#{formula_creator.name}'.
                  Please check that you are not creating a duplicate.
                  To force creation use `--force`.
                EOS
              end
            end
          end

          path = formula_creator.write_formula!

          formula = Homebrew::API.with_no_api_env do
            CoreTap.instance.clear_cache
            Formula[formula_creator.name]
          end

          if args.python?
            Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
            require "utils/pypi"
            PyPI.update_python_resources! formula, ignore_non_pypi_packages: true
          end

          puts <<~EOS
            Please audit and test formula before submitting:
              HOMEBREW_NO_INSTALL_FROM_API=1 brew audit --new #{formula_creator.name}
              HOMEBREW_NO_INSTALL_FROM_API=1 brew install --build-from-source --verbose --debug #{formula_creator.name}
              HOMEBREW_NO_INSTALL_FROM_API=1 brew test #{formula_creator.name}
          EOS
        end

        Utils::Editor.open path
      end
    end
  end
end
