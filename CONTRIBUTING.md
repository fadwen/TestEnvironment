# Contributing

Thank you for looking. Issues and pull requests are welcome.

## Before you start

- **A bug or a question:** open an issue with the provider, the command, what you expected and
  what happened. For a live failure, the `-Verbose` output and the result object from `-PassThru`
  say more than the summary line.
- **A change:** open an issue first if it is more than a fix, so the shape can be agreed before
  the work. Each provider has a README that explains what it seeds and why the data looks the way
  it does; `CLAUDE.md` lists the invariants that look arbitrary until you know the reason.

## The conventions

General PowerShell conventions - module layout, comment-based help, Pester, error handling - are
installed into `.github/`, `.claude/` and `.agents/` from
[ai-powershell-standards](https://github.com/fadwen/ai-powershell-standards). Those files are
overwritten on every sync, so a change to a convention belongs upstream.

Everything specific to this module is in `CLAUDE.md`. The ones most often tripped over:

- `RequiredModules` stays empty, and a contract test enforces it.
- Only exported functions carry `.EXTERNALHELP`; their help lives in `docs/` and is compiled to
  `en-US/TestEnvironment-Help.xml` by `Build/Build-Help.ps1`. Rebuild it in the same change as
  a docs edit; the help gate compares byte for byte.
- Windows PowerShell 5.1 and PowerShell 7 both have to work, so nothing 7-only in `Core/`,
  `Providers/` or `Public/`.
- `-WhatIf` beats `-Force` on every destructive command, and the Remove suites pin it.

## The checks

```powershell
./Tests/Invoke-UnitTest.ps1                                 # the unit suite as CI runs it, no directory needed
./Tests/Invoke-ScriptAnalysis.ps1                           # the analyzer as CI runs it
./Build/Build-Help.ps1                                      # after editing docs/
./Build/Publish-Module.ps1 -WhatIf                          # the full release rehearsal
```

The unit run fails when it takes more than a quarter longer than its time budget, 0.18 seconds for
each test that ran on PowerShell 7 and 0.20 on Windows PowerShell, about the slowest runs measured
on CI. A run of part of the suite, by `-Path` or `-TagFilter`, has no budget. On a
workstation slower than the runners, pass `-DurationBudget 0`. `CLAUDE.md` under Checks records
how the budget was measured.

The analyzer run also holds the module code, every file outside `Tests/`, to the layout rules in
`Tests/LayoutRules.psd1`. `Invoke-Formatter -Settings ./Tests/LayoutRules.psd1` fixes most of what
it reports. A statement continued on the next line is the exception: rewrite it by hand, in
parentheses or with a variable first, because the formatter's fix puts the continued line where it
reads as the next argument. `CLAUDE.md` under Checks says more.

The unit suite reaches no tenant, domain, org, instance or realm; every provider's seed suite
carries a backstop that fails if a call escapes the mocks. A change to a provider's behaviour
should also be run against a real one you own, and the pull request should say what you ran and
what it did - the provider READMEs record the timings and the shapes to expect.

## Pull requests

- One provider or one concern per pull request.
- Add or update the tests that pin the behaviour, and a line in `CHANGELOG.md` under
  `[Unreleased]`.
- The quality gates run on every pull request on Windows, Windows PowerShell 5.1 and Linux.
- One of them scans the whole history for credentials with gitleaks. When it reports a real one,
  revoke it first: removing it from the file leaves it in the history. A value that was read and is
  not a credential goes into `.gitleaksignore` by its fingerprint, under a comment that says what
  it is. A `gitleaks:allow` comment on the line has no effect here.
