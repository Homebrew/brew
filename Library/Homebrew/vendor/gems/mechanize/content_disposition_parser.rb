# frozen_string_literal: true

# Adapted from mechanize 2.14.4, lib/mechanize/http/content_disposition_parser.rb
# (MIT, see LICENSE.txt). Only the RFC 2045 parameter scanner is needed.
require "strscan"

class CurlDownloadStrategy::ContentDispositionParser
  def parse(content_disposition)
    @scanner = StringScanner.new(content_disposition)

    # Some servers omit the disposition type.
    rfc_2045_token
    @scanner.pos = 0 if @scanner.peek(1) == "="
    spaces
    @scanner.scan(/;+/)
    spaces

    parameters = {}
    until @scanner.eos?
      param = rfc_2045_token
      return unless param && @scanner.scan(/=/)

      value = rfc_2045_value
      return unless value

      parameters[param.downcase] = value
      spaces
      break unless @scanner.scan(/;+/)

      spaces
    end
    parameters
  end

  private

  ##
  #   quoted-string = <"> *(qtext/quoted-pair) <">
  #   qtext         = <any CHAR excepting <">, "\" & CR,
  #                    and including linear-white-space
  #   quoted-pair   = "\" CHAR
  #
  # Parses an RFC 2045 quoted-string

  def rfc_2045_quoted_string
    return nil unless @scanner.scan(/"/)

    text = String.new

    while true do
      chunk = @scanner.scan(/[\000-\014\016-\041\043-\133\135-\177]+/) # not \r "

      if chunk then
        text << chunk

        if @scanner.peek(1) == '\\' then
          @scanner.get_byte
          return nil if @scanner.eos?
          text << @scanner.get_byte
        elsif @scanner.scan(/\r\n[\t ]+/) then
          text << " "
        end
      else
        if '\\"' == @scanner.peek(2) then
          @scanner.skip(/\\/)
          text << @scanner.get_byte
        elsif '"' == @scanner.peek(1) then
          @scanner.get_byte
          break
        else
          return nil
        end
      end
    end

    text
  end

  ##
  #   token := 1*<any (US-ASCII) CHAR except SPACE, CTLs, or tspecials>
  #
  # Parses an RFC 2045 token

  def rfc_2045_token
    @scanner.scan(/[^\000-\037\177()<>@,;:\\"\/\[\]?= ]+/)
  end

  ##
  #   value := token / quoted-string
  #
  # Parses an RFC 2045 value

  def rfc_2045_value
    if @scanner.peek(1) == '"' then
      rfc_2045_quoted_string
    else
      rfc_2045_token
    end
  end

  ##
  #   1*SP
  #
  # Parses spaces

  def spaces
    @scanner.scan(/ +/)
  end

end
