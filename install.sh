#!/bin/bash
# Intelbrew installer.
#
# Sets up Homebrew on an Intel (x86_64) Mac in git mode, with homebrew/core cloned
# from the Intelbrew fork, which carries x86_64 macOS Sonoma bottles.
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)"
#   curl -fsSL https://intelbrew.sh | bash                    (short form, same script)
#   curl -fsSL https://intelbrew.sh | bash -s -- --yes        (options when piped)
#
# Homebrew/brew itself comes from the Intelbrew brew fork, d4rkwyng/brew: upstream
# release tags merged with a small patch that replaces brew's Intel "Tier 3" banner with
# one line ("Intelbrew: bottles from d4rkwyng/intelbrew-core").
#
# Works for both:
#   (a) a Mac with no Homebrew: clones d4rkwyng/brew to /usr/local/Homebrew, checks
#       out its newest release tag, links /usr/local/bin/brew, then taps
#       homebrew/core from the core fork;
#   (b) an existing /usr/local Homebrew: points Homebrew/brew's origin at d4rkwyng/brew
#       and checks out its newest release tag; taps homebrew/core from the core fork,
#       or, if a core tap already exists, points its origin at the fork and checks out
#       the fork's main.
# In both cases it sets these three variables in your shell startup files:
#   export HOMEBREW_NO_INSTALL_FROM_API=1
#   export HOMEBREW_CORE_GIT_REMOTE="https://github.com/d4rkwyng/intelbrew-core"
#   export HOMEBREW_BREW_GIT_REMOTE="https://github.com/d4rkwyng/brew"
# Existing lines setting any of them in any zsh/bash startup file are rewritten in
# place (every copy; no line is deleted), never appended twice. Each file is backed up
# first.
# Re-running the script when everything is already set up changes nothing.
#
# Brew behaviour this relies on (Homebrew/brew source):
#   - Library/Homebrew/tap/core_tap.rb: with HOMEBREW_NO_INSTALL_FROM_API set,
#     `brew tap homebrew/core` clones HOMEBREW_CORE_GIT_REMOTE.
#   - Library/Homebrew/cmd/update.sh: `brew update` resets the core tap's origin to
#     HOMEBREW_CORE_GIT_REMOTE whenever that differs from the default remote.
#   - bin/brew: brew.env files (/etc/homebrew, <prefix>/etc/homebrew, ~/.homebrew)
#     are exported after the shell environment, so they override the profile.
#   - cmd/update.sh: `brew update` likewise sets Homebrew/brew's own origin to
#     HOMEBREW_BREW_GIT_REMOTE when that is set to a non-default value and runs
#     `git fetch --force --tags origin` (lines ~97-104, ~716-722), so the fork's tag X
#     replaces a local upstream tag X. It then checks out the highest local tag
#     matching ^N.N.N$ (`git tag --list --sort=-version:refname`, ~262-275) as branch
#     "stable" (`git checkout --force -B stable refs/tags/X`, ~331). This installer
#     does the same, and deletes local N.N.N tags newer than the fork's newest
#     (upstream's unpatched copies), which brew would otherwise pick.
#     Exception (~595-602): in developer mode (HOMEBREW_DEVELOPER; older brew fork
#     releases also after any developer command, git config homebrew.devcmdrun),
#     `brew update` follows the fork's default branch (`intelbrew`) instead of tags.
#     That is why the installer runs `git remote set-head origin --auto`: a stock clone's
#     origin/HEAD points at origin/main, the fork's stale mirror branch.
#   - formula.rb (Formula#outdated_kegs): a keg is only outdated when the formula's
#     pkg_version is greater, so brew never "upgrades" a newer keg down to the fork's.
#   - extend/os/mac/utils/bottles.rb (find_matching_tag): brew pours the bottle for
#     this macOS, else an :all bottle, else one for an older macOS on the same arch.
#
# Options and environment: see usage() below, or run with --help.
#
# Safe to pipe into bash: everything runs inside main(), called on the last line, so a
# download cut short defines main() without running it, or fails to parse at all, and
# changes nothing. Questions are read from /dev/tty, never from stdin (which, when
# piped, is the script itself); main() points stdin at /dev/null before anything runs.
set -euo pipefail

usage() {
  cat <<'EOF'
Intelbrew installer: Homebrew in git mode with Intel Sonoma bottles.

Options / environment:
  --yes, INTELBREW_YES=1   don't ask before each change (still prints them);
                           optional changes (casks) are not made.
                           Required when there is no terminal (CI, ssh without -t).
  --casks, INTELBREW_CASKS=1
                           also tap homebrew/cask (brew install --cask; a full
                           clone, about 620 MB) without asking, even with --yes.
  --no-casks, INTELBREW_CASKS=0
                           don't tap homebrew/cask, and don't ask.
                           With neither, the installer asks whenever casks are
                           off, default Yes (also on a Mac already set up).
  -h, --help               show this and exit
  INTELBREW_PREFIX         install prefix, default /usr/local (for testing only:
                           Intel bottles are only relocatable to /usr/local)
  INTELBREW_TTY_IN/_OUT    where answers are read / prompts written, default
                           /dev/tty (for testing only)

When piped, pass options after "bash -s --":
  curl -fsSL https://intelbrew.sh | bash -s -- --yes
EOF
}

# The whole flow is main(), called on the last line (body not indented, to keep its
# history readable).
main() {
# When piped (curl ... | bash), stdin is the rest of the script. Nothing here reads
# stdin on purpose: answers come from $TTY_IN (fd 3), and sudo and git ask for
# passwords on /dev/tty. Point stdin at /dev/null so that no command (git, brew, sudo,
# a login shell's startup files) can swallow it or block on it.
exec </dev/null

# Not `stat` from PATH: with GNU coreutils first on PATH, `stat -f %Su X` means "filesystem
# status of the files %Su and X" (prints a block of text, exits 1). INTELBREW_STAT is for tests.
STAT="${INTELBREW_STAT:-/usr/bin/stat}"

# Repo-local git environment (a bare-repo dotfiles setup, a git hook, `git rebase -x`)
# would aim every `git -C <repo>` below at the user's repository instead of Homebrew's.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_NAMESPACE GIT_ALTERNATE_OBJECT_DIRECTORIES

# sysctl/pkgutil live in /usr/sbin, which a minimal PATH (cron, `env -i`, some IDEs)
# leaves out; without it the CPU check misreads an Ivy Bridge as a Core 2. Appended,
# so anything earlier on PATH still wins.
PATH="$PATH:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

# $USER can be unset (cron, `env -i`) or stale (after `su`); the account is what id says.
USER="$(id -un)"

# The environment of the shell the installer was started from, before this script
# changes anything: open terminal windows keep exactly these values.
ORIG_CORE_REMOTE="${HOMEBREW_CORE_GIT_REMOTE-}"
ORIG_API="${HOMEBREW_NO_INSTALL_FROM_API-}"
ORIG_BREW_REMOTE="${HOMEBREW_BREW_GIT_REMOTE-}"

CORE_GIT_REMOTE="https://github.com/d4rkwyng/intelbrew-core"
BREW_GIT_REMOTE="https://github.com/d4rkwyng/brew"     # Homebrew/brew + Intelbrew patch
UPSTREAM_BREW_URL="https://github.com/Homebrew/brew"   # only read, for the lag check
PREFIX="${INTELBREW_PREFIX:-/usr/local}"
REPOSITORY="$PREFIX/Homebrew"
BREW="$PREFIX/bin/brew"
MIN_MACOS=14
MARK_BEGIN="# >>> intelbrew >>>"
MARK_END="# <<< intelbrew <<<"
LINE_API="export HOMEBREW_NO_INSTALL_FROM_API=1"
LINE_REMOTE="export HOMEBREW_CORE_GIT_REMOTE=\"$CORE_GIT_REMOTE\""
LINE_BREW="export HOMEBREW_BREW_GIT_REMOTE=\"$BREW_GIT_REMOTE\""
STAMP="$(date +%Y%m%d-%H%M%S)"

ASSUME_YES="${INTELBREW_YES:-0}"
WANT_CASKS="${INTELBREW_CASKS:-}"   # 1: tap unasked, 0: don't tap or ask, empty: ask
[[ "$WANT_CASKS" == 0 || "$WANT_CASKS" == 1 ]] || WANT_CASKS=""
for arg in "$@"; do
  case "$arg" in
    -y|--yes) ASSUME_YES=1 ;;
    --casks) WANT_CASKS=1 ;;
    --no-casks) WANT_CASKS=0 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Error: unknown option: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

say()  { printf '==> %s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
run()  { printf '+ %s\n' "$*"; "$@"; }

TTY_IN="${INTELBREW_TTY_IN:-/dev/tty}"
TTY_OUT="${INTELBREW_TTY_OUT:-/dev/tty}"
ask() {  # ask "<prompt>": prints the prompt to the terminal, reads one line into $answer
  # ask_eof=1: the input ended (closed terminal, empty file) instead of a line being read.
  answer=""; ask_eof=0
  printf '%s' "$1" >&4
  IFS= read -r answer <&3 || ask_eof=1
}

confirm() {  # confirm "<question>": 0 only on an explicit "yes" (or --yes)
  if [[ "$ASSUME_YES" == "1" ]]; then
    printf '%s (yes: --yes given)\n' "$1"
    return 0
  fi
  ask "$1 Type \"yes\" to continue: "
  [[ "$answer" == "yes" ]]
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Strip one trailing "/" and ".git" so equivalent remote spellings compare equal.
normalize_url() {
  local u="$1"
  u="${u%/}"
  u="${u%.git}"
  printf '%s' "$u"
}

cat <<'EOF'
========================================================================
  Intelbrew installer: Homebrew in git mode with Intel Sonoma bottles.
  Intelbrew is not affiliated with Homebrew.
========================================================================
EOF

# ---- 1. system checks (nothing is changed) ------------------------------------
[[ "$(uname -s)" == "Darwin" ]] || die "Intelbrew is for macOS only."
[[ "$(id -u)" -ne 0 ]] || die "Don't run this as root or with sudo. It asks for sudo itself if it needs it."
arch="$(uname -m)"
translated="$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)"
arm64_hw="$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)"
if [[ "$arch" == "arm64" || "$translated" == "1" || "$arm64_hw" == "1" ]]; then
  die "This is an Apple Silicon Mac (including under Rosetta). Intelbrew is for Intel Macs only; use the official installer from https://brew.sh."
fi
[[ "$arch" == "x86_64" ]] || die "Unsupported architecture: $arch"

# After the architecture checks, so that an Apple Silicon Mac without a terminal is told
# what it is, not to pass --yes.
if [[ "$ASSUME_YES" != "1" ]]; then
  # No terminal at all (CI, ssh without -t, launchd): opening /dev/tty fails. Stop
  # here rather than hang, or read answers from a pipe.
  { : <"$TTY_IN"; } 2>/dev/null \
    || die "No terminal to ask for confirmation ($TTY_IN can't be opened: CI, or ssh without -t?). Run it from Terminal, or pass --yes (piped: curl -fsSL https://intelbrew.sh | bash -s -- --yes). Nothing was changed."
  exec 3<"$TTY_IN" 4>"$TTY_OUT"
fi

# Minimum version only. Sequoia, Tahoe and later (including OpenCore Legacy Patcher
# installs) are fine: brew uses Sonoma bottles on newer macOS. No model allow-list.
macos="$(sw_vers -productVersion)"
macos_major="${macos%%.*}"
[[ "$macos_major" =~ ^[0-9]+$ ]] || die "Could not parse the macOS version: '$macos'"
if (( macos_major < MIN_MACOS )); then
  die "macOS $macos is older than macOS $MIN_MACOS Sonoma. Intelbrew's bottles need Sonoma or newer, so this installer stops here. Nothing was changed."
fi

# Bottles target Homebrew's Intel baseline, -march=westmere
# (Library/Homebrew/extend/os/mac/hardware.rb), which needs these CPU features.
# Core 2 / Penryn CPUs lack them all, Nehalem lacks AES and PCLMULQDQ, and some Core i3
# models lack AES. Pouring the bottles there gives crashing binaries.
cpu_features=" $(sysctl -n machdep.cpu.features 2>/dev/null || true) "
missing_features=""
for feature in SSE4.2 POPCNT AES PCLMULQDQ; do
  [[ "$cpu_features" == *" $feature "* ]] || missing_features="$missing_features $feature"
done
if [[ -n "$missing_features" ]]; then
  die "This CPU lacks:$missing_features. Intelbrew's bottles are built for Westmere (-march=westmere) and need all of SSE4.2, POPCNT, AES and PCLMULQDQ; they won't run on Core 2, Penryn, Nehalem, or the Core i3 models without AES-NI. Nothing was changed."
fi

# Command Line Tools: needed on Intel even to pour bottles. Don't rely on
# softwareupdate (OCLP systems can't always reach the catalog).
clt_ok=0
if clt_path="$(xcode-select -p 2>/dev/null)" && [[ -n "$clt_path" && -d "$clt_path" ]]; then
  clt_ok=1
elif pkgutil --pkg-info=com.apple.pkg.CLTools_Executables >/dev/null 2>&1; then
  clt_ok=1
fi
(( clt_ok == 1 )) || die "The Command Line Tools are not installed. Run: xcode-select --install (or download them from https://developer.apple.com/download/all/), then run this again."
git --version >/dev/null 2>&1 || die "git doesn't run, though the Command Line Tools look installed. Try: xcode-select --install"
# Full Xcode alone passes the check above (xcode-select -p is inside Xcode.app) and pours
# bottles fine, but brew refuses every source build without the standalone CLT
# ("Xcode alone is not sufficient"). Warn now rather than at the first source build.
CLT_DIR="${INTELBREW_CLT_DIR:-/Library/Developer/CommandLineTools}"   # override for tests only
if [[ "${clt_path:-}" == *.app/* && ! -x "$CLT_DIR/usr/bin/git" ]] &&
   ! pkgutil --pkg-info=com.apple.pkg.CLTools_Executables >/dev/null 2>&1; then
  warn "Only full Xcode is installed, not the standalone Command Line Tools. Bottles install fine, but brew refuses to build anything from source without them. To install them: xcode-select --install"
fi

# Other package managers: warn only, never touch them.
if [[ -x /opt/local/bin/port ]]; then
  warn "MacPorts is installed (/opt/local/bin/port). Intelbrew leaves it alone, but having both on PATH can mix up libraries; consider removing whichever you don't use."
fi
if [[ -e /opt/homebrew/bin/brew ]]; then
  warn "Found an Apple Silicon-style Homebrew at /opt/homebrew. Intelbrew leaves it alone; it can't pour Intel bottles, so remove it from your PATH if you don't need it."
fi

# brew.env files override the shell environment (bin/brew), so a conflicting value
# there would silently undo everything below. Refuse rather than edit them.
is_brew_fork() { [[ "$(lower "$(normalize_url "$1")")" == "$(lower "$BREW_GIT_REMOTE")" ]]; }
# Same file list and line parsing as bin/brew (export_homebrew_env_file): plain
# `read -r` (surrounding whitespace stripped) and `export "$line"`, so quotes in a
# value are kept literally and are NOT stripped here either.
if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then user_env="$XDG_CONFIG_HOME/homebrew/brew.env"
elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then user_env="$HOMEBREW_XDG_CONFIG_HOME/homebrew/brew.env"
else user_env="$HOME/.homebrew/brew.env"; fi
for envfile in /etc/homebrew/brew.env "$PREFIX/etc/homebrew/brew.env" "$user_env"; do
  [[ -r "$envfile" ]] || continue
  while read -r line; do
    case "$line" in
      HOMEBREW_CORE_GIT_REMOTE=*)
        v="${line#HOMEBREW_CORE_GIT_REMOTE=}"
        [[ "$(normalize_url "$v")" == "$CORE_GIT_REMOTE" ]] \
          || die "$envfile sets HOMEBREW_CORE_GIT_REMOTE=$v, which overrides your shell profile. Remove that line or set it to $CORE_GIT_REMOTE, then run this again." ;;
      HOMEBREW_BREW_GIT_REMOTE=*)
        v="${line#HOMEBREW_BREW_GIT_REMOTE=}"
        is_brew_fork "$v" \
          || die "$envfile sets HOMEBREW_BREW_GIT_REMOTE=$v, which overrides your shell profile. Remove that line or set it to $BREW_GIT_REMOTE, then run this again." ;;
    esac
  done <"$envfile"
done

# ---- 2. which shell profile ----------------------------------------------------
zdot="${ZDOTDIR:-$HOME}"
# The settings must reach EVERY shell brew runs from, not just login shells: a
# non-login zsh (tmux, IDE terminals, some iTerm2 profiles) never reads .zprofile,
# and brew then silently falls back to the upstream API feed and source builds.
targets=()
case "${SHELL:-}" in
  */zsh)
    targets=("$zdot/.zshenv")   # read by every zsh: login, interactive or not
    # A new terminal reads ~/.zshenv BEFORE any ZDOTDIR set there takes effect, and then
    # never reads $ZDOTDIR/.zshenv. ZDOTDIR in this shell's environment may come from
    # ~/.zshenv (the usual way) or from launchd; write both so either case is covered.
    [[ "${zdot%/}" == "${HOME%/}" ]] || targets+=("$HOME/.zshenv") ;;
  */bash)
    # bash login shells read the first of .bash_profile, .bash_login, .profile;
    # interactive non-login shells read only .bashrc. Write both.
    # Creating .bash_profile when only .profile exists would stop .profile being read.
    if   [[ -e "$HOME/.bash_profile" ]]; then targets=("$HOME/.bash_profile")
    elif [[ -e "$HOME/.bash_login" ]];   then targets=("$HOME/.bash_login")
    elif [[ -e "$HOME/.profile" ]];      then targets=("$HOME/.profile")
    else targets=("$HOME/.bash_profile")
    fi
    targets+=("$HOME/.bashrc") ;;
  */fish)
    # fish reads every conf.d/*.fish at startup, login or not, and its `export` takes
    # the same three lines. An installer-owned file: nothing else in it is touched.
    # A new terminal's fish may not have this shell's XDG_CONFIG_HOME (often set in
    # config.fish itself), so with one set write both places, as for ZDOTDIR above.
    targets=("${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/intelbrew.fish")
    [[ -z "${XDG_CONFIG_HOME:-}" || "${XDG_CONFIG_HOME%/}" == "$HOME/.config" ]] ||
      targets+=("$HOME/.config/fish/conf.d/intelbrew.fish") ;;
esac
# Every zsh/bash startup file in which an existing line gets rewritten.
scan_files=("$zdot/.zshenv" "$zdot/.zprofile" "$zdot/.zshrc" "$zdot/.zlogin")
[[ "${zdot%/}" == "${HOME%/}" ]] || scan_files+=("$HOME/.zshenv")
scan_files+=("$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile" "$HOME/.bashrc")
# fish's file is never another shell's: scanned (and so written) only when it is the target.
[[ "${SHELL:-}" != */fish ]] || scan_files+=("${targets[@]}")

# Writes to $2 the new content of profile $1: every line that is a single
# HOMEBREW_CORE_GIT_REMOTE= / HOMEBREW_NO_INSTALL_FROM_API= / HOMEBREW_BREW_GIT_REMOTE=
# assignment (optionally exported, optionally with a trailing comment) is rewritten to
# the Intelbrew value. No line is ever dropped: a duplicate may be the only command in
# an if/else branch, and deleting it would leave an empty branch, a bash syntax error.
# Lines that set one of them among other things (`export A=1 B=2`, `VAR=x cmd`) are left
# alone. If $3 = append, missing lines go inside an existing intelbrew block, or else
# into a new block at the end.
# (Two passes over the file: the first only notes which settings it has.)
rewrite_profile() {
  local src="$1" out="$2" mode="$3"
  if [[ -e "$src" ]]; then
    awk -v lr="$LINE_REMOTE" -v la="$LINE_API" -v lb="$LINE_BREW" -v mode="$mode" \
        -v mb="$MARK_BEGIN" -v me="$MARK_END" '
      BEGIN {
        order = "a r b"; split(order, keys, " "); line["a"] = la; line["r"] = lr; line["b"] = lb
        # one word: "...", \047...\047 (single quotes) or unquoted; then an optional
        # ";" and comment, and nothing else
        rest = "=(\"[^\"]*\"|\047[^\047]*\047|[^ \t;&|#\"\047`]*);?[ \t]*(#.*)?$"
      }
      function indent(s) { match(s, /^[ \t]*/); return substr(s, 1, RLENGTH) }
      function kind(s) {
        if (s ~ ("^[ \t]*(export[ \t]+)?HOMEBREW_CORE_GIT_REMOTE" rest)) return "r"
        if (s ~ ("^[ \t]*(export[ \t]+)?HOMEBREW_NO_INSTALL_FROM_API" rest)) return "a"
        if (s ~ ("^[ \t]*(export[ \t]+)?HOMEBREW_BREW_GIT_REMOTE" rest)) return "b"
        return ""
      }
      NR == FNR { k = kind($0); if (k != "") has[k] = 1; next }
      {
        k = kind($0)
        if (k != "") { print indent($0) line[k]; next }
        if (mode == "append" && $0 == me && !filled) {
          filled = 1
          for (i = 1; i <= 3; i++) if (!has[keys[i]]) { print line[keys[i]]; has[keys[i]] = 1 }
        }
        print
      }
      END {
        if (mode == "append" && (!has["r"] || !has["a"] || !has["b"])) {
          print ""; print mb
          for (i = 1; i <= 3; i++) if (!has[keys[i]]) print line[keys[i]]
          print me
        }
      }' "$src" "$src" >"$out"
  elif [[ "$mode" == "append" ]]; then
    printf '%s\n%s\n%s\n%s\n%s\n' "$MARK_BEGIN" "$LINE_API" "$LINE_REMOTE" "$LINE_BREW" "$MARK_END" >"$out"
  else
    : >"$out"
  fi
}

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/intelbrew.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT

is_target() {
  local t
  for t in ${targets[@]+"${targets[@]}"}; do [[ "$1" == "$t" ]] && return 0; done
  return 1
}

profile_changes=()   # files whose content would change
plan_profiles() {
  local f d mode i=0 id seen_ids=" " ordered=()
  profile_changes=()
  # Targets first, so that when two names share one file the name planned is a target.
  for f in "${scan_files[@]}"; do is_target "$f" && ordered+=("$f"); done
  for f in "${scan_files[@]}"; do is_target "$f" || ordered+=("$f"); done
  for f in "${ordered[@]}"; do
    mode=keep
    is_target "$f" && mode=append
    [[ -e "$f" || "$mode" == "append" ]] || continue
    # Two names for one file (~/.zprofile -> ~/.zshenv, a hard link): plan it once, or
    # the second rewrite, written through the link, undoes the first.
    if [[ -e "$f" ]]; then
      id="$("$STAT" -L -f '%d:%i' "$f" 2>/dev/null || true)"
      if [[ -n "$id" ]]; then
        [[ "$seen_ids" != *" $id "* ]] || continue
        seen_ids="$seen_ids$id "
      fi
    fi
    i=$((i + 1))
    rewrite_profile "$f" "$tmpdir/profile.$i" "$mode"
    if [[ ! -e "$f" ]] || ! cmp -s "$f" "$tmpdir/profile.$i"; then
      profile_changes+=("$f" "$tmpdir/profile.$i")
      # Found out now, not after the clone and the downloads: a startup file we can't
      # write (root-owned, mode 444, a read-only symlink target), or no room for its backup.
      d="${f%/*}"
      if [[ -e "$f" ]]; then
        [[ -w "$f" && -w "$d" ]] && continue
      else
        while [[ ! -d "$d" && "$d" == */* ]]; do d="${d%/*}"; done   # first ancestor that exists
        [[ -w "${d:-/}" ]] && continue
      fi
      die "Can't write $f (or, for an existing file, its backup next to it). Fix its permissions, or add these three lines to your shell's startup file yourself, then run this again. Nothing was changed.
$LINE_API
$LINE_REMOTE
$LINE_BREW"
    fi
  done
  return 0
}

apply_profiles() {
  local idx f new
  (( ${#profile_changes[@]} > 0 )) || return 0
  for ((idx = 0; idx < ${#profile_changes[@]}; idx += 2)); do
    f="${profile_changes[idx]}"; new="${profile_changes[idx + 1]}"
    if [[ -e "$f" ]]; then
      run cp -p "$f" "$f.intelbrew-backup-$STAMP"
      printf '+ rewrite %s\n' "$f"
      cat "$new" >"$f"     # in place: keeps permissions, owner and symlinks
    else
      [[ -d "${f%/*}" ]] || run mkdir -p "${f%/*}"   # fish's conf.d may not exist yet
      printf '+ create %s\n' "$f"
      cat "$new" >"$f"
    fi
  done
}

show_profile_plan() {
  local idx f
  for ((idx = 0; idx < ${#profile_changes[@]}; idx += 2)); do
    f="${profile_changes[idx]}"
    if [[ -e "$f" ]]; then
      printf '  edit %s (backup: %s.intelbrew-backup-%s):\n' "$f" "$f" "$STAMP"
      # -U0: only the changed lines, never neighbouring ones (which may hold tokens).
      diff -U0 "$f" "${profile_changes[idx + 1]}" | sed -n '3,$p' | sed 's/^/      /' || true
    else
      printf '  create %s with:\n' "$f"
      sed 's/^/      /' "${profile_changes[idx + 1]}"
    fi
  done
}

# ---- 3. what brew/core needs ---------------------------------------------------
export HOMEBREW_NO_INSTALL_FROM_API=1
export HOMEBREW_CORE_GIT_REMOTE="$CORE_GIT_REMOTE"

is_unborn_clone() {  # is $1 a clone that never got anything: readable .git, no refs, nothing in its tree?
  # Positive evidence only. A HEAD that does not resolve can also be a corrupt ref, an
  # orphan branch or git refusing another user's repo ("dubious ownership"); none of
  # those may be "repaired" or removed.
  local refs st
  [[ -d "$1/.git" ]] && git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || return 1
  refs="$(git -C "$1" for-each-ref --count=1 2>/dev/null)" || return 1
  st="$(git -C "$1" status --porcelain 2>/dev/null)" || return 1
  [[ -z "$refs" && -z "$st" ]]
}
origin_of() {  # origin URL of git repo $1, as `git remote get-url origin` prints it
  git -C "$1" remote get-url origin 2>/dev/null \
    || git -C "$1" config --get remote.origin.url 2>/dev/null || true
}
# Set in a repo while this installer's own `checkout --force` runs on it. If that was
# interrupted (Ctrl-C), the half-written tree must not read as the user's uncommitted work
# on the re-run: the same checkout --force will finish it.
mid_switch() { [[ "$(git -C "$1" config --local --get intelbrew.switching 2>/dev/null || true)" == true ]]; }
is_core_origin() {  # does repo $1 fetch from the fork?
  # get-url applies the user's url.insteadOf rewrites; the configured value is what
  # brew itself compares (cmd/update.sh), so either spelling of the fork counts.
  [[ "$(normalize_url "$(origin_of "$1")")" == "$CORE_GIT_REMOTE" ||
     "$(normalize_url "$(git -C "$1" config --get remote.origin.url 2>/dev/null || true)")" == "$CORE_GIT_REMOTE" ]]
}

mode=""
nothing_changed="Nothing was changed."   # until the [U] uninstall below has run
# A symlink left pointing nowhere (Homebrew/ removed by hand) isn't -e, so without this
# it would only surface as `ln -s` failing after the sudo mkdir and the clone.
if [[ -L "$BREW" && ! -e "$BREW" ]]; then
  die "$BREW is a broken symlink (to $(readlink "$BREW")), left from an earlier Homebrew. Remove it (rm \"$BREW\"), then run this again. Nothing was changed."
fi
# An EMPTY $REPOSITORY with no brew is what a clone that failed or was interrupted
# (network drop, Ctrl-C) leaves behind: the install creates the directory before cloning
# into it. Treat it as absent, so a re-run recovers instead of refusing as "partial".
repo_empty=0
if [[ -d "$REPOSITORY" && ! -L "$REPOSITORY" && ! -e "$BREW" && ! -L "$BREW" &&
      -z "$(ls -A "$REPOSITORY" 2>/dev/null)" ]]; then
  repo_empty=1
fi
if [[ -e "$BREW" || ( -e "$REPOSITORY" && "$repo_empty" == 0 ) ]]; then
  if ! [[ -x "$BREW" && -d "$REPOSITORY/.git" ]]; then
    # What an install killed after its clone leaves (SIGKILL, power loss: a Ctrl-C'd
    # clone is cleaned up by git, see repo_empty above). Name the exact next step.
    if [[ ! -e "$BREW" && ! -L "$BREW" && -d "$REPOSITORY/.git" && -x "$REPOSITORY/bin/brew" ]] &&
       git -C "$REPOSITORY" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then
      die "Found Homebrew in $REPOSITORY but no $BREW: an earlier install stopped just before linking it. Run:  ln -s ../Homebrew/bin/brew \"$BREW\"  then run this again. Nothing was changed."
    elif [[ ! -e "$BREW" && ! -L "$BREW" ]] && is_unborn_clone "$REPOSITORY"; then
      die "$REPOSITORY holds an unfinished download of Homebrew/brew (no commits yet) from an earlier install that was interrupted. Remove it (only that .git; the empty folder is reused):  rm -rf \"$REPOSITORY/.git\"  then run this again. Nothing was changed."
    fi
    die "Found a partial Homebrew ($BREW or $REPOSITORY missing or not a git checkout). Fix or remove it yourself, then run this again."
  fi
  mode=existing
  # Homebrew belonging to another user: git refuses its repositories ("dubious
  # ownership"), every probe below would fail silently and the plan would state wrong
  # facts. Stop before any of that.
  repo_owner="$("$STAT" -f %Su "$REPOSITORY" 2>/dev/null || true)"
  me="$(id -un)"
  if [[ -n "$repo_owner" && "$repo_owner" != "$me" ]]; then
    if [[ "$repo_owner" == root ]]; then
      die "The Homebrew at $PREFIX is owned by root, which Homebrew doesn't support. To take it over as $me, run: sudo chown -R \"$me:admin\" \"$REPOSITORY\" (this installer never does that itself), then run this installer again. Nothing was changed."
    fi
    die "The Homebrew at $PREFIX belongs to user $repo_owner, and you are $me. Run the installer as $repo_owner, or, as an administrator, see https://github.com/d4rkwyng/intelbrew/blob/main/docs/installer.md#several-users-on-one-mac. Nothing was changed."
  fi
  # Tell the user what is already there, and let them switch it in place,
  # uninstall it first, or stop. Uninstalling is never done unattended.
  existing_version="$("$BREW" --version 2>/dev/null | head -1 || true)"
  existing_core="$("$BREW" --repository homebrew/core 2>/dev/null || true)"
  if [[ -d "$existing_core/.git" ]]; then
    existing_source="homebrew/core tap, origin $(git -C "$existing_core" config --get remote.origin.url || echo '?')"
  else
    existing_source="API mode (no local homebrew/core tap)"
  fi
  existing_count="$("$BREW" list --formula 2>/dev/null | wc -l | tr -d ' ' || true)"
  say "Found an existing Homebrew at $PREFIX:"
  printf '    %s\n    formulae from: %s\n    installed formulae: %s\n' \
    "${existing_version:-unknown version}" "$existing_source" "${existing_count:-?}"
  if [[ "$ASSUME_YES" == "1" ]]; then
    say "--yes given: checking it and switching whatever is not yet Intelbrew, in place (installed packages are kept)."
  else
    cat >&4 <<'EOF'
  [S] Switch it to Intelbrew in place (default). Installed packages are kept as
      they are; new installs and upgrades use Intelbrew bottles where there is one.
  [U] Uninstall it first with Homebrew's official uninstaller, then install fresh.
      This removes every installed formula and cask.
  [Q] Quit without changing anything.
EOF
    ask 'Choose S, U or Q [S]: '
    case "${answer:-S}" in
      [Ss]*) ;;
      [Uu]*)
        confirm "Uninstall the Homebrew at $PREFIX and every package it installed?" \
          || die "Not confirmed. Nothing was changed."
        # Uninstalling cannot be undone: make sure both forks are reachable first, so a
        # proxy or outage doesn't leave the user with no Homebrew at all.
        GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$BREW_GIT_REMOTE" >/dev/null 2>&1 \
          || die "Could not reach $BREW_GIT_REMOTE, so the old Homebrew was NOT uninstalled. Check your network or proxy, then run this again. Nothing was changed."
        GIT_TERMINAL_PROMPT=0 git ls-remote --heads "$CORE_GIT_REMOTE" >/dev/null 2>&1 \
          || die "Could not reach $CORE_GIT_REMOTE, so the old Homebrew was NOT uninstalled. Check your network or proxy, then run this again. Nothing was changed."
        uninstaller="$tmpdir/uninstall.sh"   # removed by the EXIT trap on every path
        run curl -fsSL -o "$uninstaller" https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh \
          || die "Could not download Homebrew's uninstaller. Check your network, then run this again. Nothing was changed."
        # Interactive: Homebrew's uninstaller asks for its own confirmation, and exits 1
        # (abort) if that is declined, so a non-zero exit is not necessarily a failure.
        /bin/bash "$uninstaller" --path "$PREFIX" <&3 \
          || die "Homebrew's uninstaller stopped (declined at its prompt, or it failed; see its output above). Run this again when you are ready."
        hash -r
        [[ ! -e "$BREW" && ! -L "$BREW" ]] || die "$BREW is still there after uninstalling. Remove it, then run this again."
        if [[ -e "$REPOSITORY" ]]; then
          warn "$REPOSITORY is still there after uninstalling; moving it aside."
          run sudo mv "$REPOSITORY" "$REPOSITORY.intelbrew-old-$STAMP"
        fi
        nothing_changed="The old Homebrew at $PREFIX WAS uninstalled; nothing else was changed."
        mode=fresh
        ;;
      *) die "Quit. Nothing was changed." ;;
    esac
  fi
else
  other="$(command -v brew 2>/dev/null || true)"
  [[ -z "$other" ]] || die "Found brew at $other, outside $PREFIX. Intelbrew's bottles only work in $PREFIX; this installer won't touch that install. Take it off your PATH (or uninstall it), then run this again. Nothing was changed."
  mode=fresh
fi

core=""
core_branch=""
core_action=none   # none | tap | switch | repair
if [[ "$mode" == "existing" ]]; then
  core="$("$BREW" --repository homebrew/core)"
  if [[ ! -e "$core" ]]; then
    core_action=tap
  elif [[ ! -d "$core/.git" ]]; then
    die "$core exists but is not a git checkout. Move it aside, then run this again."
  elif ! git -C "$core" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then
    # An interrupted `brew tap homebrew/core` (Ctrl-C, kill, power loss) leaves a .git
    # with its origin set and no commit. brew then finds no formulae, and brew update
    # says "Already up-to-date". Finish it the way a switch does: fetch, check out main.
    is_unborn_clone "$core" \
      || die "git cannot read the current commit of $core ($(git -C "$core" rev-parse --verify 'HEAD^{commit}' 2>&1 | head -1)). Fix that, then run this again. Nothing was changed."
    current="$(git -C "$core" config --get remote.origin.url 2>/dev/null || true)"
    core_action=repair
  else
    # Checked even when the profile settings are already right: the env vars alone
    # don't move an existing tap (only `brew update` does, and only with them set),
    # so a core origin left on an old remote must be switched explicitly here.
    current="$(git -C "$core" config --get remote.origin.url || origin_of "$core")"
    # The right origin is not enough: Intelbrew's bottle blocks are only on the fork's
    # main. A tap left on another branch (the builder's intelbrew-staging carries
    # upstream's arm64-only bottle blocks) or a detached HEAD keeps old formulae, and
    # brew update leaves it there, so brew silently builds from source.
    core_branch="$(git -C "$core" symbolic-ref -q --short HEAD 2>/dev/null || echo "(detached HEAD)")"
    if ! is_core_origin "$core" || [[ "$core_branch" != main ]]; then
      # A failing `git status` prints nothing; that must not read as "clean".
      st="$(git -C "$core" status --porcelain 2>"$tmpdir/core-status.err")" \
        || die "git status failed in $core ($(head -1 "$tmpdir/core-status.err" 2>/dev/null)). Fix that, then run this again. Nothing was changed."
      [[ -z "$st" ]] || mid_switch "$core" \
        || die "$core has uncommitted changes. Commit, stash or discard them, then run this again. Nothing was changed."
      core_action=switch
    fi
    # cmd/update.sh refuses (odie) to update a shallow homebrew-core, so switching one
    # would end in a failed `brew update` after the profile was already rewritten.
    # Same test as brew's shallow_repository(). Unshallowing is a large download that
    # brew deliberately leaves to the user, so this does too.
    if [[ "$(git -C "$core" rev-parse --is-shallow-repository 2>/dev/null || true)" == "true" ]]; then
      die "$core is a shallow clone, and brew update refuses to update a shallow homebrew-core. First run: git -C \"$core\" fetch --unshallow (a large one-time download), then run this again. Nothing was changed."
    fi
  fi
else
  core="$REPOSITORY/Library/Taps/homebrew/homebrew-core"
  core_action=tap
fi

# ---- 3b. Homebrew/brew itself: the Intelbrew brew fork ---------------------------
# d4rkwyng/brew is the EXPECTED Homebrew/brew remote. Upstream, any other fork, or no
# origin at all is switched to it as a normal planned change (shown in the plan and
# confirmed with the rest). The fork carries its own N.N.N tags: upstream release X
# merged with the Intelbrew patch (it is kept up to date by merges, never rebases).
export HOMEBREW_BREW_GIT_REMOTE="$BREW_GIT_REMOTE"

stable_tags() {  # stdin: `git ls-remote --tags` or `git tag --list`; stdout: N.N.N, oldest first
  sed -n -E 's#^.*refs/tags/##; s#\^\{\}$##; /^[0-9]+\.[0-9]+\.[0-9]+$/p' \
    | sort -u -t. -k1,1n -k2,2n -k3,3n
}
version_gt() {  # version_gt A B: is N.N.N A newer than B?
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" == "$1" ]]
}

fork_lsr="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$BREW_GIT_REMOTE" 2>"$tmpdir/fork-lsr.err" || true)"
fork_tag="$(stable_tags <<<"$fork_lsr" | tail -1)"
fork_tag_sha=""
if [[ -n "$fork_tag" ]]; then
  # Peeled commit for an annotated tag ("<sha>\trefs/tags/X^{}"), else the tag's own line.
  fork_tag_sha="$(awk -v t="refs/tags/$fork_tag" '$2 == t "^{}" { p = $1 } $2 == t { l = $1 } END { print (p != "" ? p : l) }' <<<"$fork_lsr")"
  # Lag check, lightweight: tag names only. The sync workflow keeps the fork at most one
  # release behind; more than that means it is stuck (e.g. a merge conflict).
  up_tags="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags "$UPSTREAM_BREW_URL" 2>/dev/null | stable_tags || true)"
  if [[ -z "$up_tags" ]]; then
    warn "Could not read upstream Homebrew/brew's release tags ($UPSTREAM_BREW_URL), so the fork's lag was not checked."
  else
    up_newest="$(tail -1 <<<"$up_tags")"
    behind=0
    while IFS= read -r t; do
      if version_gt "$t" "$fork_tag"; then behind=$((behind + 1)); fi
    done <<<"$up_tags"
    if (( behind > 1 )); then
      warn "The Intelbrew brew fork's newest release is $fork_tag, $behind releases behind upstream Homebrew $up_newest. You will get brew $fork_tag until it catches up; please report this at https://github.com/d4rkwyng/intelbrew/issues."
    fi
  fi
fi

brew_action=none   # none | clone | switch | checkout
brew_repo="$REPOSITORY"
brew_origin=""
stale_tags=()      # local N.N.N tags newer than the fork's newest: upstream's, unpatched
if [[ "$mode" == "existing" ]]; then
  brew_repo="$("$BREW" --repository 2>/dev/null || true)"
  [[ -d "$brew_repo/.git" ]] || brew_repo="$REPOSITORY"
  brew_origin="$(git -C "$brew_repo" config --get remote.origin.url 2>/dev/null || true)"
  if ! is_brew_fork "$brew_origin" && ! is_brew_fork "$(origin_of "$brew_repo")"; then
    brew_action=switch
  fi
  if [[ -n "$fork_tag" ]]; then
    while IFS= read -r t; do
      if [[ -n "$t" ]] && version_gt "$t" "$fork_tag"; then stale_tags+=("$t"); fi
    done < <(git -C "$brew_repo" tag --list 2>/dev/null | stable_tags)
    # Developer mode: brew update itself moves HEAD to the fork's default branch (see the
    # header), so HEAD there is intended, not a reason to check out the tag again on every run.
    head_sha="$(git -C "$brew_repo" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null || true)"
    on_dev_head=0
    if [[ -n "${HOMEBREW_DEVELOPER:-}" && -n "$head_sha" ]] &&
       [[ "$head_sha" == "$(git -C "$brew_repo" rev-parse -q --verify 'refs/remotes/origin/HEAD^{commit}' 2>/dev/null || true)" ]]; then
      on_dev_head=1
    fi
    if [[ "$brew_action" == none ]] &&
       { { [[ "$head_sha" != "$fork_tag_sha" ]] && (( on_dev_head == 0 )); } ||
         (( ${#stale_tags[@]} > 0 )); }; then
      brew_action=checkout
    fi
  fi
  if [[ "$brew_action" != none ]]; then
    [[ -n "$fork_tag" ]] \
      || die "Could not read release tags from $BREW_GIT_REMOTE ($(head -1 "$tmpdir/fork-lsr.err" 2>/dev/null)). Check your network, then run this again. Nothing was changed."
    st="$(git -C "$brew_repo" status --porcelain --untracked-files=no 2>"$tmpdir/brew-status.err")" \
      || die "git status failed in $brew_repo ($(head -1 "$tmpdir/brew-status.err" 2>/dev/null)). Fix that, then run this again. Nothing was changed."
    [[ -z "$st" ]] || mid_switch "$brew_repo" \
      || die "$brew_repo (Homebrew/brew) has uncommitted changes. Commit, stash or discard them, then run this again. Nothing was changed."
  elif [[ -z "$fork_tag" ]]; then
    warn "Could not read release tags from $BREW_GIT_REMOTE; leaving Homebrew/brew as it is."
  fi
else
  [[ -n "$fork_tag" ]] \
    || die "Could not read release tags from $BREW_GIT_REMOTE ($(head -1 "$tmpdir/fork-lsr.err" 2>/dev/null)). Check your network, then run this again. $nothing_changed"
  brew_action=clone
fi

plan_profiles

# git runs auto maintenance (`git maintenance run --auto --detach`) after a fetch, and the
# detached process inherits brew update's lock file descriptor, so the NEXT `brew update`
# fails with "Another brew update process is already running". Setting autoDetach to false
# in the repo runs it in the foreground instead. (maintenance.autoDetach falls back to
# gc.autoDetach; old git ignores unknown keys.) bin/brew filters the environment, so
# GIT_CONFIG_* can't do this; repo config does.
detach_off() {  # detach_off <repo>: are both keys already false in the repo's own config?
  [[ "$(git -C "$1" config --local --get maintenance.autoDetach 2>/dev/null || true)" == false &&
     "$(git -C "$1" config --local --get gc.autoDetach 2>/dev/null || true)" == false ]]
}
set_detach_off() {
  run git -C "$1" config maintenance.autoDetach false
  run git -C "$1" config gc.autoDetach false
}
fix_brew=0; fix_core=0
if [[ "$mode" == "fresh" ]]; then fix_brew=1
elif [[ -d "$brew_repo/.git" ]] && ! detach_off "$brew_repo"; then fix_brew=1
fi
if [[ "$core_action" != none ]]; then fix_core=1
elif [[ -d "$core/.git" ]] && ! detach_off "$core"; then fix_core=1
fi

# ---- 3c. optional: homebrew/cask ---------------------------------------------------
# In git mode `brew install --cask X` finds nothing until homebrew/cask is tapped (a full
# clone of upstream Homebrew/homebrew-cask). Optional: whenever it isn't tapped, asked
# before the plan (or on a Mac already set up), default Yes; --casks / INTELBREW_CASKS=1
# taps it without asking, --no-casks / INTELBREW_CASKS=0 skips it without asking, and
# --yes alone never taps it (--yes only makes the required changes).
CASK_SIZE="about 620 MB"
cask_dir() { printf '%s/homebrew-cask' "$(dirname "$core")"; }
cask_hint() { say "Casks (brew install --cask) are not enabled; to add them, run this again with --casks ($CASK_SIZE)."; }
ask_casks() {  # the cask question: 0 = tap. Enter means Yes; no answer (input closed) means No.
  local rule l
  if [[ "$ASSUME_YES" == "1" ]]; then
    printf 'Enable casks? (no: --yes only makes the required changes)\n'
    cask_hint; return 1
  fi
  rule="+$(printf '%60s' '' | tr ' ' '=')+"
  {
    printf '\n%s\n' "$rule"
    for l in "Casks are OFF: apps installed with brew install --cask" \
             "(Chrome, VS Code, ...) won't be found, and brew upgrade" \
             "won't see new versions of apps you already have."; do
      printf '| %-58s |\n' "$l"
    done
    printf '%s\n' "$rule"
  } >&4
  while :; do
    ask "Enable casks? One-time download, $CASK_SIZE. [Y/n]: "
    if [[ -z "$answer" ]] && (( ask_eof )); then
      printf '\n' >&4
      say "No answer (input closed): casks not enabled."
      break
    fi
    case "$(lower "$answer")" in
      ""|y|yes) return 0 ;;
      n|no) break ;;
      *) (( ask_eof == 0 )) || break
         printf 'Please answer y or n.\n' >&4 ;;
    esac
  done
  cask_hint; return 1
}
tap_casks() {  # Optional: a failure is reported but doesn't undo or stop anything else.
  say "One-time download: homebrew/cask is $CASK_SIZE."
  if run "$BREW" tap homebrew/cask && [[ -d "$(cask_dir)/.git" ]]; then
    say "Casks enabled: homebrew/cask is tapped at $(cask_dir)."
    set_detach_off "$(cask_dir)"   # right after the tap: a later brew update fetches here too
  else
    warn "brew tap homebrew/cask failed (see above). Everything else continues; to retry later, run: brew tap homebrew/cask"
  fi
}
cask_tapped=0
[[ ! -d "$(cask_dir)/.git" ]] || cask_tapped=1
# brew update refuses a shallow homebrew-cask just as it does a shallow core; stop now,
# before anything is changed, not at the final brew update.
if (( cask_tapped == 1 )) && [[ "$(git -C "$(cask_dir)" rev-parse --is-shallow-repository 2>/dev/null || true)" == "true" ]]; then
  die "$(cask_dir) is a shallow clone, and brew update refuses to update a shallow homebrew-cask. First run: git -C \"$(cask_dir)\" fetch --unshallow (or remove it with: brew untap homebrew/cask), then run this again. Nothing was changed."
fi
fix_cask=0   # an already-tapped homebrew/cask without the autoDetach settings
if (( cask_tapped == 1 )) && ! detach_off "$(cask_dir)"; then fix_cask=1; fi
cask_action=none   # none | tap | ask | declined
if (( cask_tapped == 0 )); then
  case "$WANT_CASKS" in
    1) cask_action=tap ;;
    0) cask_action=declined ;;
    *) cask_action=ask ;;
  esac
fi

# ---- 4. plan ---------------------------------------------------------------------
dirs=(Homebrew bin etc include lib sbin share opt var Cellar Caskroom Frameworks
      share/zsh share/zsh/site-functions var/homebrew var/homebrew/linked)
# Existing subdirectories brew needs to write to (Keg.must_be_writable_directories in
# Homebrew/brew, keg.rb), e.g. left behind by someone else's uninstall. They are not
# created here, only chowned when they exist and aren't writable.
extra_dirs=(etc/bash_completion.d lib/cps lib/pkgconfig share/aclocal share/doc share/info
            share/locale share/man share/man/man1 share/man/man2 share/man/man3
            share/man/man4 share/man/man5 share/man/man6 share/man/man7 share/man/man8
            share/cps share/fish share/fish/vendor_completions.d
            share/fish/vendor_functions.d share/pwsh share/pwsh/completions var/log libexec)
missing=()
unwritable=()
if [[ "$mode" == "fresh" ]]; then
  for d in "${dirs[@]}"; do
    if [[ ! -e "$PREFIX/$d" ]]; then missing+=("$PREFIX/$d")
    elif [[ ! -w "$PREFIX/$d" ]]; then unwritable+=("$PREFIX/$d")
    fi
  done
  real_prefix="$(cd -P "$PREFIX" 2>/dev/null && pwd -P || printf '%s' "$PREFIX")"
  # lib/python*/site-packages: brew's doctor checks them too.
  for d in "${extra_dirs[@]}" "$PREFIX"/lib/python*/site-packages; do
    d="${d#"$PREFIX"/}"
    [[ -d "$PREFIX/$d" && ! -L "$PREFIX/$d" && ! -w "$PREFIX/$d" ]] || continue
    # An ancestor symlink (share/man -> elsewhere) must not lead the chown outside the
    # prefix: only paths whose physical location is still under the physical prefix.
    if real_d="$(cd -P "$PREFIX/$d" 2>/dev/null && pwd -P)"; then
      [[ "$real_d" == "$real_prefix"/* ]] || continue
    else
      # Can't be entered (mode 700 or 000, owned by someone else: umask 077 leftovers),
      # so its physical path is unknown. List it only if no component under the prefix
      # is a symlink, i.e. it is physically where it looks.
      p="$PREFIX"; symlinked=0
      IFS=/ read -ra comps <<<"$d"
      for c in "${comps[@]}"; do p="$p/$c"; [[ ! -L "$p" ]] || symlinked=1; done
      (( symlinked == 0 )) || continue
    fi
    unwritable+=("$PREFIX/$d")
  done
  # Other directories under the Homebrew dirs that this user can't write (leftovers of
  # someone else's install, e.g. etc/openssl@4): NOT changed, since other software may
  # live in /usr/local. Reported in the plan with the command that fixes Homebrew's own.
  # Only the topmost unwritable directory of a subtree is reported (find lists a parent
  # before its children), and Cellar/Caskroom only to depth 1 (the kegs), so a big Cellar
  # costs one test per keg, not one per file.
  foreign_dirs=()
  for t in etc lib share var opt include bin sbin Cellar Caskroom Frameworks; do
    [[ -d "$PREFIX/$t" && ! -L "$PREFIX/$t" ]] || continue
    scan_depth=3
    case "$t" in Cellar|Caskroom) scan_depth=1 ;; esac
    pruned=""
    while IFS= read -r -d '' d; do
      [[ -z "$pruned" || "$d" != "$pruned"* ]] || continue
      [[ ! -L "$d" && ! -w "$d" ]] || continue
      known=0
      for u in ${unwritable[@]+"${unwritable[@]}"}; do [[ "$u" != "$d" ]] || known=1; done
      (( known )) && continue
      foreign_dirs+=("$d"); pruned="$d/"
    done < <(find "$PREFIX/$t" -xdev -maxdepth "$scan_depth" -type d -print0 2>/dev/null)
  done
  # Who owns them: another (non-root) user's leftovers can be taken over with chown; root's
  # may belong to other software; yours only lack the write bit.
  foreign_other=(); foreign_root=(); foreign_mine=()
  me_name="$(id -un)"
  for d in ${foreign_dirs[@]+"${foreign_dirs[@]}"}; do
    o="$("$STAT" -f %Su "$d" 2>/dev/null || true)"
    case "$o" in
      root) foreign_root+=("$d") ;;
      "$me_name"|"") foreign_mine+=("$d") ;;
      *) foreign_other+=("$d") ;;
    esac
  done
  # sudo is needed to create under an unwritable prefix, or to chown anything. Say so
  # now if this user isn't an administrator, instead of a bare "sudo: a password is
  # required" after the plan was accepted.
  if { (( ${#missing[@]} > 0 )) && [[ ! -w "$PREFIX" ]]; } || (( ${#unwritable[@]} > 0 )); then
    # dsmemberutil asks the directory service; `id -Gn` can truncate long group lists, so
    # it is only the fallback.
    not_admin=0
    if command -v dsmemberutil >/dev/null 2>&1 &&
       admin_answer="$(dsmemberutil checkmembership -U "$(id -un)" -G admin 2>/dev/null)" &&
       [[ -n "$admin_answer" ]]; then
      [[ "$admin_answer" == *"is a member of the group"* ]] || not_admin=1
    elif groups_of_me="$(id -Gn 2>/dev/null)" && [[ " $groups_of_me " != *" admin "* ]]; then
      not_admin=1
    fi
    if (( not_admin )); then
      die "This needs sudo (to create or take ownership of directories under $PREFIX), and $(id -un) is not an administrator of this Mac. Run the installer as an administrator account instead, or ask one to run it. Nothing was changed."
    fi
  fi
fi

# Installed formulae the fork can't serve as-is. Needs homebrew/core on the fork,
# so it runs only after the tap/switch. Read-only.
#   brew info --json=v2 --installed -> {"formulae": [Formula#to_hash...]} (formula.rb):
#     "tap", "versions" {"stable"}, "revision", "installed" [{"version"} = keg
#     PkgVersion, sorted oldest first], "bottle" {"stable" {"files" {<tag>: ...}}}.
report_installed() {
  local json="$tmpdir/installed.json" tsv="$tmpdir/installed.tsv" names n
  if ! "$BREW" info --json=v2 --installed >"$json" 2>"$tmpdir/info.err"; then
    warn "Could not list installed formulae (brew info --json=v2 --installed failed): $(head -3 "$tmpdir/info.err")"
    return 0
  fi
  if ! /usr/bin/python3 -I - "$json" "$macos_major" >"$tsv" 2>"$tmpdir/py.err" <<'PY'
import json, re, sys

data = json.load(open(sys.argv[1]))
major = int(sys.argv[2])
# Intel tags brew can pour here: this macOS, :all, or an older macOS on the same
# arch (extend/os/mac/utils/bottles.rb, find_older_compatible_tag). macos_version.rb:
RELEASES = {"golden_gate": 27, "tahoe": 26, "sequoia": 15, "sonoma": 14,
            "ventura": 13, "monterey": 12, "big_sur": 11, "catalina": 10.15,
            "mojave": 10.14, "high_sierra": 10.13, "sierra": 10.12, "el_capitan": 10.11}
PRE = {"alpha", "beta", "rc", "pre", "preview", "dev", "a", "b"}

def tokens(v):
    return [(1, int(t)) if t.isdigit() else (0, t.lower())
            for t in re.findall(r"\d+|[A-Za-z]+", v)]

def vcmp(a, b):
    # Approximates brew's Version#<=>: numeric parts compare as numbers, missing
    # parts as 0, and a pre-release word (rc, beta...) sorts before "nothing" while
    # any other letter suffix (1.1.1w) sorts after it.
    ta, tb = tokens(a), tokens(b)
    for i in range(max(len(ta), len(tb))):
        x = ta[i] if i < len(ta) else None
        y = tb[i] if i < len(tb) else None
        if x == y:
            continue
        if x is None:
            x = (1, 0) if y[0] == 1 else ((-1, "") if y[1] not in PRE else (2, ""))
        if y is None:
            y = (1, 0) if x[0] == 1 else ((-1, "") if x[1] not in PRE else (2, ""))
        if x != y:
            return -1 if x < y else 1
    return 0

def pkg_cmp(a, b):  # PkgVersion: "<version>_<revision>"
    ma = re.match(r"^(.+?)(?:_(\d+))?$", a)
    mb = re.match(r"^(.+?)(?:_(\d+))?$", b)
    c = vcmp(ma.group(1), mb.group(1))
    return c or (int(ma.group(2) or 0) > int(mb.group(2) or 0)) - (int(ma.group(2) or 0) < int(mb.group(2) or 0))

for f in sorted(data.get("formulae", []), key=lambda f: f["name"]):
    if f.get("tap") != "homebrew/core":
        continue
    stable = (f.get("versions") or {}).get("stable")
    kegs = [k["version"] for k in f.get("installed", []) if not k["version"].startswith("HEAD")]
    if stable and kegs:
        fork = stable + ("_%d" % f["revision"] if f.get("revision") else "")
        newest = kegs[0]
        for k in kegs[1:]:
            if pkg_cmp(k, newest) > 0:
                newest = k
        if pkg_cmp(newest, fork) > 0:
            print("N\t%s\t%s\t%s" % (f["name"], newest, fork))
    files = ((f.get("bottle") or {}).get("stable") or {}).get("files") or {}
    if not any(t == "all" or (t in RELEASES and RELEASES[t] <= major) for t in files):
        print("B\t%s" % f["name"])
PY
  then
    warn "Could not check installed formulae against Intelbrew: $(tail -1 "$tmpdir/py.err")"
    return 0
  fi
  n="$(grep -c '^N' "$tsv" || true)"
  if (( n > 0 )); then
    printf '\n'
    warn "$n installed formula(e) are NEWER than Intelbrew's version (installed from Homebrew's API before switching):"
    awk -F'\t' '$1 == "N" { printf "    %s %s (Intelbrew has %s)\n", $2, $3, $4 }' "$tsv" >&2
    printf '  These stay as they are (brew won'"'"'t downgrade) until Intelbrew catches up;\n  a reinstall would use the older fork version.\n' >&2
  fi
  n="$(grep -c '^B' "$tsv" || true)"
  if (( n > 0 )); then
    names="$(awk -F'\t' '$1 == "B" { printf "%s ", $2 }' "$tsv")"
    printf '\n'
    say "$n installed formula(e) have no Intelbrew bottle for macOS $macos_major on Intel; these will build from source on upgrade/reinstall:"
    printf '%s\n' "${names% }" | fold -s -w 72 | sed 's/^/    /'
  fi
  return 0
}

# The loud closing note. Open windows (and the shell that started this installer)
# keep their old environment until restarted.
action_box() {
  local lines=() rule l
  lines+=("ACTION NEEDED")
  lines+=("")
  lines+=("Terminal windows that were already open, INCLUDING THIS ONE, still have")
  lines+=("the OLD settings: brew run from them does not use Intelbrew.")
  if [[ -n "$ORIG_CORE_REMOTE" && "$(normalize_url "$ORIG_CORE_REMOTE")" != "$CORE_GIT_REMOTE" ]]; then
    lines+=("" "This terminal has a DIFFERENT HOMEBREW_CORE_GIT_REMOTE:" "  $ORIG_CORE_REMOTE")
  elif [[ -z "$ORIG_CORE_REMOTE" ]]; then
    lines+=("" "This terminal does not have HOMEBREW_CORE_GIT_REMOTE set.")
  fi
  [[ "$ORIG_API" == "1" ]] || lines+=("This terminal does not have HOMEBREW_NO_INSTALL_FROM_API=1.")
  if [[ -n "$ORIG_BREW_REMOTE" ]] && ! is_brew_fork "$ORIG_BREW_REMOTE"; then
    lines+=("This terminal has a DIFFERENT HOMEBREW_BREW_GIT_REMOTE:" "  $ORIG_BREW_REMOTE")
  elif [[ -z "$ORIG_BREW_REMOTE" ]]; then
    lines+=("This terminal does not have HOMEBREW_BREW_GIT_REMOTE set.")
  fi
  lines+=("")
  lines+=("In every open window, run:    exec ${SHELL:-/bin/zsh} -l")
  lines+=("or close it and open a new window. Then check:")
  lines+=("  brew config | grep -E 'GIT_REMOTE|NO_INSTALL_FROM_API'")
  lines+=("Expected output:")
  lines+=("  HOMEBREW_BREW_GIT_REMOTE: $BREW_GIT_REMOTE")
  lines+=("  HOMEBREW_CORE_GIT_REMOTE: $CORE_GIT_REMOTE")
  lines+=("  HOMEBREW_NO_INSTALL_FROM_API: set")
  rule="+$(printf '%76s' '' | tr ' ' '=')+"
  printf '\n%s\n' "$rule"
  for l in "${lines[@]}"; do printf '| %-74s |\n' "$l"; done
  printf '%s\n' "$rule"
}

env_is_current() {  # does the shell that started the installer already have all three?
  [[ "$(normalize_url "$ORIG_CORE_REMOTE")" == "$CORE_GIT_REMOTE" && "$ORIG_API" == "1" ]] &&
    is_brew_fork "$ORIG_BREW_REMOTE"
}

# Intelbrew's bottles are built on Sonoma and link Homebrew's expat. On Sequoia and newer,
# brew fork releases up to 7.0.22 leave expat out (`uses_from_macos "expat", since: :sequoia`),
# so Python and anything using it fail ("Library not loaded: .../libexpat.1.dylib"). Later
# releases install it as a dependency; until one is out, install it here.
need_expat=0
if (( macos_major >= 15 )) && [[ -n "$fork_tag" && ! -e "$PREFIX/opt/expat" ]] && ! version_gt "$fork_tag" 7.0.22; then
  need_expat=1
fi

say "macOS $macos, $arch. Homebrew: $mode install at $PREFIX."
if [[ "$core_action" == "none" && ${#profile_changes[@]} -eq 0 && "$brew_action" == none && "$cask_action" != tap &&
     "$fix_brew" == 0 && "$fix_core" == 0 && "$fix_cask" == 0 ]]; then
  if (( ${#targets[@]} > 0 )); then
    if (( ${#targets[@]} == 1 )); then
      target_text="${targets[0]} has"
    else
      target_text="$(printf '%s and ' "${targets[@]}")"; target_text="${target_text% and } have"
    fi
    say "Already set up: Homebrew/brew comes from $BREW_GIT_REMOTE${fork_tag:+ ($fork_tag)}, homebrew/core from $CORE_GIT_REMOTE, and $target_text all three settings. Nothing to change."
  else
    say "Homebrew/brew already comes from $BREW_GIT_REMOTE and homebrew/core from $CORE_GIT_REMOTE. Nothing to change."
    warn "Unrecognised login shell (${SHELL:-unset}): this installer only sets up zsh, bash and fish, and wrote nothing for it. brew run from it will NOT use Intelbrew until its startup file has:"
    printf '  %s\n  %s\n  %s\n' "$LINE_API" "$LINE_REMOTE" "$LINE_BREW"
  fi
  case "$cask_action" in
    ask)      if ask_casks; then tap_casks; fi ;;
    declined) say "Casks (brew install --cask) are not enabled (--no-casks given)." ;;
  esac
  (( need_expat == 0 )) || say "expat is not installed. On macOS 15 and newer, Python and some other formulae need it; run: brew install expat"
  [[ "$mode" != "existing" ]] || report_installed
  env_is_current || action_box
  exit 0
fi

need_update=0
[[ "$core_action" == "none" && "$brew_action" == none ]] || need_update=1

# Asked before the plan, so the plan shows the answer and "Proceed?" covers it.
if [[ "$cask_action" == ask ]]; then
  if ask_casks; then cask_action=tap; else cask_action=declined; fi
fi

say "Plan:"
if [[ "$mode" == "fresh" ]]; then
  (( ${#missing[@]} == 0 ))    || printf '  create, owned by %s:admin (sudo if %s is not writable): %s\n' "$USER" "$PREFIX" "${missing[*]}"
  (( ${#unwritable[@]} == 0 )) || printf '  change owner to %s:admin, not recursive (sudo): %s\n' "$USER" "${unwritable[*]}"
  if (( ${#foreign_dirs[@]} > 0 )); then
    printf '  WARNING: %d more director%s under %s %s not writable by %s and %s NOT changed by this installer.\n' \
      "${#foreign_dirs[@]}" "$( (( ${#foreign_dirs[@]} == 1 )) && echo y || echo ies)" "$PREFIX" \
      "$( (( ${#foreign_dirs[@]} == 1 )) && echo is || echo are)" "$USER" "$( (( ${#foreign_dirs[@]} == 1 )) && echo is || echo are)"
    printf '  Homebrew installs that write there will fail ("Permission denied") until this is fixed.\n'
    show_dirs() {  # show_dirs <dir>...: at most 10 on the screen, the rest counted
      local n=$# i=0 x
      for x in "$@"; do
        (( i < 10 )) || break
        printf '      %q\n' "$x"; i=$((i + 1))
      done
      (( n <= 10 )) || printf '      and %d more\n' $((n - 10))
    }
    if (( ${#foreign_other[@]} > 0 )); then
      printf '  Owned by another user (likely Homebrew leftovers), %d:\n' "${#foreign_other[@]}"
      show_dirs "${foreign_other[@]}"
      printf '    To fix, if they are Homebrew leftovers (covers all %d):\n      sudo chown -R "%s":admin' "${#foreign_other[@]}" "$USER"
      printf ' %q' "${foreign_other[@]}"; printf '\n'
    fi
    if (( ${#foreign_root[@]} > 0 )); then
      printf '  Owned by root; may belong to other software; check before changing (no command given), %d:\n' "${#foreign_root[@]}"
      show_dirs "${foreign_root[@]}"
    fi
    if (( ${#foreign_mine[@]} > 0 )); then
      printf '  Owned by you but without write permission, %d:\n' "${#foreign_mine[@]}"
      show_dirs "${foreign_mine[@]}"
      printf '    To fix: chmod -R u+w'; printf ' %q' "${foreign_mine[@]}"; printf '\n'
    fi
  fi
  printf '  git clone %s %s\n' "$BREW_GIT_REMOTE" "$REPOSITORY"
  printf '    and check out its newest release tag %s as branch "stable" (as brew update does)\n' "$fork_tag"
  printf '  ln -s ../Homebrew/bin/brew %s\n' "$BREW"
fi
case "$brew_action" in
  switch|checkout)
    printf '  in %s (Homebrew/brew):\n' "$brew_repo"
    if [[ "$brew_action" == switch ]]; then
      if [[ -z "$brew_origin" ]]; then
        printf '    set origin to %s (none set)\n' "$BREW_GIT_REMOTE"
      elif [[ "$(lower "$(normalize_url "$brew_origin")")" == "$(lower "$UPSTREAM_BREW_URL")" ]]; then
        printf '    set origin to %s (was upstream %s)\n' "$BREW_GIT_REMOTE" "$brew_origin"
      else
        printf '    set origin to %s (was a different Homebrew/brew fork: %s)\n' "$BREW_GIT_REMOTE" "$brew_origin"
      fi
    fi
    if (( ${#stale_tags[@]} > 0 )); then
      printf '    delete local tags newer than the fork'"'"'s %s (upstream'"'"'s unpatched copies, which\n' "$fork_tag"
      printf '    brew update would otherwise pick): %s\n' "${stale_tags[*]}"
    fi
    printf '    fetch its tags and check out release tag %s as branch "stable" (as brew update\n' "$fork_tag"
    printf '    does; tracked files are clean, checked above)\n'
    printf '    git remote set-head origin --auto (origin/HEAD follows the fork'"'"'s default branch)\n' ;;
esac
case "$core_action" in
  tap)    printf '  brew tap homebrew/core: full clone of %s (about 1.5 GB)\n' "$CORE_GIT_REMOTE" ;;
  switch) printf '  in %s:\n' "$core"
          if is_core_origin "$core"; then
            printf '    it is on %s, not main: Intelbrew bottles are only on the fork'"'"'s main\n' "$core_branch"
            [[ "$core_branch" == "(detached HEAD)" ]] || printf '    (branch "%s" is kept, not deleted)\n' "$core_branch"
          else
            printf '    set origin to %s (was %s)\n' "$CORE_GIT_REMOTE" "${current:-unset}"
          fi
          printf '    fetch it and check out its main: local branch "main" is reset to origin/main;\n'
          printf '    any local commits on it are discarded (the tree is clean, checked above)\n' ;;
  repair) printf '  in %s: an earlier download was interrupted (no commits yet).\n' "$core"
          is_core_origin "$core" || printf '    set origin to %s (was %s)\n' "$CORE_GIT_REMOTE" "${current:-unset}"
          printf '    fetch %s again (about 1.5 GB) and check out its main\n' "$CORE_GIT_REMOTE" ;;
esac
detach_note='git config maintenance.autoDetach false and gc.autoDetach false (git'"'"'s auto maintenance then runs in the foreground, so it cannot hold the lock of the next brew update)'
(( fix_brew == 0 )) || printf '  in %s: %s\n' "$brew_repo" "$detach_note"
(( fix_core == 0 )) || printf '  in %s: %s\n' "${core:-the homebrew/core tap}" "$detach_note"
{ (( fix_cask == 1 )) || [[ "$cask_action" == tap ]]; } && printf '  in %s: %s\n' "$(cask_dir)" "$detach_note"
case "$cask_action" in
  tap)      printf '  brew tap homebrew/cask: full clone of Homebrew/homebrew-cask (%s), for brew install --cask\n' "$CASK_SIZE" ;;
  declined) printf '  casks: not enabled (brew install --cask needs them; run this again with --casks to add them)\n' ;;
  none)     printf '  casks: homebrew/cask is already tapped (not changed)\n' ;;
esac
if (( ${#targets[@]} > 0 )); then
  show_profile_plan
else
  warn "Unrecognised login shell (${SHELL:-unset}): this installer only sets up zsh, bash and fish, and writes nothing for it. brew run from it will NOT use Intelbrew until you add these three lines to its startup file yourself:"
  printf '  %s\n  %s\n  %s\n' "$LINE_API" "$LINE_REMOTE" "$LINE_BREW"
  (( ${#profile_changes[@]} == 0 )) || show_profile_plan
fi
(( need_update == 0 )) || printf '  brew update\n'
(( need_expat == 0 )) || printf '  brew install expat (a small library that Python and some other formulae need on macOS 15 and newer)\n'
confirm "Proceed?" || die "Stopped. $nothing_changed"

# ---- 5. do it ----------------------------------------------------------------------
if [[ "$mode" == "fresh" ]]; then
  if (( ${#missing[@]} > 0 )); then
    if [[ -w "$PREFIX" ]]; then
      run mkdir -p "${missing[@]}"            # already owned by you; no sudo needed
    else
      run sudo mkdir -p "${missing[@]}"
      run sudo chown "$USER:admin" "${missing[@]}"
      run sudo chmod u+rwx "${missing[@]}"
    fi
  fi
  if (( ${#unwritable[@]} > 0 )); then
    run sudo chown "$USER:admin" "${unwritable[@]}"
    run sudo chmod u+rwx "${unwritable[@]}"
  fi
  # $REPOSITORY was just created empty, so cloning into it is safe.
  # --origin: a global clone.defaultRemoteName would leave no `origin`. core.autocrlf=false
  # (kept in the repo's config, like Homebrew's own installer) keeps bin/brew's line endings LF.
  run git clone --origin origin --config core.autocrlf=false "$BREW_GIT_REMOTE" "$REPOSITORY"
  run git -C "$REPOSITORY" checkout --force -B stable "refs/tags/$fork_tag"
  run ln -s ../Homebrew/bin/brew "$BREW"
fi

verify_brew() {  # origin is the fork and HEAD is its newest release tag
  local url
  url="$(git -C "$brew_repo" config --get remote.origin.url 2>/dev/null || true)"
  is_brew_fork "$url" \
    || die "Homebrew/brew's origin is '$url', not $BREW_GIT_REMOTE. Setup FAILED."
  [[ "$(git -C "$brew_repo" rev-parse -q --verify 'HEAD^{commit}')" == "$(git -C "$brew_repo" rev-parse -q --verify "refs/tags/$fork_tag^{commit}")" ]] \
    || die "Homebrew/brew in $brew_repo is not at the fork's release tag $fork_tag. Setup FAILED."
  say "Verified: Homebrew/brew origin is $url, at release $fork_tag ($(git -C "$brew_repo" rev-parse --short HEAD))."
}
case "$brew_action" in
  clone) verify_brew ;;
  switch|checkout)
    if [[ "$brew_action" == switch ]]; then
      # Like cmd/update.sh: set the URL and fetch refspec in config (works with no origin).
      run git -C "$brew_repo" config remote.origin.url "$BREW_GIT_REMOTE"
      run git -C "$brew_repo" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
    fi
    # --force: the fork's tag X replaces a local upstream tag X (same as brew update).
    run git -C "$brew_repo" fetch --force --tags origin
    # A stock clone keeps origin/HEAD -> origin/main, but the fork's `main` is a stale
    # mirror: its default branch is `intelbrew`. Without this, developer-mode
    # `brew update` follows the stale one. Offline or refused: not worth failing for.
    # Not `run ... || warn`: under bash 3.2 set -e can stay active inside a function
    # called on the left of ||, aborting at the failure instead of warning.
    printf '+ git -C %s remote set-head origin --auto\n' "$brew_repo"
    if ! git -C "$brew_repo" remote set-head origin --auto; then
      warn "Could not update origin/HEAD (git remote set-head origin --auto failed). Homebrew/brew is set up; to fix it later, run: git -C \"$brew_repo\" remote set-head origin --auto"
    fi
    for t in ${stale_tags[@]+"${stale_tags[@]}"}; do
      run git -C "$brew_repo" tag -d "$t"
    done
    run git -C "$brew_repo" config intelbrew.switching true
    run git -C "$brew_repo" checkout --force -B stable "refs/tags/$fork_tag"
    run git -C "$brew_repo" config --remove-section intelbrew
    verify_brew ;;
esac
(( fix_brew == 0 )) || set_detach_off "$brew_repo"
[[ "$mode" == "existing" ]] || core="$("$BREW" --repository homebrew/core)"

case "$core_action" in
  tap)
    say "One-time download: homebrew/core from the fork is about 1.5 GB; expect roughly 5-15 minutes on a normal connection."
    # CoreTap#install clones HOMEBREW_CORE_GIT_REMOTE (never shallow).
    run "$BREW" tap homebrew/core ;;
  switch|repair)
    # Fetch and check out the fork BEFORE pointing origin at it. A retry decides from the
    # origin URL alone whether to switch, so an origin set before a fetch that then failed
    # (network drop, Ctrl-C) would make the retry skip the switch and keep the old formulae.
    # `config remote.origin.url` rather than `remote set-url`: works with no origin too.
    run git -C "$core" fetch --force "$CORE_GIT_REMOTE" "+refs/heads/*:refs/remotes/origin/*"
    run git -C "$core" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
    run git -C "$core" config intelbrew.switching true
    run git -C "$core" checkout --force -B main origin/main
    run git -C "$core" config --remove-section intelbrew
    run git -C "$core" config remote.origin.url "$CORE_GIT_REMOTE"
    [[ "$(git -C "$core" rev-parse HEAD)" == "$(git -C "$core" rev-parse origin/main)" ]] \
      || die "$core is not at the fork's main after the switch. Setup FAILED." ;;
esac

(( fix_core == 0 )) || set_detach_off "$core"

verify_core() {
  local url
  [[ -d "$core/.git" ]] || die "homebrew/core is not tapped at $core after setup."
  git -C "$core" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 \
    || die "homebrew/core at $core has no commits (its download did not finish). Setup FAILED; run this again to finish it."
  url="$(origin_of "$core")"
  is_core_origin "$core" \
    || die "homebrew/core's origin is '$url', not $CORE_GIT_REMOTE. Setup FAILED; brew would not use Intelbrew bottles."
  say "Verified: homebrew/core origin is $(git -C "$core" config --get remote.origin.url) ($(git -C "$core" rev-parse --short HEAD))."
}
verify_core

[[ "$cask_action" != tap ]] || tap_casks
(( fix_cask == 0 )) || set_detach_off "$(cask_dir)"

apply_profiles

if (( need_update )); then
  # brew update exits 1 when any tap (a private or deleted third-party one, say) fails
  # to fetch; that must not hide the verification and the closing notes below.
  printf '+ %s update\n' "$BREW"
  "$BREW" update || warn "brew update reported errors (see above), perhaps for a tap of yours that could not be fetched. Intelbrew's own setup is checked next."
  verify_core   # brew update rewrites the core remote from HOMEBREW_CORE_GIT_REMOTE
  if [[ -n "$fork_tag" ]]; then
    is_brew_fork "$(git -C "$brew_repo" config --get remote.origin.url 2>/dev/null || true)" \
      || die "Homebrew/brew's origin is '$(origin_of "$brew_repo")' after brew update, not $BREW_GIT_REMOTE. Setup FAILED."
    if [[ "$(git -C "$brew_repo" rev-parse -q --verify 'HEAD^{commit}')" != "$(git -C "$brew_repo" rev-parse -q --verify "refs/tags/$fork_tag^{commit}" 2>/dev/null || true)" ]]; then
      # cmd/update.sh ~595-602: developer mode follows the fork's default branch, not its
      # release tags. (Older brew fork releases also did so after any developer command.)
      warn "After brew update, Homebrew/brew is at $(git -C "$brew_repo" describe --tags --always 2>/dev/null), not the fork's release tag $fork_tag. In developer mode (HOMEBREW_DEVELOPER) brew update follows the fork's default branch \`intelbrew\` instead of release tags; unset HOMEBREW_DEVELOPER to follow releases again. With fork releases 7.0.22 and earlier any developer command (brew test, brew linkage...) does it too: run  git -C \"\$(brew --repository)\" config --unset homebrew.devcmdrun"
    fi
  fi
fi

if (( need_expat )); then  # optional: a failure is reported but doesn't undo or stop anything else
  printf '+ %s install expat\n' "$BREW"
  HOMEBREW_NO_AUTO_UPDATE=1 "$BREW" install expat </dev/null \
    || warn "Could not install expat. Intelbrew is set up, but Python and some other formulae will fail on this macOS until you run: brew install expat"
fi

# A shell started the way the user's terminals start must see both settings,
# including a NON-login one (tmux, IDE terminals), or brew silently uses the
# upstream API feed instead of Intelbrew. Check in fresh child shells.
# shellcheck disable=SC2016  # the $VARs are expanded by the child shell
probe='printf "%s|%s|%s" "$HOMEBREW_CORE_GIT_REMOTE" "$HOMEBREW_NO_INSTALL_FROM_API" "$HOMEBREW_BREW_GIT_REMOTE"'
shell_sees() {  # shell_sees login|nonlogin [zdotdir]: prints "<core>|<api>|<brew>" as that shell sees them
  local zd=()
  [[ -n "${2:-}" ]] && zd=("ZDOTDIR=$2")
  case "${SHELL:-}:$1" in
    */zsh:nonlogin)  env -i HOME="$HOME" ${zd[@]+"${zd[@]}"} zsh -c "$probe" 2>/dev/null ;;
    */zsh:login)     env -i HOME="$HOME" ${zd[@]+"${zd[@]}"} zsh -lc "$probe" 2>/dev/null ;;
    # fish is usually not on env -i's default PATH: run it by $SHELL's full path.
    # For fish, $2 is an XDG_CONFIG_HOME to probe with.
    */fish:login)    env -i HOME="$HOME" ${2:+XDG_CONFIG_HOME="$2"} "$SHELL" -lc "$probe" 2>/dev/null ;;
    */fish:nonlogin) env -i HOME="$HOME" ${2:+XDG_CONFIG_HOME="$2"} "$SHELL" -c "$probe" 2>/dev/null ;;
    */bash:login)    env -i HOME="$HOME" bash -lc "$probe" 2>/dev/null ;;
    */bash:nonlogin) env -i HOME="$HOME" bash -ic "$probe" 2>/dev/null </dev/null ;;
  esac
}
if (( ${#targets[@]} > 0 )); then
  # Probe as a new terminal starts: without this shell's ZDOTDIR (it is usually set by
  # ~/.zshenv itself); and, if ZDOTDIR is set, also with it (as when launchd sets it).
  probe_zd=("")
  [[ "${SHELL:-}" != */zsh || -z "${ZDOTDIR:-}" ]] || probe_zd+=("$ZDOTDIR")
  zvar=ZDOTDIR
  # shellcheck disable=SC2088  # printed for the user to run, not expanded here
  grep_hint="~/.zshenv ~/.zprofile ~/.zshrc ~/.zlogin ~/.bash_profile ~/.bash_login ~/.bashrc ~/.profile"
  if [[ "${SHELL:-}" == */fish ]]; then
    zvar=XDG_CONFIG_HOME
    # shellcheck disable=SC2088
    grep_hint="~/.config/fish/config.fish ~/.config/fish/conf.d/*.fish"
    [[ -z "${XDG_CONFIG_HOME:-}" ]] || probe_zd+=("$XDG_CONFIG_HOME")
  fi
  for zd in "${probe_zd[@]}"; do
    for how in login nonlogin; do
      seen="$(shell_sees "$how" "$zd" || true)"
      seen_core="${seen%%|*}"; seen_rest="${seen#*|}"
      seen_api="${seen_rest%%|*}"; seen_brew="${seen_rest#*|}"
      if [[ "$(normalize_url "$seen_core")" != "$CORE_GIT_REMOTE" || "$seen_api" != "1" ]] ||
         ! is_brew_fork "$seen_brew"; then
        warn "A new $how ${SHELL##*/} shell${zd:+ with $zvar=$zd} does not see all three settings (got '${seen:-nothing}'). Something later in your startup files may override them; check with: grep -n HOMEBREW_ $grep_hint 2>/dev/null"
      else
        say "Checked: a new $how ${SHELL##*/} shell${zd:+ with $zvar=$zd} sees all three settings."
      fi
    done
  done
fi

# Another brew earlier on PATH (~/homebrew, a leftover /opt/homebrew) would keep
# answering to plain `brew` after this succeeds.
first_brew="$(command -v brew 2>/dev/null || true)"
if [[ -n "$first_brew" && ! "$first_brew" -ef "$BREW" ]]; then
  warn "Plain \`brew\` in this shell runs $first_brew, not $BREW. Intelbrew is set up in $BREW; take $(dirname "$first_brew") off your PATH (or uninstall that Homebrew) so \`brew\` uses Intelbrew."
fi

report_installed

cat <<EOF

Intelbrew is set up. The settings are in: ${targets[*]:-the startup file of your shell}.
Formulae without an Intelbrew bottle build from source; see
https://github.com/d4rkwyng/intelbrew#coverage
EOF
action_box
}

main "$@"
