# typed: strict

class TapiocaArgsTestCmd < Homebrew::AbstractCommand
  class InstallSubcommand < Homebrew::AbstractSubcommand
    Context = type_member { { fixed: NilClass } }
    Targets = type_member { { fixed: NilClass } }
  end

  class RemoveSubcommand < Homebrew::AbstractSubcommand
    Context = type_member { { fixed: NilClass } }
    Targets = type_member { { fixed: NilClass } }
  end
end
