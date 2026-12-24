# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Flatpak
      sig { returns(T::Hash[String, String]) }
      def self.remote_urls
        remote_urls = @remote_urls
        return remote_urls if remote_urls

        @remote_urls = if (flatpak = package_manager_executable)
          output = command_output(flatpak, args: ["remote-list", "--system", "--columns=name,url"])
          urls = {}
          output.split("\n").each do |line|
            name, url = line.strip.split("\t")
            urls[name] = url if name && url
          end
          urls
        end
        return {} if @remote_urls.nil?

        @remote_urls
      end

      sig { returns(T::Array[Package]) }
      def self.packages_with_remotes
        packages_with_remotes = @packages_with_remotes
        return packages_with_remotes if packages_with_remotes

        @packages_with_remotes = if (flatpak = package_manager_executable)
          # List applications with their origin remote
          # Using --app to filter applications only
          # Using --columns=application,origin to get app IDs and their remotes
          output = command_output(flatpak, args: ["list", "--app", "--columns=application,origin"])

          packages = output.split("\n").filter_map do |line|
            name, remote = line.strip.split("\t")
            next if name.nil?

            remote ||= "flathub"
            { name:, remote:, remote_url: remote_urls[remote] }
          end
          packages.sort_by { |pkg| pkg[:name] }
        end
        return [] if @packages_with_remotes.nil?

        @packages_with_remotes
      end

      sig { override.returns(T::Array[String]) }
      def self.packages
        packages = @packages
        return packages if packages

        @packages = packages_with_remotes.map { |pkg| pkg[:name] }
      end

      sig { override.returns(T::Array[Package]) }
      def self.installed_packages
        installed_packages = @installed_packages
        return installed_packages if installed_packages

        @installed_packages = packages_with_remotes.dup
      end

      sig {
        override.params(name: String, with: T.nilable(T::Array[String]), source: T.nilable(String)).returns(T::Boolean)
      }
      def self.package_outdated?(name, with: nil, source: nil)
        command_output(package_manager_executable!,
                       args: ["remote-ls", "--app", "--updates", "--columns=application"])
          .lines(chomp: true)
          .include?(name)
      end

      sig { override.returns(String) }
      def self.dump
        packages_with_remotes.map { |package| dump_entry(package) }.join("\n")
      end

      sig {
        override.params(
          name:   String,
          with:   T.nilable(T::Array[String]),
          remote: T.nilable(String),
        ).returns(T::Boolean)
      }
      def self.package_installed?(name, with: nil, remote: nil)
        _ = with

        if remote
          installed_packages.any? { |pkg| pkg[:name] == name && pkg[:remote] == remote }
        else
          installed_packages.any? { |pkg| pkg[:name] == name }
        end
      end

      sig { params(entries: T::Array[Dsl::Entry]).returns(T::Array[String]) }
      def self.cleanup_items(entries)
        return [].freeze unless package_manager_installed?

        kept_flatpaks = entries.filter_map do |entry|
          entry.name if entry.type == type
        end

        return [].freeze if kept_flatpaks.empty?

        packages - kept_flatpaks
      end

      sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
      def self.uninstall_package!(name, executable: Pathname.new(""))
        Kernel.system(executable.to_s, "uninstall", "-y", "--system", name) == true
      end
    end
  end
end
