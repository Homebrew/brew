# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig { params(text: T.nilable(String)).returns(T.nilable(String)) }
      def description(text = nil)
        return @description if text.blank?

        @description = text.chomp
      end

      sig { params(text: String).void }
      def usage_banner(text)
        banner, description = text.chomp.split("\n\n", 2)

        if @current_subcommands.present?
          subcommand_description = description
          if subcommand_description.blank?
            usage_banner_lines = text.chomp.lines
            subcommand_description = usage_banner_lines.drop(1).join if usage_banner_lines.size > 1
          end

          @current_subcommands.each do |subcommand_name|
            subcommand = subcommand_for_name(subcommand_name)
            raise ArgumentError, "unknown subcommand: #{subcommand_name}" if subcommand.nil?

            subcommand.usage_banner = text.chomp
            next if subcommand.description.present? || subcommand_description.blank?

            subcommand.description = subcommand_description.lines.first&.chomp
          end
          return
        end

        @usage_banner = banner
        @description = description
      end

      sig { returns(T.nilable(String)) }
      def usage_banner_text = @parser.banner

      sig { returns(T.nilable(String)) }
      def root_usage_banner_text = @usage_banner

      sig { returns(ArgType) }
      def named_args_type
        return @named_args_type if @subcommands.empty?

        subcommand_names
      end

      sig { params(remaining_args: T.nilable(T::Array[String])).returns(String) }
      def generate_help_text(remaining_args: nil)
        usage = "Usage: brew"
        help_text = if remaining_args.nil? || @subcommands.empty?
          @parser.to_s
        elsif (subcommand = remaining_args.filter_map do |arg|
          subcommand_for_name(arg) unless arg.start_with?("-")
        end.first)
          usage = "Usage:"
          parts = T.let([], T::Array[String])
          parts << (subcommand.usage_banner || "`brew #{@command_name} #{subcommand.name}`")
          option_summaries = option_summaries_text(subcommand.name)
          parts << option_summaries if option_summaries.present?
          parts.join("\n\n")
        else
          parts = T.let([], T::Array[String])
          usage_banner = @usage_banner
          description = @description
          parts << usage_banner if usage_banner.present?
          parts << description if description.present?

          subcommand_lines = @subcommands.filter_map do |subcommand|
            next if subcommand.hidden

            subcommand_summary = if (usage_banner = subcommand.usage_banner)
              usage_banner.lines.drop(1).map(&:strip).find(&:present?)
            end
            subcommand_summary ||= subcommand.description
            if subcommand_summary.present?
              "  `#{subcommand.name}`: #{subcommand_summary}"
            else
              "  `#{subcommand.name}`"
            end
          end
          parts << "Subcommands:\n#{subcommand_lines.join("\n")}"

          option_summaries = option_summaries_text(nil)
          parts << option_summaries if option_summaries.present?
          parts.join("\n\n")
        end

        Formatter.format_help_text(help_text, width: Formatter::COMMAND_DESC_WIDTH)
                 .gsub(/\n.*?@@HIDDEN@@.*?(?=\n)/, "")
                 .sub(/^/, "#{Tty.bold}#{usage}#{Tty.reset} ")
                 .gsub(/`(.*?)`/m, "#{Tty.bold}\\1#{Tty.reset}")
                 .gsub(%r{<[^\s]+?://[^\s]+?>}) { |url| Formatter.url(url) }
                 .gsub(/\*.*?\*|<.*?>/m) do |underlined|
                   underlined[1...-1].to_s.gsub(/^(\s*)(.*?)$/, "\\1#{Tty.underline}\\2#{Tty.reset}")
                 end
      end
    end
  end
end
