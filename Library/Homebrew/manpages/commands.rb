# typed: strict
# frozen_string_literal: true

module Homebrew
  module Manpages
    sig { params(path: Pathname).returns(String) }
    def self.sort_key_for_path(path)
      # Options after regular commands (`~` comes after `z` in ASCII table).
      path.basename.to_s.sub(/\.(?:rb|sh)$/, "").sub(/^--/, "~~")
    end

    sig { params(cmd_paths: T::Array[Pathname]).returns(String) }
    def self.generate_cmd_manpages(cmd_paths)
      man_page_lines = []

      # preserve existing manpage order
      cmd_paths.sort_by { sort_key_for_path(it) }
               .each do |cmd_path|
        cmd_man_page_lines = if (cmd_parser = Homebrew::CLI::Parser.from_cmd_path(cmd_path))
          next if cmd_parser.hide_from_man_page

          cmd_parser_manpage_lines(cmd_parser).join
        else
          cmd_comment_manpage_lines(cmd_path)&.join("\n")
        end
        # Convert subcommands to definition lists
        cmd_man_page_lines&.gsub!(/(?<=\n\n)([\\?\[`].+):\n/, "\\1\n\n: ")

        man_page_lines << cmd_man_page_lines
      end

      man_page_lines.compact.join("\n")
    end

    sig { params(cmd_parser: CLI::Parser).returns(T::Array[String]) }
    def self.cmd_parser_manpage_lines(cmd_parser)
      lines = []
      if cmd_parser.subcommands.present?
        root_usage_banner_text = cmd_parser.root_usage_banner_text
        lines << "#{format_usage_banner(root_usage_banner_text)}\n\n" if root_usage_banner_text
        if (description = cmd_parser.description).present?
          lines << "#{description}\n\n"
        end

        root_options = cmd_parser.processed_options_for_root_command
        lines += option_manpage_lines(root_options)

        cmd_parser.subcommands.each do |subcommand|
          next if subcommand.hidden

          usage_banner = subcommand.usage_banner
          next if usage_banner.blank?

          lines << "#{format_usage_text(usage_banner)}\n\n"
          lines += option_manpage_lines(cmd_parser.processed_options_for_subcommand(subcommand.name) - root_options)
        end
      else
        usage_banner_text = cmd_parser.usage_banner_text
        lines << format_usage_banner(usage_banner_text) if usage_banner_text
        lines += option_manpage_lines(cmd_parser.processed_options)
      end
      lines
    end

    sig { params(options: CLI::Args::OptionsType).returns(T::Array[String]) }
    def self.option_manpage_lines(options)
      options.filter_map do |short, long, desc, hidden|
        next if hidden

        if long.present?
          next if Homebrew::CLI::Parser.global_options.include?([short, long, desc])
          next if Homebrew::CLI::Parser.global_cask_options.any? do |_, option, kwargs|
                    [long, "#{long}="].include?(option) && kwargs.fetch(:description) == desc
                  end
        end

        generate_option_doc(short, long, desc)
      end
    end
    private_class_method :option_manpage_lines

    sig { params(cmd_path: Pathname).returns(T.nilable(T::Array[String])) }
    def self.cmd_comment_manpage_lines(cmd_path)
      comment_lines = cmd_path.read.lines.grep(/^#:/)
      return if comment_lines.empty?

      first_comment_line = comment_lines.first
      return unless first_comment_line
      return if first_comment_line.include?("@hide_from_man_page")

      lines = [format_usage_banner(first_comment_line).chomp]
      all_but_first_comment_lines = comment_lines.slice(1..-1)
      return unless all_but_first_comment_lines
      return if all_but_first_comment_lines.empty?

      all_but_first_comment_lines.each do |line|
        line = line.slice(4..-2)
        unless line
          lines.last << "\n"
          next
        end

        # Omit the common global_options documented separately in the man page.
        next if line.match?(/--(debug|help|quiet|verbose) /)

        # Format one option or a comma-separated pair of short and long options.
        line.gsub!(/^ +(-+[a-z-]+), (-+[a-z-]+) +(.*)$/, "`\\1`, `\\2`\n\n: \\3\n")
        line.gsub!(/^ +(-+[a-z-]+) +(.*)$/, "`\\1`\n\n: \\2\n")

        lines << line
      end
      lines.last << "\n"
      lines
    end
  end
end
