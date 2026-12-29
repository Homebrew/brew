# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bottle
      private

      sig { params(formula: Formula).void }
      def bottle_formula(formula)
        args = self.args
        local_bottle_path = formula.local_bottle_path if args.json?

        target = bottling_target(formula, local_bottle_path)
        return if target.nil?

        tap, bottle_tag, rebuild = target
        filename = ::Bottle::Filename.create(formula, bottle_tag, rebuild)
        bottle_path = local_bottle_path || (Pathname.pwd/filename.to_s)
        local_filename = bottle_path.basename.to_s

        tab = T.let(nil, T.nilable(Tab))

        tap_path = tap.path
        tap_git_revision = tap.git_head
        tap_git_remote = tap.remote

        relocatable = T.let(false, T::Boolean)
        skip_relocation = T.let(false, T::Boolean)

        cellar = HOMEBREW_CELLAR.to_s
        padded = HOMEBREW_PREFIX.to_s == bottle_tag.padded_prefix

        if local_bottle_path
          tab, tag_spec = local_bottle_details(formula, bottle_path, bottle_tag)
          relocatable = BottleSpecification::RELOCATABLE_CELLARS.include?(tag_spec.cellar)
          skip_relocation = tag_spec.cellar == BottleSpecification::ANY_SKIP_RELOCATION_CELLAR
          padded = tab.padded_prefix == true

          cellar = tag_spec.cellar.to_s unless relocatable
        else
          keg = Keg.new(formula.prefix)
        end

        ohai "Bottling #{local_filename}..."

        # Detailed blockers stay in CI JSON while the client-facing tab contains only compact file paths.
        binary_relocation_diagnostics = T.let([], T::Array[T::Hash[String, T.any(String, Integer)]])

        if keg
          tar_path = Pathname.pwd/local_filename.sub(/.gz$/, "")
          runtime_names = [formula.name] + formula.runtime_dependencies.map(&:name)
          keg.lock do
            result = bottle_keg(formula, keg, tap, bottle_path, tar_path, padded:, runtime_names:)
            tab = result.tab
            relocatable = result.relocatable
            skip_relocation = result.skip_relocation
            binary_relocation_diagnostics = result.binary_relocation_diagnostics
          end
        end

        bottle = BottleSpecification.new
        bottle.tap = tap
        root_url = args.root_url
        bottle.root_url(root_url) if root_url
        bottle_cellar = bottle_cellar(bottle_tag, cellar, relocatable:, skip_relocation:, padded:)
        bottle.rebuild rebuild
        sha256 = bottle_path.sha256
        bottle.sha256 cellar: bottle_cellar, bottle_tag.to_sym => sha256

        check_bottle_specification(formula.bottle_specification, bottle, bottle_path) if args.keep_old?

        output = bottle_output(bottle, args.root_url_using)

        puts "./#{local_filename}"
        puts output

        return unless args.json?

        bottle_tab = tab
        odie "Cannot generate bottle JSON without an installation receipt." if bottle_tab.nil?

        json = {
          formula.full_name => {
            "formula" => formula_metadata(formula, tap_path, tap_git_revision, tap_git_remote),
            "bottle"  => {
              "root_url" => bottle.root_url,
              "cellar"   => bottle_cellar.to_s,
              "rebuild"  => bottle.rebuild,
              # date is used for org.opencontainers.image.created which is an RFC 3339 date-time.
              # Time#iso8601 produces an XML Schema date-time that meets RFC 3339 ABNF.
              "date"     => Pathname(filename.to_s).mtime.utc.iso8601,
              "tags"     => {
                bottle_tag.to_s => {
                  "filename"                      => filename.url_encode,
                  "local_filename"                => filename.to_s,
                  "sha256"                        => sha256,
                  "tab"                           => bottle_tab.to_bottle_hash,
                  "binary_relocation_diagnostics" => binary_relocation_diagnostics,
                  "sbom"                          => SBOM.create(formula, bottle_tab).to_spdx_supplement,
                  **keg_file_metadata(keg),
                },
              },
            },
          },
        }

        write_bottle_json(filename.json, JSON.pretty_generate(json))
      end

      sig {
        params(formula: Formula, tap_path: Pathname, tap_git_revision: T.nilable(String),
               tap_git_remote: T.nilable(String))
          .returns(T::Hash[String, T.nilable(String)])
      }
      def formula_metadata(formula, tap_path, tap_git_revision, tap_git_remote)
        {
          "name"             => formula.name,
          "pkg_version"      => formula.pkg_version.to_s,
          "path"             => formula.tap_path.to_s.delete_prefix("#{HOMEBREW_REPOSITORY}/"),
          "tap_git_path"     => formula.tap_path.to_s.delete_prefix("#{tap_path}/"),
          "tap_git_revision" => tap_git_revision,
          "tap_git_remote"   => tap_git_remote,
          # Descriptions can contain emoji so remove any non-ASCII characters.
          "desc"             => formula.desc.to_s.encode(
            Encoding.find("ASCII"),
            invalid: :replace, undef: :replace, replace: "",
          ).strip,
          "license"          => SPDX.license_expression_to_string(formula.license),
          "homepage"         => formula.homepage,
        }
      end

      sig { params(keg: T.nilable(Keg)).returns(T::Hash[String, T.nilable(T.any(T::Array[String], Integer))]) }
      def keg_file_metadata(keg)
        if keg
          keg_prefix = "#{keg}/"
          path_exec_files = [keg/"bin", keg/"sbin"].select(&:exist?)
                                                   .flat_map(&:children)
                                                   .select(&:executable?)
                                                   .map { |path| path.to_s.delete_prefix(keg_prefix) }
          all_files = keg.find
                         .select(&:file?)
                         .map { |path| path.to_s.delete_prefix(keg_prefix) }
          installed_size = keg.disk_usage
        end

        {
          "path_exec_files" => path_exec_files,
          "all_files"       => all_files,
          "installed_size"  => installed_size,
        }
      end

      sig {
        params(formula: Formula, bottle_path: Pathname, bottle_tag: Utils::Bottles::Tag)
          .returns([Tab, Utils::Bottles::TagSpecification])
      }
      def local_bottle_details(formula, bottle_path, bottle_tag)
        tab_path = Utils::Bottles.receipt_path(bottle_path)
        raise "This bottle does not contain the file INSTALL_RECEIPT.json: #{bottle_path}" unless tab_path

        tab_json = Utils::Bottles.file_from_bottle(bottle_path, tab_path)
        tab = Tab.from_file_content(tab_json, tab_path)

        tag_spec = Formula[formula.name].bottle_specification
                                        .tag_specification_for(bottle_tag, no_older_versions: true)
        raise "No bottle specification for #{bottle_tag}" unless tag_spec

        [tab, tag_spec]
      end

      sig {
        params(formula: Formula, local_bottle_path: T.nilable(Pathname))
          .returns(T.nilable([Tap, Utils::Bottles::Tag, Integer]))
      }
      def bottling_target(formula, local_bottle_path)
        unless local_bottle_path
          unless formula.latest_version_installed?
            ofail "Formula not installed or up-to-date: #{formula.full_name}"
            return
          end
          unless Utils::Bottles.built_as? formula
            ofail "Formula was not installed with `--build-bottle`: #{formula.full_name}"
            return
          end
        end

        tap = formula.tap
        if tap.nil?
          unless args.force_core_tap?
            ofail "Formula not from core or any installed taps: #{formula.full_name}"
            return
          end

          tap = CoreTap.instance
        end
        raise TapUnavailableError, tap.name unless tap.installed?

        unless formula.stable
          ofail "Formula has no stable version: #{formula.full_name}"
          return
        end

        bottle_tag, rebuild = if local_bottle_path
          _, tag_string, rebuild_string = Utils::Bottles.extname_tag_rebuild(local_bottle_path.to_s)
          raise "Cannot determine the bottle tag from #{local_bottle_path}" if tag_string.nil?

          [Utils::Bottles::Tag.from_symbol(tag_string.to_sym), rebuild_string.to_i]
        else
          [Utils::Bottles.tag, nil]
        end

        [tap, bottle_tag, rebuild || bottle_rebuild(formula)]
      end
    end
  end
end
