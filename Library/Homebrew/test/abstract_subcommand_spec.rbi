# typed: strict

class SubcommandTestCmd < Homebrew::AbstractCommand; end

class TestSubcommand < Homebrew::AbstractSubcommand
  Context = type_member { { fixed: NilClass } }
  Targets = type_member { { fixed: NilClass } }
end

class OtherSubcommandTestCmd < Homebrew::AbstractCommand; end
