# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    sig {
      params(
        category: String, days: String, results: T::Hash[String, Integer], os_version: T::Boolean,
        cask_install: T::Boolean, name_header: T.nilable(String)
      ).void
    }
    def self.table_output(category, days, results, os_version: false, cask_install: false, name_header: nil)
      oh1 "#{category} (#{days} days)"
      total_count = results.values.sum
      formatted_total_count = format_count(total_count)
      formatted_total_percent = format_percent(100)

      index_header = "Index"
      count_header = "Count"
      percent_header = "Percent"
      name_with_options_header = if name_header
        name_header
      elsif os_version
        "macOS Version"
      elsif cask_install
        "Token"
      else
        "Name (with options)"
      end

      total_index_footer = "Total"
      max_index_width = results.length.to_s.length
      index_width = [
        index_header.length,
        total_index_footer.length,
        max_index_width,
      ].max
      count_width = [
        count_header.length,
        formatted_total_count.length,
      ].max
      percent_width = [
        percent_header.length,
        formatted_total_percent.length,
      ].max
      name_with_options_width = Tty.width -
                                index_width -
                                count_width -
                                percent_width -
                                10 # spacing and lines

      formatted_index_header =
        format "%#{index_width}s", index_header
      formatted_name_with_options_header =
        format "%-#{name_with_options_width}s",
               name_with_options_header[0..(name_with_options_width-1)]
      formatted_count_header =
        format "%#{count_width}s", count_header
      formatted_percent_header =
        format "%#{percent_width}s", percent_header
      puts "#{formatted_index_header} | #{formatted_name_with_options_header} | " \
           "#{formatted_count_header} |  #{formatted_percent_header}"

      index_rule = "-"*index_width
      name_rule = "-"*name_with_options_width
      count_rule = "-"*count_width
      percent_rule = "-"*percent_width
      columns_line = "#{index_rule}:|-#{name_rule}-|-#{count_rule}:|-#{percent_rule}:"
      puts columns_line

      index = 0
      results.each do |name_with_options, count|
        index += 1
        formatted_index = format "%0#{max_index_width}d", index
        formatted_index = format "%-#{index_width}s", formatted_index
        formatted_name_with_options =
          format "%-#{name_with_options_width}s",
                 name_with_options[0..(name_with_options_width-1)]
        formatted_count = format "%#{count_width}s", format_count(count)
        formatted_percent = if total_count.zero?
          format "%#{percent_width}s", format_percent(0)
        else
          format "%#{percent_width}s",
                 format_percent((count.to_i * 100) / total_count.to_f)
        end
        puts "#{formatted_index} | #{formatted_name_with_options} | " \
             "#{formatted_count} | #{formatted_percent}%"
        next if index > 10
      end
      return if results.length <= 1

      formatted_total_footer =
        format "%-#{index_width}s", total_index_footer
      formatted_blank_footer =
        format "%-#{name_with_options_width}s", ""
      formatted_total_count_footer =
        format "%#{count_width}s", formatted_total_count
      formatted_total_percent_footer =
        format "%#{percent_width}s", formatted_total_percent
      puts "#{formatted_total_footer} | #{formatted_blank_footer} | " \
           "#{formatted_total_count_footer} | #{formatted_total_percent_footer}%"
    end

    sig { params(count: Integer).returns(String) }
    def self.format_count(count)
      count.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
    end

    sig { params(percent: T.any(Integer, Float)).returns(String) }
    def self.format_percent(percent)
      format("%<percent>.2f", percent:)
    end
  end
end
