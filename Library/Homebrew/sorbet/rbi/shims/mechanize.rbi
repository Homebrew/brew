# typed: strict

class CurlDownloadStrategy::ContentDispositionParser
  sig { params(content_disposition: String).returns(T.nilable(T::Hash[String, String])) }
  def parse(content_disposition); end
end
