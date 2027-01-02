# Contributing to Homebrew

First time contributing to Homebrew? Read our [Code of Conduct](https://github.com/Homebrew/.github/blob/HEAD/CODE_OF_CONDUCT.md#code-of-conduct) and review [How to Open a Homebrew Pull Request](https://docs.brew.sh/How-To-Open-a-Homebrew-Pull-Request).

### Discuss, ask questions about or disagree with changes in Homebrew

* [Homebrew/discussions](https://github.com/orgs/Homebrew/discussions) is the place for community discussions around Homebrew.
* Our issues and pull requests are for maintainers and contributors to discuss work to be done, not users or contributors asking questions about Homebrew usage or disagreeing with changes already made.

### Report a security vulnerability

Read [Homebrew's security policy](https://github.com/Homebrew/brew/security/policy) before submitting a report.
Report suspected vulnerabilities in `brew` only through [GitHub's private security advisory form](https://github.com/Homebrew/brew/security/advisories/new).
Do not open a public issue or submit your report anywhere else, even privately.
We take a closer look at credible security concerns even if no user has encountered the problem.

GitHub replaced HackerOne as the only service authorised to receive Homebrew vulnerability reports.
We pay no bug bounties and have not authorised any third party to offer rewards on our behalf.

### Report a bug

For bugs in `Homebrew/brew`, describe how you encountered the bug or link to another user's report.
Do not use `brew ruby` in your reproduction steps.
We close pull requests for edge cases nobody has encountered.

* Run `brew update` twice.
* Run and read `brew doctor`.
* Read the [Troubleshooting checklist](https://docs.brew.sh/Troubleshooting).
* Ideally, open a pull request to fix it, describing both your problem and your proposed solution.
* If not, open an issue on the formula's repository or on Homebrew/brew if it's not a formula-specific issue, but do not open both an issue and a pull request.

### Propose a feature

* Ideally, open a pull request to implement it, describing both the problem it solves for you and your proposed solution.
* If not, open an issue with a detailed description of your proposed feature, the motivation for it and alternatives considered.
* Please note we may close this issue or ask you to create a pull request if this is not something we see as sufficiently high priority.
* Any pull request claiming performance improvements (e.g. "this is faster") must include `brew benchmark` results demonstrating the improvement.

### "Artificial Intelligence"/Large Language Model (AI/LLM) usage

We allow you to create issues and pull requests with AI/LLM with the following requirements (see [Responsible AI Usage](https://docs.brew.sh/Responsible-AI-Usage) for the principles behind them):

* You must disclose in the initial issue or pull request that you used AI/LLM and what tool/model/etc. you used.
* You must review all AI/LLM generated code, prose, etc. content before you ask anyone in Homebrew to review it for you.
* You must attribute every commit to at least one human author or `Co-authored-by` co-author; attribution to AI/LLM is only allowed alongside them.
* You must answer all maintainer questions and pull request review comments yourself, without using AI/LLM.
* Unless you are a maintainer, you may only have one AI-assisted/generated pull request open at a time.
* If you reach the point where you feel unwilling or unable to do the above, please close your issue or pull request.

Thanks!
