# typed: strict
# frozen_string_literal: true

require "utils/ruby"

require "abstract_command"
require "env_config"
require "cask/autoload"
require "cli/args"
require "cli/error"
require "commands"
require "extend/ENV/sensitive"
require "optparse"
require "utils/tty"
require "utils/formatter"
require "utils/output"

autoload :Formula, "formula"

module Homebrew
  module CLI
    class Parser
      include Utils::Output::Mixin

      ArgType = T.type_alias { T.nilable(T.any(Symbol, T::Array[String], T::Array[Symbol])) }
      HIDDEN_DESC_PLACEHOLDER = "@@HIDDEN@@"
      SYMBOL_TO_USAGE_MAPPING = T.let({
        service:       "<service>",
        text_or_regex: "<text>|`/`<regex>`/`",
        url:           "<URL>",
      }.freeze, T::Hash[Symbol, String])
      private_constant :ArgType, :HIDDEN_DESC_PLACEHOLDER, :SYMBOL_TO_USAGE_MAPPING

      class Subcommand < T::Struct
        const :name, String
        const :aliases, T::Array[String], default: []
        const :alias_options, T::Hash[String, String], default: {}
        prop :description, T.nilable(String), default: nil
        prop :usage_banner, T.nilable(String), default: nil
        const :default, T::Boolean, default: false
        prop :named_args_type, ArgType, default: nil
        prop :max_named_args, T.nilable(Integer), default: nil
        prop :min_named_args, T.nilable(Integer), default: nil
        prop :named_args_without_api, T::Boolean, default: false
        prop :hidden, T::Boolean, default: false
        const :replacement, T.nilable(T.any(String, Symbol)), default: nil
        const :odeprecated, T::Boolean, default: false
        const :odisabled, T::Boolean, default: false
      end

      sig { returns(Args) }
      attr_reader :args

      sig { returns(Args::OptionsType) }
      attr_reader :processed_options

      sig { returns(T::Boolean) }
      attr_reader :hide_from_man_page

      sig { returns(T::Array[Subcommand]) }
      attr_reader :subcommands

      sig { returns(T.nilable(Integer)) }
      attr_reader :min_named_args

      sig { params(cmd_path: Pathname).returns(T.nilable(CLI::Parser)) }
      def self.from_cmd_path(cmd_path)
        cmd_args_method_name = Commands.args_method_name(cmd_path)
        cmd_name = cmd_args_method_name.to_s.delete_suffix("_args").tr("_", "-")

        begin
          if ENV.clear_sensitive_environment! { Utils::Ruby.require?(cmd_path) }
            cmd = Homebrew::AbstractCommand.command(cmd_name)
            if cmd
              cmd.parser
            else
              # FIXME: remove once commands are all subclasses of `AbstractCommand`:
              Homebrew.send(cmd_args_method_name)
            end
          end
        rescue NoMethodError => e
          raise if e.name.to_sym != cmd_args_method_name

          nil
        end
      end

      sig { returns(T::Array[[Symbol, String, { description: String }]]) }
      def self.global_cask_options
        [
          [:flag, "--appdir=", {
            description: "Target location for Applications " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:appdir]}`).",
          }],
          [:flag, "--appimagedir=", {
            description: "Target location for AppImages " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:appimagedir]}`).",
          }],
          [:flag, "--keyboard-layoutdir=", {
            description: "Target location for Keyboard Layouts " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:keyboard_layoutdir]}`).",
          }],
          [:flag, "--colorpickerdir=", {
            description: "Target location for Color Pickers " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:colorpickerdir]}`).",
          }],
          [:flag, "--prefpanedir=", {
            description: "Target location for Preference Panes " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:prefpanedir]}`).",
          }],
          [:flag, "--qlplugindir=", {
            description: "Target location for Quick Look Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:qlplugindir]}`).",
          }],
          [:flag, "--mdimporterdir=", {
            description: "Target location for Spotlight Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:mdimporterdir]}`).",
          }],
          [:flag, "--dictionarydir=", {
            description: "Target location for Dictionaries " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:dictionarydir]}`).",
          }],
          [:flag, "--fontdir=", {
            description: "Target location for Fonts " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:fontdir]}`).",
          }],
          [:flag, "--servicedir=", {
            description: "Target location for Services " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:servicedir]}`).",
          }],
          [:flag, "--input-methoddir=", {
            description: "Target location for Input Methods " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:input_methoddir]}`).",
          }],
          [:flag, "--internet-plugindir=", {
            description: "Target location for Internet Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:internet_plugindir]}`).",
          }],
          [:flag, "--audio-unit-plugindir=", {
            description: "Target location for Audio Unit Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:audio_unit_plugindir]}`).",
          }],
          [:flag, "--vst-plugindir=", {
            description: "Target location for VST Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:vst_plugindir]}`).",
          }],
          [:flag, "--vst3-plugindir=", {
            description: "Target location for VST3 Plugins " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:vst3_plugindir]}`).",
          }],
          [:flag, "--screen-saverdir=", {
            description: "Target location for Screen Savers " \
                         "(default: `#{Cask::Config::DEFAULT_DIRS[:screen_saverdir]}`).",
          }],
          [:comma_array, "--language", {
            description: "Comma-separated list of language codes to prefer for cask installation. " \
                         "The first matching language is used, otherwise it reverts to the cask's " \
                         "default language. The default value is the language of your system.",
          }],
        ]
      end

      sig { returns(T::Array[[String, String, String]]) }
      def self.global_options
        [
          ["-d", "--debug",   "Display any debugging information."],
          ["-q", "--quiet",   "Make some output more quiet."],
          ["-v", "--verbose", "Make some output more verbose."],
          ["-h", "--help",    "Show this message."],
        ]
      end

      sig { params(option: String).returns(String) }
      def self.option_to_name(option)
        option.sub(/\A--?(?:\[no-\])?/, "").tr("-", "_").delete("=")
      end

      sig {
        params(cmd: T.class_of(Homebrew::AbstractCommand), block: T.nilable(T.proc.bind(Parser).void)).void
      }
      def initialize(cmd, &block)
        @parser = T.let(OptionParser.new, OptionParser)
        @parser.summary_indent = "  "
        # Disable default handling of `--version` switch.
        @parser.base.long.delete("version")
        # Disable default handling of `--help` switch.
        @parser.base.long.delete("help")

        args = (cmd.args_class || Args).new
        @args = T.let(args, Args)

        @command_name = T.let(cmd.command_name, String)
        @is_dev_cmd = T.let(cmd.dev_cmd?, T::Boolean)

        @constraints = T.let([], T::Array[[String, String, T.nilable(T::Array[String])]])
        @conflicts = T.let([], T::Array[T::Array[String]])
        @switch_sources = T.let({}, T::Hash[String, Symbol])
        @option_sources = T.let({}, T::Hash[String, Symbol])
        @option_subcommands = T.let({}, T::Hash[String, T::Array[String]])
        @option_types = T.let({}, T::Hash[String, Symbol])
        @processed_options = T.let([], Args::OptionsType)
        @processed_option_summaries = T.let([], T::Array[[T.untyped, T::Boolean]])
        @processed_options_by_subcommand = T.let({}, T::Hash[T.nilable(String), Args::OptionsType])
        @processed_option_summaries_by_subcommand =
          T.let({}, T::Hash[T.nilable(String), T::Array[[T.untyped, T::Boolean]]])
        @non_global_processed_options = T.let([], T::Array[[String, ArgType]])
        @named_args_type = T.let(nil, T.nilable(ArgType))
        @max_named_args = T.let(nil, T.nilable(Integer))
        @min_named_args = T.let(nil, T.nilable(Integer))
        @named_args_without_api = T.let(false, T::Boolean)
        @description = T.let(nil, T.nilable(String))
        @usage_banner = T.let(nil, T.nilable(String))
        @hide_from_man_page = T.let(false, T::Boolean)
        @formula_options = T.let(false, T::Boolean)
        @formula_options_bottles = T.let(false, T::Boolean)
        @cask_options = T.let(false, T::Boolean)
        @subcommands = T.let([], T::Array[Subcommand])
        @current_subcommands = T.let(nil, T.nilable(T::Array[String]))

        self.class.global_options.each do |short, long, desc|
          switch short, long, description: desc, env: option_to_name(long), method: :on_tail
        end

        instance_eval(&block) if block

        generate_banner
      end
    end

    require_relative "parser/options"
    require_relative "parser/usage"
    require_relative "parser/arguments"
    require_relative "parser/parsing"
    require_relative "parser/packages"
    require_relative "parser/subcommands"
    require_relative "parser/banner"
    require_relative "parser/validation"
    require_relative "parser/processing"
  end
end
