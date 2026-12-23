<p align="center">
  <img src="docs/images/intelbrew-logo.png" alt="Intelbrew logo" width="128" height="128">
</p>

# Intelbrew

<p>
<a href="https://intelbrew.sh"><img alt="Install: curl -fsSL https://intelbrew.sh | bash" src="https://img.shields.io/badge/install-intelbrew.sh-orange"></a>
<img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-blue">
<img alt="Intel (x86_64) Macs only" src="https://img.shields.io/badge/Intel-x86__64%20only-lightgrey">
<a href="LICENSE"><img alt="License: BSD-2-Clause" src="https://img.shields.io/github/license/d4rkwyng/intelbrew"></a>
</p>

**Website: [intelbrew.sh](https://intelbrew.sh)**

Ready-made Homebrew packages for Intel Macs.

Homebrew no longer builds ready-made packages ("bottles") for Intel Macs, so `brew install`
falls back to compiling from source, which can take a long time. Intelbrew builds them
every day on its own Intel macOS builder. Run one command to switch, then use `brew` as normal.

## Is this for me?

<img src="docs/images/mac.png" alt="Pixel-art laptop with a smiling face on its screen" align="right">

- An **Intel Mac** (not Apple Silicon).
- **macOS 14 Sonoma or newer** (natively, or through OpenCore Legacy Patcher).
- **Not a Core 2, Penryn or Nehalem CPU.** Most Macs from 2010-2011 on work; a few Core i3
  models don't. The installer checks for you.
- Apple's **Command Line Tools**. If you don't have them, run `xcode-select --install`.

The installer checks all of these and stops, without changing anything, if one is
missing. The exact CPU check is in [docs/installer.md](docs/installer.md#before-it-starts).

### Which Macs

- **Tested:** a 2019 Mac Pro on Tahoe and Sequoia, a Mac Pro (Late 2013, Intel Xeon E5, Ivy Bridge-EP), macOS 15 Sequoia via OpenCore Legacy Patcher,
  and the builder, a macOS Sonoma VM.
- **Expected to work:** macOS 14 or newer on a Westmere-or-newer Intel CPU. That's the Intel
  Macs Apple supports on [Sonoma](https://support.apple.com/en-us/105113) (MacBook Pro and
  MacBook Air 2018 and later, iMac 2019 and later, iMac Pro, Mac mini 2018, Mac Pro 2019),
  and OpenCore Legacy Patcher Macs from about 2011 on, except a few Core i3 models. One
  tested so far: the 2013 Mac Pro.
- **Edge or out:** Westmere CPUs (some 2010 Macs) are at the edge, untested. Nehalem
  (2009-2010) and Core i3 models without AES-NI: the installer stops. Core 2 and Penryn
  are out for now; an older-CPU build is under investigation. macOS 13 and older are out.
  Apple Silicon doesn't need Intelbrew.

Tried it on something on this list, or off it? [Tell us what works](https://github.com/d4rkwyng/intelbrew/issues).

## Install

<img src="docs/images/terminal.png" alt="Pixel-art purple Terminal window with a prompt and a puff of beer foam" align="right">

Paste this into Terminal:

```sh
curl -fsSL https://intelbrew.sh | bash
```

If `intelbrew.sh` doesn't resolve on your network (some DNS filters block newly registered domains), use the long form below; it fetches the same script straight from GitHub:

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)"
```

What you'll see:

1. If you already have Homebrew, a choice: press **Enter** to switch it in place and keep
   your installed packages.
2. If casks are off, a short boxed note asking whether to enable them (for apps installed
   with `brew install --cask`). Press **Enter** for yes (a one-time download of about
   620 MB) or type `n` to skip. It asks again on later runs while casks stay off, even on
   a Mac that is already set up; `--no-casks` skips the question.
3. A list of every change it will make. Type the word **`yes`** and press Enter to go
   ahead. Anything else stops it with nothing changed.
4. Possibly your Mac password, if it needs to create folders in `/usr/local`. Nothing
   shows on screen while you type it; that's normal.
5. A one-time download of about 1.3 GB (roughly 5-15 minutes).
6. A boxed **ACTION NEEDED** note at the end: quit Terminal and open it again. Windows
   that were already open keep the old settings until restarted (`exec $SHELL -l`).

To check it worked, in the new Terminal window:

```sh
brew config | grep -E 'GIT_REMOTE|NO_INSTALL_FROM_API'
```

You should see three lines: two that mention `d4rkwyng`, and
`HOMEBREW_NO_INSTALL_FROM_API: set`. To check the core tap itself,
`git -C "$(brew --repository homebrew/core)" remote get-url origin` should print the
fork's URL. Then use `brew install` and `brew upgrade` as usual.

**Apps (`brew install --cask`)** need `brew tap homebrew/cask` once (about 620 MB). The
installer asks whenever casks are off (default yes), or pass `--casks` / `--no-casks`; see
[below](#brew-install---cask-says-no-cask-with-this-name-exists). Everything the installer
checks and changes is in [docs/installer.md](docs/installer.md).

## Want a GUI?

[Tankard](https://github.com/d4rkwyng/tankard) is a Mac app for Homebrew that knows about
Intelbrew: it shows which packages come as an Intelbrew bottle and which would compile,
warns before a long build, and can switch back to standard Homebrew. It runs on macOS 14
and later, Intel Macs included.

```sh
brew install --cask d4rkwyng/tap/tankard
```

Or download it from [Releases](https://github.com/d4rkwyng/tankard/releases/latest).

## What you get

With an Intelbrew bottle, `brew install` downloads the finished build and pours it: no
compiling. This is `hello` on our builder, poured from its Intelbrew bottle in 3.4 seconds:

<img src="docs/images/pour-hello.png" alt="brew install hello: Pouring hello-2.12.3.sonoma.bottle.2.tar.gz, 3.367 s total" width="660">

<sub>Real output, trimmed; Homebrew's Tier 3 notices removed (the builder runs upstream
brew). "…" marks each cut.</sub>

Without a bottle, the same command compiles from source on your Mac. Build times on our
builder (an Intel Sonoma VM), from its daily reports:

| Formula | Build time from source |
|---|---|
| `llvm` 23.1.5 | 3 h 16 min |
| `rust` 1.100.0 | 25 min |
| `node@24` 24.22.2 | 15.5 min |
| `python@3.14` 3.14.9 | 4.3 min |

## Common questions

### `brew install --cask` says "No Cask with this name exists"

Casks leave API mode too, so tap them once: `brew tap homebrew/cask`. That's a full clone
of about 620 MB, kept current by `brew update`. Whenever casks are off, the installer asks
whether to do this for you, default yes, including when you run it again on a Mac that is
already set up (then a yes taps casks and changes nothing else). `--yes` alone never taps
them (it only makes the required changes) and prints a reminder instead; with no
terminal to answer on, it doesn't either. To have it done unasked, pass `--casks` or set
`INTELBREW_CASKS=1`; to skip the question, pass `--no-casks` or set `INTELBREW_CASKS=0`.
For example, unasked:

```sh
INTELBREW_CASKS=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)"
```

Intelbrew does not build or test casks:
they are upstream app downloads, each with its own macOS minimum (for example, Vivaldi
needs Ventura).

### Why is a formula building from source?

<img src="docs/images/turtle.png" alt="Pixel-art turtle in an orange hard hat" align="right">

There's no Intelbrew bottle for it, yet or ever. Either it's outside the top set (see
[Coverage](#coverage)); its new version is still in the rebuild backlog; its Intel build
broke and it's held at its last working version; it was still stuck after 8 weeks and was
dropped (see [DROPPED.md](DROPPED.md)); or it can't be built on our Sonoma builder, for
example because it needs a full Xcode or a newer toolchain (currently this includes
`node`). Formulae that depend on an unbuildable one get no Intelbrew bottle either.

### `brew` ignores Intelbrew from `bash -c`, cron or `ssh host brew ...`

bash reads `~/.bash_profile` and `~/.bashrc` only in login or interactive shells, so
`bash -c '...'`, cron jobs and `ssh host command` never see the three settings. brew then
falls back to upstream's API mode (no Intelbrew bottles). Set the three variables in the
environment of the cron job or ssh command (for example `export` them at the top of the
script), or use zsh, whose `~/.zshenv` every zsh reads.

### How do I go back to upstream Homebrew?

Remove the three `export` lines from your shell startup files (zsh: `~/.zshenv`, and
`$ZDOTDIR/.zshenv` if you set `ZDOTDIR`; bash: `~/.bash_profile` (or `~/.bash_login` or
`~/.profile` if that is the one you use) and `~/.bashrc`; fish: delete
`~/.config/fish/conf.d/intelbrew.fish`; the installer also rewrote any older copies elsewhere,
which `grep -n HOMEBREW_ ~/.zshenv ~/.zprofile ~/.zshrc ~/.zlogin ~/.bash_profile ~/.bash_login ~/.bashrc ~/.profile 2>/dev/null` lists; with `ZDOTDIR` set, check the same zsh files in `$ZDOTDIR` too), open a new
terminal, and run:

```sh
git -C "$(brew --repository)" remote set-url origin https://github.com/Homebrew/brew
git -C "$(brew --repository)" remote set-head origin --auto
git -C "$(brew --repository)" branch -D intelbrew 2>/dev/null
brew update
```

The `set-head` line matters: without it `brew update` still looks for the fork's
`intelbrew` branch and fails with `couldn't find remote ref refs/heads/intelbrew`. The
`branch -D` line removes a leftover local `intelbrew` branch (it prints nothing if there
is none).

Then remove the fork's core clone: `brew untap homebrew/core`. Upstream Homebrew uses its
API and doesn't need it, and a clone left behind still points at the fork. If brew
says `Untapping homebrew/core is not allowed`, an `export` line is still being read:
run the `grep` above again.

More questions (newer formulae, updating, existing Homebrew, switching by hand) are in
[docs/installer.md](docs/installer.md#more-questions).

## Coverage

Intelbrew bottles the top 1,000 formulae by installs, plus their dependencies and build
dependencies: about 1,370 formulae; the rest still get upstream updates daily but build from
source. 877 bottles published so far (as of December 8, 2026), about 30 new formulae a night.
**Coverage is partial right now:** bottles were first published in week 43 of
2026, and formulae whose version changes upstream need a new Intel build, so there is a
rebuild backlog.

## How it works

Homebrew made Intel macOS Tier 3 in September 2026: no more x86_64 bottles, and Intel
support removed in or after September 2027. Intelbrew rebuilds x86_64 bottles for the
most-installed formulae daily on its own Intel Sonoma builder; plain `brew` uses them.

```
upstream homebrew-core
  │ sync: upstream formulae
  ▼
intelbrew-core fork ◄─────────┐
  │ daily Actions run         │
  ▼                           │
Intel macOS 14 builder        │
  │ build, test, linkage      │
  ▼                           │
x86_64 Sonoma bottles         │
  │ publish                   │
  ▼                           │
GitHub Releases ──────────────┘
  │   bottle blocks → fork main
  ▼
pour test from the release URL
(fails: bottle pulled, pinned)
```

Intelbrew publishes a fork of homebrew-core, `intelbrew-core`: upstream's formulae plus
bottle blocks pointing at x86_64 Sonoma bottles on that fork's GitHub Releases. Homebrew
uses it in git mode with the core remote set to the fork. These three lines in your shell
profile do that:

```sh
export HOMEBREW_NO_INSTALL_FROM_API=1
export HOMEBREW_CORE_GIT_REMOTE=https://github.com/d4rkwyng/intelbrew-core
export HOMEBREW_BREW_GIT_REMOTE=https://github.com/d4rkwyng/brew
```

`install.sh` sets these up and taps homebrew/core for you. If you set them by hand instead (in
CI, for example), run `brew tap homebrew/core` before your first `brew install`. Without the
tap, Homebrew 7.0.21 stops that first install with `No such keg`.

Homebrew itself comes from a small fork too, `d4rkwyng/brew`: each upstream release plus
one patch that swaps the Intel "Tier 3" warning for one line, `Intelbrew: bottles from
d4rkwyng/intelbrew-core`. It carries its own release tags (7.0.11 = upstream 7.0.11 plus
the patch), which `brew update` checks out as usual. It's kept current by merges, never
rebases or force-pushes.

## Costs of git mode

- A one-off full clone of homebrew-core (about 1.3 GB); Homebrew never shallow-clones core.
- `brew update` and formula loading are slower than in API mode.
- Casks need `brew tap homebrew/cask` once ([above](#brew-install---cask-says-no-cask-with-this-name-exists)).

## Licence and trademarks

The scripts and docs here are BSD-2-Clause, like Homebrew ([LICENSE](LICENSE)). Bottles are
built from upstream formulae (Intel fixes are in the fork's history) and keep each
project's own licence; for GPL/LGPL software the corresponding source is published in the
same GitHub Release as the bottle. Intelbrew is independent: not affiliated with or
endorsed by Homebrew. Homebrew, Apple,
Mac, macOS and Intel are trademarks of their respective owners, used only to describe
compatibility.
