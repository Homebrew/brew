# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

class Parser::AST::Node < ::AST::Node
  sig { returns(::Parser::Source::Map) }
  def loc; end

  sig { returns(::Parser::Source::Map) }
  def location; end
end

class Parser::Source::Buffer
  sig { params(lineno: Integer).returns(::Parser::Source::Range) }
  def line_range(lineno); end

  sig { returns(String) }
  def name; end

  sig { returns(String) }
  def source; end

  sig { returns(T::Array[String]) }
  def source_lines; end

  sig { returns(::Parser::Source::Range) }
  def source_range; end
end

class Parser::Source::Comment
  sig {
    params(
      ast:      T.nilable(::Parser::AST::Node),
      comments: T::Array[::Parser::Source::Comment],
    ).returns(T::Hash[::Parser::Source::Map, T::Array[::Parser::Source::Comment]])
  }
  def self.associate_locations(ast, comments); end

  sig { returns(::Parser::Source::Map) }
  def loc; end

  sig { returns(::Parser::Source::Map) }
  def location; end

  sig { returns(String) }
  def text; end

  sig { returns(Symbol) }
  def type; end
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

class Parser::Source::Map::Collection < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def begin; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def end; end
end

class Parser::Source::Map::Condition < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def begin; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def else; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def end; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def keyword; end
end

class Parser::Source::Map::Constant < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def double_colon; end

  sig { returns(::Parser::Source::Range) }
  def name; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end
end

class Parser::Source::Map::Definition < ::Parser::Source::Map
  sig { returns(::Parser::Source::Range) }
  def end; end

  sig { returns(::Parser::Source::Range) }
  def keyword; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def name; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end
end

class Parser::Source::Map::Heredoc < ::Parser::Source::Map
  sig { returns(::Parser::Source::Range) }
  def heredoc_body; end

  sig { returns(::Parser::Source::Range) }
  def heredoc_end; end
end

class Parser::Source::Map::Keyword < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def begin; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def end; end

  sig { returns(::Parser::Source::Range) }
  def keyword; end
end

class Parser::Source::Map::MethodDefinition < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def assignment; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def end; end

  sig { returns(::Parser::Source::Range) }
  def keyword; end

  sig { returns(::Parser::Source::Range) }
  def name; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end
end

class Parser::Source::Map::Operator < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end
end

class Parser::Source::Map::Send < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def begin; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def dot; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def end; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def selector; end
end

class Parser::Source::Map::Ternary < ::Parser::Source::Map
  sig { returns(::Parser::Source::Range) }
  def colon; end

  sig { returns(::Parser::Source::Range) }
  def question; end
end

class Parser::Source::Map::Variable < ::Parser::Source::Map
  sig { returns(T.nilable(::Parser::Source::Range)) }
  def name; end

  sig { returns(T.nilable(::Parser::Source::Range)) }
  def operator; end
end

class Parser::Source::Range
  sig { params(begin_pos: Integer, end_pos: Integer).returns(::Parser::Source::Range) }
  def adjust(begin_pos: 0, end_pos: 0); end

  sig { returns(::Parser::Source::Range) }
  def begin; end

  sig { returns(Integer) }
  def begin_pos; end

  sig { returns(Integer) }
  def column; end

  sig { params(other: ::Parser::Source::Range).returns(T::Boolean) }
  def contains?(other); end

  sig { returns(::Parser::Source::Range) }
  def end; end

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

  sig { returns(String) }
  def source_line; end

  sig { params(begin_pos: Integer, end_pos: Integer).returns(::Parser::Source::Range) }
  def with(begin_pos: self.begin_pos, end_pos: self.end_pos); end
end

class Parser::Source::TreeRewriter
  sig { returns(T::Array[[::Parser::Source::Range, String]]) }
  def as_replacements; end

  sig { returns(String) }
  def process; end
end
