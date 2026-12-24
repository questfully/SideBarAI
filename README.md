# SideBarAI

SideBarAI shows how much of your AI quotas is used, and whether the rest will last until they reset. It lives in the macOS menu bar with a small rail on a screen edge: point at it for details, click it for the dashboard.

<p>
<img src="docs/images/dashboard.png" alt="The dashboard: Claude and Codex quotas with their pace, a chart of a Codex quota that runs out early, and what was used on this Mac" width="368">
<img src="docs/images/rail.png" alt="The rail on the screen edge, with the details that appear while the pointer rests on Claude" width="374">
</p>

It needs macOS 14 or newer on Apple silicon.

## What it shows

- **Every quota of every account**, with its reset time. A tick on each bar marks an even pace. The text below it says where the quota is heading: "About 64% by reset" or "Runs out Sat 2 PM". Click a bar to see how it filled up.
- **Saved limit resets** and when they expire.
- **What was used on this Mac**: tokens and their cost at API prices, counted from the logs of OMP, Claude Code and Codex. **Usage Insights** splits it by day, model, project, account or tool.
- **Problems that need you**, such as an expired login, with the command that fixes them.
- **Alerts** when a limit reaches 50, 75, 90 or 100%, when a quota may run out before it resets, when it is full again, and when a saved reset is about to expire.

The menu bar icon carries a small meter for the first three accounts, and can show the highest percentage as a number.

![Usage Insights: cost per day, stacked by model, with a table of models below](docs/images/insights.png)

## Accounts

SideBarAI reads the logins you already have. It never signs in for you and stores no credentials.

| Provider | What you need |
| --- | --- |
| Claude | Claude Code (`claude`), OMP, or both. Extra Claude Code logins made with `CLAUDE_CONFIG_DIR=~/.claude-<name> claude` appear as separate accounts after a relaunch. |
| Codex | An OMP login: run `omp`, then `/login`. |
| Antigravity | The Antigravity CLI (`agy`) 1.1.11 or newer, signed in. |
| Everything else OMP reports a quota for | An OMP login. GitHub Copilot, Cursor, Kimi, Z.ai, MiniMax, Grok and others appear on their own. |

When OMP and Claude Code are signed in to the same Claude account, there is one card. OMP's reading is used first, because Anthropic limits how often usage can be asked for.

## Install

Download the latest notarized app from [Releases](https://github.com/questfully/SideBarAI/releases), or use Homebrew:

```sh
brew install --cask questfully/tap/sidebarai
```

To build it yourself you need Swift 6 and `rtk` on your `PATH` (the build scripts run SwiftPM through it):

```sh
git clone https://github.com/questfully/SideBarAI.git
cd SideBarAI
bash scripts/build-install.sh
```

This builds a release, signs it for this Mac only, and installs it in `/Applications`. It publishes nothing. Use `--install-dir "$HOME/Applications"` to install without administrator access, and `--dry-run` to build without installing.

## Use

- **Rail:** drag it by its grip to any screen edge, or away from the edges to let it float. It remembers its place and its display. Settings can make it narrower, or hide it until the pointer reaches the edge.
- **Dashboard:** click a tile, the menu bar icon, or press the keyboard shortcut you choose in Settings. It closes when the pointer leaves it, or with Escape.
- **Checks** run every 5 minutes unless you choose otherwise. They stop while the display sleeps and run right after a quota resets. If a check fails, the last reading stays, marked with its time.

## Usage on this Mac

SideBarAI counts requests of the last 30 days in the session logs of OMP (`~/.omp/agent/sessions`), Claude Code (`~/.claude*/projects`) and Codex (`~/.codex/sessions`). The first scan reads everything, about a second per gigabyte on a recent Mac. After that only new lines are read.

Costs are what the same usage would cost at published API prices. They are not your subscription bill.

- Claude models use [Anthropic's API prices](https://platform.claude.com/docs/en/about-claude/pricing), Codex models [OpenAI's rate card](https://help.openai.com/en/articles/20001415-chatgpt-rate-card-for-enterprise-usd-pricing). Both were checked on 2026-12-24 and are built into the app, in `ClaudeModelPricing.swift` and `CodexModelPricing.swift`. A new price applies to past usage too.
- Cached input, 5-minute and 1-hour cache writes, fast mode and US-only inference are priced when the log records them. Batch discounts, tool fees, regional surcharges and contract discounts are not included.
- Other providers use the cost OMP recorded.
- A request without a published price is counted but not priced. The total then reads "≥ $918" instead of "≈ $918".
- A forked or resumed session copies earlier requests into its own log. Each request counts once.
- Requests are matched to accounts by what the log records. Claude Code does not record the account, so its logs count towards the login of their folder. Requests without any trace of an account appear only in the totals and in Usage Insights.

## Privacy

- Nothing leaves this Mac except the usage checks themselves, made by OMP, by `agy`, or by SideBarAI to Anthropic with Claude Code's login.
- From the logs only token counts, times, model names and folder names are kept, with the paths of the log files and the IDs of the accounts that made the requests. Message text is skipped. The result is a cache at `~/Library/Caches/com.icelemontees.SideBarAI/local-usage.plist` that only you can read. Turn off **Count usage on this Mac** in Settings to stop reading the logs and delete it.
- The macOS Keychain is read only after you choose **Use Keychain** in Settings, and only for Claude Code's login. Checks in the background never show a password prompt. Claude Code keeps its login in the login keychain, so this uses older Security calls that Apple marks as deprecated.
- Update checks happen only when you choose **Check for Updates…**.

## Troubleshooting

- **An account is missing:** check that it is signed in (`omp usage` lists what OMP knows) and switched on in Settings, Accounts. Then choose Refresh Now.
- **"This login has expired":** open Claude Code once with the command shown. It renews its login by itself.
- **No alerts:** allow notifications for SideBarAI in System Settings. A build you made yourself may not be allowed to send notifications; it then shows alerts in a small window at the top right.
- **No usage on this Mac:** only OMP, Claude Code and Codex keep logs SideBarAI can read.

## Development

```sh
export DYLD_FRAMEWORK_PATH="$PWD/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
swift test
swift build -c release
```

Tests use invented accounts and temporary folders, never real logins. To render every view with invented data for a visual check, or only the pictures above:

```sh
SIDEBARAI_SCREENSHOTS=/tmp/shots swift test --filter Screenshots
SIDEBARAI_SCREENSHOTS=docs/images swift test --filter Screenshots/readme
```

`bash scripts/package-app.sh release` makes `dist/SideBarAI.app` for this Mac without installing it.

### Publishing (maintainers)

`bash scripts/build-install.sh --publish` or `SIDEBARAI_PUBLISH=1 bash scripts/package-app.sh release` publishes a release. It assigns the next version and build number, signs with Developer ID (team `F57QJC4XU3`), notarizes with the Keychain profile `notary`, staples, checks Gatekeeper, and creates a new release in `questfully/SideBarAI`. It compares the uploaded and the public download with the original before it pushes the signed update feed and the cask to `questfully/homebrew-tap` from its own clone in `dist/update-tap`. Existing releases are never overwritten. With `--publish`, `--dry-run` only skips the installation.

Before each release, replace the text in `Packaging/ReleaseNotes.md`. It appears in the app's update window and on the GitHub page. The release stops if the text is empty or was already used for the last one.

Each release keeps its app, archive, feed and notarization record in `dist/releases/<version>/`. Do not delete a failed release directory or draft before you have looked at its Apple submission and GitHub draft. A build lock prevents two runs at once.

- If the team has several Developer ID certificates, set `SIDEBARAI_DEVELOPER_IDENTITY` to the 40-character fingerprint from `security find-identity -v -p codesigning`.
- Update signing goes through `scripts/signing.swift`. It reads the existing key without any Keychain prompt, checks it against the public key in the app, and hands it to Sparkle through a pipe. A missing, locked or different key stops the release. There is no key creation, rotation, key file or permission change. Developer ID signing and the notarization profile can still prompt.
- `python3 scripts/release.py --selftest` and `SideBarAI --update-selftest` check the release rules without publishing or updating anything.

Updates use Sparkle 2.10.0 with a signed feed and signed archives, and only when the user asks. The feed is `https://raw.githubusercontent.com/questfully/homebrew-tap/main/appcasts/sidebarai.xml`; its signing key is the Keychain account `com.icelemontees.SideBarAI`.
