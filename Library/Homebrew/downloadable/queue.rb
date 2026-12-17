# typed: strict
# frozen_string_literal: true

module Downloadable
  sig { overridable.returns(Symbol) }
  attr_accessor :phase

  sig { void }
  def downloading! = (@phase = :downloading)
  sig { void }
  def downloaded! = (@phase = :downloaded)
  sig { void }
  def verifying! = (@phase = :verifying)
  sig { void }
  def verified! = (@phase = :verified)
  sig { void }
  def extracting! = (@phase = :extracting)

  sig { returns(String) }
  def download_queue_name = download_name

  sig { abstract.returns(String) }
  def download_queue_type; end

  sig(:final) { returns(String) }
  def download_queue_message
    "#{download_queue_type} #{download_queue_name}"
  end

  sig { overridable.params(_download: Pathname, pour: T::Boolean).returns(T::Boolean) }
  def stage_from_download_queue?(_download, pour:)
    false
  end

  sig { overridable.returns(T.nilable(Pathname)) }
  def staged_path_from_download_queue; end

  sig { overridable.params(_download: Pathname, pour: T::Boolean).void }
  def stage_from_download_queue(_download, pour:); end
end
