# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

class Parser::Source::Buffer
  sig { returns(String) }
  def name; end

  sig { returns(String) }
  def source; end

  sig { returns(::Parser::Source::Range) }
  def source_range; end
end

class Parser::Source::Comment
  sig { returns(::Parser::Source::Map) }
  def loc; end

  sig { returns(String) }
  def text; end
end

class Parser::Source::Map
  sig { returns(Integer) }
  def column; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def expression; end

  sig { returns(Integer) }
  def first_line; end

  sig { returns(Integer) }
  def last_column; end

  sig { returns(Integer) }
  def last_line; end

  sig { returns(Integer) }
  def line; end
end

class Parser::Source::Range
  sig { params(begin_pos: Integer, end_pos: Integer).returns(::Parser::Source::Range) }
  def adjust(begin_pos: 0, end_pos: 0); end

  sig { returns(Integer) }
  def begin_pos; end

  sig { returns(Integer) }
  def column; end

  sig { returns(Integer) }
  def end_pos; end

  sig { returns(Integer) }
  def first_line; end

  sig { params(other: ::Parser::Source::Range).returns(::Parser::Source::Range) }
  def join(other); end

  sig { returns(Integer) }
  def last_column; end

  sig { returns(Integer) }
  def last_line; end

  sig { returns(Integer) }
  def line; end

  sig { returns(String) }
  def source; end

  sig { returns(::Parser::Source::Buffer) }
  def source_buffer; end

  sig { params(begin_pos: Integer, end_pos: Integer).returns(::Parser::Source::Range) }
  def with(begin_pos: self.begin_pos, end_pos: self.end_pos); end
end
