# typed: strict
# frozen_string_literal: true

require "tempfile"

module Homebrew
  module Services
    module Cli
      # Transfer ownership of selected root service paths.
      sig { params(service: Services::FormulaWrapper).returns(T::Boolean) }
      def self.take_root_ownership?(service)
        return false unless System.root?
        return false if sudo_service_user

        root_paths = T.let([], T::Array[Pathname])

        if System.systemctl?
          group = "root"
        elsif System.launchctl?
          group = "admin"
          chown "root", group, service.dest
          require "plist"
          plist_data = service.dest.read
          plist = begin
            Plist.parse_xml(plist_data, marshal: false)
          rescue
            nil
          end
          return false unless plist

          program_location = plist["ProgramArguments"]&.first
          key = "first ProgramArguments value"
          if program_location.blank?
            program_location = plist["Program"]
            key = "Program"
          end

          if program_location.present?
            Dir.chdir("/") do
              if File.exist?(program_location)
                program_location_path = Pathname(program_location).realpath
                root_paths += [
                  program_location_path,
                  program_location_path.parent.realpath,
                ]
              else
                opoo <<~EOS
                  #{service.name}: the #{key} does not exist:
                    #{program_location}
                EOS
              end
            end
          end
        end

        if (formula = service.formula)
          root_paths += [
            formula.opt_prefix,
            formula.linked_keg,
            formula.bin,
            formula.sbin,
          ]
        end
        root_paths = root_paths.sort.uniq.select(&:exist?)

        opoo <<~EOS
          Taking root:#{group} ownership of some #{service.formula} paths:
            #{root_paths.join("\n  ")}
          This will require manual removal of these paths using `sudo rm` on
          brew upgrade/reinstall/uninstall.
          Root services will run Homebrew-installed software as root by default. Only use
          root services if you trust all users who can write to your Homebrew installation.
        EOS
        chown "root", group, root_paths
        chmod "+t", root_paths
        true
      end

      sig { params(service: Services::FormulaWrapper, file: T.nilable(Pathname)).void }
      def self.install_service_file(service, file)
        raise UsageError, "Formula `#{service.name}` is not installed." unless service.installed?

        if file.nil? && !service.source_service_file.exist?
          raise UsageError,
                "Formula `#{service.name}` has not implemented #plist, #service or provided a locatable service file."
        end

        contents = file&.read || service.service_contents
        temp = Tempfile.new(service.service_name)
        temp << if sudo_service_user && System.launchctl?
          # set the username in the new plist file
          ohai "Setting username in #{service.service_name} to: #{sudo_service_user}"
          require "plist"
          plist_data = Plist.parse_xml(contents, marshal: false)
          # Without the username a given service file would run as root.
          unless plist_data.is_a?(Hash)
            raise UsageError, "`--sudo-service-user` needs `--file` to be an XML property list."
          end

          plist_data["UserName"] = sudo_service_user
          plist_data.to_plist
        else
          contents
        end
        temp.flush

        remove_service_files(service)
        service.dest_dir.mkpath unless service.dest_dir.directory?
        temp_path = temp.path
        raise "Could not create a temporary service file for `#{service.name}`." if temp_path.nil?

        cp temp_path, service.dest

        # Clear tempfile.
        temp.close

        chmod 0644, service.dest
        if System.systemctl? && service.timed?
          service.timer_dest.atomic_write(service.timer_contents)
          chmod 0644, service.timer_dest
        end

        System::Systemctl.run("daemon-reload") if System.systemctl?
      end
    end
  end
end
