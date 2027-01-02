# typed: strict
# frozen_string_literal: true

require "cli/parser"
require "erb"

module Homebrew
  # Helper functions for generating homebrew manual.
  module Manpages
    class Variables < T::Struct
      const :commands, String
      const :developer_commands, String
      const :environment_variables, String
      const :global_cask_options, String
      const :global_options, String
      const :project_leader, String
      const :lead_maintainers, String
      const :security_team, String
      const :maintainers, String
    end

    SOURCE_PATH = T.let((HOMEBREW_LIBRARY_PATH/"manpages").freeze, Pathname)
    TARGET_MAN_PATH = T.let((HOMEBREW_REPOSITORY/"manpages").freeze, Pathname)
    TARGET_DOC_PATH = T.let((HOMEBREW_REPOSITORY/"docs").freeze, Pathname)

    sig { params(quiet: T::Boolean).void }
    def self.regenerate_man_pages(quiet:)
      require "kramdown"
      require "manpages/parser/ronn"
      require "manpages/converter/kramdown"
      require "manpages/converter/roff"

      markup = build_man_page(quiet:)
      root, warnings = Parser::Ronn.parse(markup)
      $stderr.puts(warnings)

      roff, warnings = Converter::Kramdown.convert(root)
      $stderr.puts(warnings)
      File.write(TARGET_DOC_PATH/"Manpage.md", "---\n---\n#{roff}")

      roff, warnings = Converter::Roff.convert(root)
      $stderr.puts(warnings)
      File.write(TARGET_MAN_PATH/"brew.1", roff)
    end

    sig { params(quiet: T::Boolean).returns(String) }
    def self.build_man_page(quiet:)
      template = (SOURCE_PATH/"brew.1.md.erb").read
      readme = (HOMEBREW_REPOSITORY/"README.md").read
      variables = Variables.new(
        commands:              generate_cmd_manpages(Commands.internal_commands_paths),
        developer_commands:    generate_cmd_manpages(Commands.internal_developer_commands_paths),
        global_cask_options:   global_cask_options_manpage,
        global_options:        global_options_manpage,
        environment_variables: env_vars_manpage,
        project_leader:        readme_sentence(readme, /Homebrew's \[Project Leader.*\./),
        lead_maintainers:      readme_sentence(readme, /Homebrew's \[Lead Maintainers.*\./),
        security_team:         readme_sentence(readme, /Homebrew's \[Security Team.*\./),
        maintainers:           readme_sentence(readme, /Homebrew's other Maintainers .*\./),
      )

      ERB.new(template, trim_mode: ">").result(variables.instance_eval { binding })
    end

    sig { params(readme: String, pattern: Regexp).returns(String) }
    private_class_method def self.readme_sentence(readme, pattern)
      sentence = readme[pattern]
      raise "README.md does not match #{pattern.inspect}" unless sentence

      sentence.gsub(/\[([^\]]+)\]\([^)]+\)/, '\1')
    end

    sig { returns(String) }
    def self.global_cask_options_manpage
      lines = ["These options are applicable to the `install`, `reinstall` and `upgrade` " \
               "subcommands with the `--cask` switch.\n"]
      lines += Homebrew::CLI::Parser.global_cask_options.map do |_, long, kwargs|
        generate_option_doc(nil, long.chomp("="), kwargs.fetch(:description))
      end
      lines.join("\n")
    end

    sig { returns(String) }
    def self.global_options_manpage
      lines = ["These options are applicable across multiple subcommands.\n"]
      lines += Homebrew::CLI::Parser.global_options.map do |short, long, desc|
        generate_option_doc(short, long, desc)
      end
      lines.join("\n")
    end

    sig { returns(String) }
    def self.env_vars_manpage
      lines = Homebrew::EnvConfig::ENVS.filter_map do |env, hash|
        next if Homebrew::EnvConfig.hidden?(hash)

        entry = "`#{env}`\n\n: #{hash[:description]}\n"
        default = Homebrew::EnvConfig.default_description(env)
        entry += "\n\n    *Default:* #{default}\n" if default

        entry
      end
      lines.join("\n")
    end

    sig { params(opt: T.nilable(String)).returns(T.nilable(String)) }
    def self.format_opt(opt)
      "`#{opt}`" unless opt.nil?
    end

    sig {
      params(
        short: T.nilable(String),
        long:  T.nilable(String),
        desc:  String,
      ).returns(String)
    }
    def self.generate_option_doc(short, long, desc)
      comma = if short && long
        ", "
      else
        ""
      end
      <<~EOS
        #{format_opt(short)}#{comma}#{format_opt(long)}

        : #{desc}

      EOS
    end

    sig { params(usage_banner: String).returns(String) }
    def self.format_usage_banner(usage_banner)
      format_usage_text(usage_banner).sub(/^(?:#: *\* )?/, "### ")
    end

    sig { params(usage_banner: String).returns(String) }
    def self.format_usage_text(usage_banner)
      usage_banner.gsub(/(?<!`)\[([^\[\]]*)\](?!`)/, "\\[\\1\\]") # escape [] character (except those in code spans)
    end
    private_class_method :format_usage_text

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
