# typed: strict
# frozen_string_literal: true

module Homebrew
  class UnversionedCaskChecker
    private

    sig { params(pkg_path: Pathname, dir: Pathname).returns(T.nilable(String)) }
    def guess_pkg_version(pkg_path, dir)
      packages =
        system_command!("installer", args: ["-plist", "-pkginfo", "-pkg", pkg_path])
        .plist
        .map { |package| package.fetch("Package") }

      with_expanded_pkg(pkg_path, dir, ignore_errors: true) do |extract_dir|
        top_level_info_plist_paths = top_level_info_plists(Pathname.glob(extract_dir/"**/Contents/Info.plist"))

        versions = top_level_info_plist_paths.filter_map { |path| BundleVersion.from_info_plist(path)&.nice_version }
        return versions.first if versions.uniq.one?

        package_info_path = extract_dir/"PackageInfo"
        if package_info_path.exist?
          if (version = BundleVersion.from_package_info(package_info_path))
            return version.nice_version
          end
        elsif packages.one?
          onoe "#{pkg_path.basename} does not contain a `PackageInfo` file."
        end

        distribution_path = extract_dir/"Distribution"
        if distribution_path.exist?
          require "rexml/document"

          xml = REXML::Document.new(distribution_path.read)
          product = xml.get_elements("//installer-gui-script//product").first
          product_version = product["version"] if product
          return product_version if product_version.present?
        end

        opoo "#{pkg_path.basename} contains multiple packages: #{packages}" if packages.count != 1

        $stderr.puts Pathname.glob(extract_dir/"**/*")
                             .map { |path|
                               regex = %r{\A(.*?\.(?:app|qlgenerator|saver|plugin|kext|bundle|osax))/.*\Z}
                               path.to_s.sub(regex, '\1')
                             }.uniq
      end
      nil
    end

    sig {
      params(pkg_path: Pathname, dir: Pathname, ignore_errors: T::Boolean,
             _block: T.proc.params(extract_dir: Pathname).void).void
    }
    def with_expanded_pkg(pkg_path, dir, ignore_errors: false, &_block)
      Dir.mktmpdir("cask-checker", HOMEBREW_TEMP) do |path|
        extract_dir = Pathname(path)
        FileUtils.rmdir extract_dir
        begin
          Sandbox.capture("pkgutil", args: ["--expand-full", pkg_path, extract_dir],
                                     read_paths: [dir], write_paths: [extract_dir])
        rescue ErrorDuringExecution => e
          raise unless ignore_errors

          onoe "Failed to extract #{pkg_path.basename}: #{e}"
          next
        end
        yield extract_dir
      ensure
        if extract_dir
          Cask::Utils.gain_permissions_remove(extract_dir)
          extract_dir.mkpath
        end
      end
    end
  end
end
