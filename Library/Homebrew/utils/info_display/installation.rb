# typed: strict
# frozen_string_literal: true

module Utils
  module InfoDisplay
    sig { params(tab: T.any(Tab, Cask::Tab)).returns(String) }
    def self.installation_status(tab)
      tab.installed_on_request ? "Installed (on request)" : "Installed (as dependency)"
    end

    sig { params(tab: T.any(Tab, Cask::Tab)).returns(String) }
    def self.installation_reason(tab)
      return "-" unless tab.installed_on_request_present?

      tab.installed_on_request ? "on request" : "dependency"
    end

    sig { params(version: String, tab: T.any(Tab, Cask::Tab)).returns(String) }
    def self.installation_summary(version, tab)
      reason = installation_reason(tab)

      reason_note = " (#{reason})" if reason != "-"
      "Installed: #{version}#{reason_note}"
    end

    sig {
      params(
        rows:         T::Array[InstalledVersion],
        title:        String,
        show_details: T::Boolean,
      ).returns(T.nilable(String))
    }
    def self.installed_versions_section(rows, title:, show_details:)
      return if rows.empty?

      name_width = rows.map { Tty.strip_ansi(it.name).length }.max || 0
      version_width = rows.map { it.version.length }.max || 0
      size_width = rows.map { it.size.length }.max || 0
      lines = rows.flat_map do |row|
        padded_name = row.name + (" " * (name_width - Tty.strip_ansi(row.name).length))
        padded_size = if row.linked
          " #{row.size.ljust(size_width)}"
        elsif row.size.empty?
          ""
        else
          " #{row.size}"
        end
        line = "#{padded_name} #{row.version.ljust(version_width)}#{padded_size}"
        line += " [Linked]" if row.linked
        row_lines = [line]
        row_lines << "  #{row.warning}" if row.warning
        row_lines.concat(row.details.map { |detail| "  #{detail}" }) if show_details
        row_lines
      end
      section(title, lines)
    end

    sig { params(time: T.any(Integer, Time)).returns(String) }
    def self.formatted_time(time)
      time = Time.at(time) if time.is_a?(Integer)

      time.strftime("%Y-%m-%d at %H:%M:%S")
    end

    sig { params(pin_path: Pathname).returns(T.nilable(Time)) }
    def self.pin_path_mtime(pin_path)
      pin_path.lstat.mtime if pin_path.symlink? || pin_path.exist?
    rescue Errno::ENOENT
      nil
    end

    sig { params(formula: Formula).returns(T::Boolean) }
    def self.formula_installs_from_source?(formula)
      return false if formula.disabled? || formula.incompatible? || !formula.valid_platform?

      stable = formula.stable
      return true if stable.blank? && formula.head.present?
      return false if stable.blank?

      !stable.bottled? || !formula.pour_bottle?
    end

    private_class_method :installed_versions_section, :formatted_time, :pin_path_mtime
  end
end
