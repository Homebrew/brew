# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class Influx
      sig { params(dimension: T.nilable(String)).returns(T.nilable(String)) }
      def format_os_version_dimension(dimension)
        return if dimension.blank?

        require "macos_version"
        require "utils/analytics"

        wsl = dimension.end_with?(Utils::Analytics::WSL_SUFFIX)
        dimension = dimension.delete_suffix(Utils::Analytics::WSL_SUFFIX)
        dimension = dimension.gsub(/^Intel ?/, "")
                             .gsub(/^macOS ?/, "")
                             .gsub(/ \(.+\)$/, "")

        begin
          macos_version = ::MacOSVersion.new(dimension)
          release_version = macos_version.release_version
          os_name = if macos_version < "10.12"
            "OS X"
          else
            "macOS"
          end
          if (release_name = macos_version.release_name)
            return "#{os_name} #{release_name} (#{release_version})"
          end

          return "#{os_name} #{release_version}"
        rescue MacOSVersion::Error
          nil
        end

        formatted_dimension = case dimension
        when /Ubuntu(-Server)? (14|16|18|20|22|24)\.04/ then "Ubuntu #{Regexp.last_match(2)}.04 LTS"
        when /Ubuntu(-Server)? (\d+\.\d+).\d ?(LTS)?/
          "Ubuntu #{Regexp.last_match(2)} #{Regexp.last_match(3)}".strip
        when %r{Debian GNU/Linux (\d+)} then "Debian #{Regexp.last_match(1)}"
        when /CentOS (\w+) (\d+)/ then "CentOS #{Regexp.last_match(1)} #{Regexp.last_match(2)}"
        when /Fedora Linux (\d+)[.\d]*/ then "Fedora Linux #{Regexp.last_match(1)}"
        when /KDE neon .*?([\d.]+)/ then "KDE neon #{Regexp.last_match(1)}"
        when /Amazon Linux (\d+)\.[.\d]*/ then "Amazon Linux #{Regexp.last_match(1)}"
        when /^Armbian\S*(?: OS)? (\d+)\.0?(\d+)\S*(?: (\w+))?/
          release_name = Regexp.last_match(3)&.downcase
          "Armbian #{Regexp.last_match(1)}.#{Regexp.last_match(2)} #{release_name}".strip
        when /Fedora Linux Rawhide[.\dn]*/ then "Fedora Linux Rawhide"
        when /Red Hat Enterprise Linux CoreOS (\d+\.\d+)[-.\d]*/
          "Red Hat Enterprise Linux CoreOS #{Regexp.last_match(1)}"
        when /([A-Za-z ]+)\s+(\d+)\.\d{8}[.\d]*/ then "#{Regexp.last_match(1)} #{Regexp.last_match(2)}"
        else dimension
        end

        Utils::Analytics.with_wsl_suffix_if_needed(formatted_dimension, wsl:)
      end
    end
  end
end
