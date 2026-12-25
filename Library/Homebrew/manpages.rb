# typed: strict
# frozen_string_literal: true

require "cli/parser"
require "erb"
require "manpages/commands"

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
      File.write(TARGET_DOC_PATH/"Manpage.md", roff)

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
  end
end
