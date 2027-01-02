# typed: strict

module Cask
  class DSL
    sig {
      params(
        uri:        T.nilable(T.any(URI::Generic, String)),
        verified:   T.nilable(String),
        using:      T.nilable(T.any(T::Class[AbstractDownloadStrategy], Symbol)),
        tag:        T.nilable(String),
        branch:     T.nilable(String),
        revisions:  T.nilable(VCSDownloadStrategy::Revisions),
        revision:   T.nilable(String),
        trust_cert: T.nilable(T::Boolean),
        cookies:    T.nilable(CurlDownloadStrategy::Cookies),
        referer:    T.nilable(T.any(URI::Generic, String)),
        header:     T.nilable(T.any(String, T::Array[String])),
        user_agent: T.nilable(T.any(Symbol, String)),
        data:       T.nilable(T::Hash[String, String]),
        only_path:  T.nilable(String),
      ).returns(T.nilable(URL))
    }
    def url(uri = nil, verified: nil, using: nil, tag: nil, branch: nil, revisions: nil, revision: nil,
            trust_cert: nil, cookies: nil, referer: nil, header: nil, user_agent: nil, data: nil, only_path: nil)
    end
  end
end
