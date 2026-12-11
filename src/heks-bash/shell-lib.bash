# shellcheck shell=bash
# shellcheck disable=SC2034  # palette values are consumed indirectly (${!name})
# =============================================================================
# heks-bash
#
# Copyright (c) 2025-2026 Josep Bigorra <jjbigorra@gmail.com>
# SPDX-License-Identifier: MIT
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
# =============================================================================
# Shared shell library — heks-bash (this file)
#
# Everything machine-specific comes from the CC_* variables below, which the
# host config sets *before* calling `cc_boot':
#
#   CC_FLAVOR     name of the config, e.g. heks-bash
#   CC_HOST_KIND  at-a-glance machine kind, e.g. guix/linux
#   CC_SIGIL      prompt sigil, e.g. λ
#   CC_ACCENT     256-colour accent (0-255), e.g. 99
#   CC_RC_FILE    file `reload' sources
#   CC_PATH_DEPTH path components kept in the prompt (default 3)
#
# No plugins, no external prompt framework: the only fork per prompt is a
# single `git status --porcelain=v2 --branch'. The pager is plain less with
# the Emacs keymap from the sibling `lesskey' file, installed by the same
# installer that writes this rc.
#
# How this file is arranged, in order:
#
#   defaults        CC_PATH_DEPTH, CC_ACCENT, CC_FLAVOR and friends, defaulted
#                   so this file also works when spliced without bash.scm
#   history         one big, timestamped, de-duplicated history per machine
#   pager           less everywhere, with the keymap from $XDG_CONFIG_HOME
#   palette         the 256-colour sequences, and their readline-safe copies
#   prompt pieces   __cc_trim_path, __cc_env_badge, __cc_git_sync, __cc_prompt
#   greeting        one saying from CC_GREETINGS per interactive startup
#   self knowledge  about: identity, versions, prompt settings, keymap path
#   helpers         coreutils-only verbs: mkcd, up, extract, serve, bak, calc,
#                   json, paths, psg, kport, ports, notify, ff, reload, cdroot,
#                   hist-top, hgrep, gunlog, rc-time, ai, glog
#   keymap + tools  pager-keys and tools, both reporting data from bash.scm
#   boot            cc_boot, the last line of the rendered rc
#
# The prompt is drawn on every command by __cc_prompt, which is installed as
# PROMPT_COMMAND once by cc_boot; nothing in this file runs at source time
# except the defaults, the shopt calls and the variable assignments above.
# =============================================================================

CC_PATH_DEPTH=${CC_PATH_DEPTH:-3}
CC_ACCENT=${CC_ACCENT:-99}
: "${CC_FLAVOR:=shell}"
: "${CC_HOST_KIND:=unix}"
: "${CC_SIGIL:=λ}"
: "${CC_RC_FILE:=$HOME/.bashrc}"

# ---- history ----------------------------------------------------------------
# One big, shared, timestamped, de-duplicated history per machine.
HISTFILE=${HISTFILE:-$HOME/.bash_history}
HISTSIZE=${HISTSIZE:-500000}
HISTFILESIZE=${HISTFILESIZE:-100000}
HISTTIMEFORMAT=${HISTTIMEFORMAT:-'%F %T  | '}
HISTCONTROL=${HISTCONTROL:-ignoreboth:erasedups}
HISTIGNORE=${HISTIGNORE:-'&:[ ]*:exit:ls:ll:l:bg:fg:history:clear:cd:cd ..:pwd'}
shopt -s histappend cmdhist checkwinsize 2> /dev/null

# ---- pager ------------------------------------------------------------------
# One pager everywhere (less), with Emacs key bindings: the keymap is the
# shared lesskey source file installed as $XDG_CONFIG_HOME/lesskey — less 582
# and later read it directly, so there is no compiled file to keep in sync.
# -F quit-if-one-screen, -I case-insensitive search, -M long prompt, -R colour.
export PAGER=${PAGER:-less}
export MANPAGER=${MANPAGER:-less}
export LESS="-F -I -M -R"
# less looks for that file on its own, so nothing needs to be exported; older
# less versions (< 582) simply ignore it and keep their default keys.
CC_LESSKEY=${XDG_CONFIG_HOME:-$HOME/.config}/lesskey
export CC_LESSKEY

# ---- palette ----------------------------------------------------------------
# 256-colour ANSI. `CC_PLAIN=1' (or NO_COLOR / TERM=dumb) renders the same
# prompt without escapes. \001 ... \002 is readline's \"this is not printable\".
__cc_palette () {
    local v name
    if [[ ${CC_PLAIN:-0} != 0 || -n ${NO_COLOR:-} || ${TERM:-dumb} == dumb ]]
    then
        for v in ACCENT TEXT DIM PATH BRANCH DIRTY AB BAD GOOD BOLD RESET
        do
            printf -v "CC_${v}_SEQ" '%s' ''
            printf -v "CC_${v}_OUT" '%s' ''
        done
        return 0
    fi
    # plain escapes: used by normal output (greeting, about)
    printf -v CC_RESET_OUT '\033[0m'
    printf -v CC_BOLD_OUT '\033[1m'
    printf -v CC_ACCENT_OUT '\033[38;5;%sm' "$CC_ACCENT"
    printf -v CC_TEXT_OUT '\033[38;5;252m'
    printf -v CC_DIM_OUT '\033[38;5;244m'
    printf -v CC_PATH_OUT '\033[38;5;111m'
    printf -v CC_BRANCH_OUT '\033[38;5;81m'
    printf -v CC_DIRTY_OUT '\033[38;5;221m'
    printf -v CC_AB_OUT '\033[38;5;176m'
    printf -v CC_BAD_OUT '\033[38;5;203m'
    printf -v CC_GOOD_OUT '\033[38;5;114m'
    # prompt copies: \001 ... \002 are readline's "zero width" markers, so
    # the prompt is measured correctly without counting the escapes.
    for v in ACCENT TEXT DIM PATH BRANCH DIRTY AB BAD GOOD BOLD RESET
    do
        name=CC_${v}_OUT
        printf -v "CC_${v}_SEQ" '\001%s\002' "${!name}"
    done
}

# ---- prompt pieces ----------------------------------------------------------
# Prompt expansion stays on, so the terminal's own hooks keep working, and
# everything heks-bash interpolates is escaped first: a directory called
# `$(cmd)' reaches the prompt as text and runs nothing.  The result is left in
# CC_ESC, so escaping a value costs no fork.
__cc_esc () {
    local s=${1//\\/\\\\}
    s=${s//\$/\\\$}
    CC_ESC=${s//\`/\\\`}
}

# $HOME becomes ~, then only the last CC_PATH_DEPTH components are kept.
__cc_trim_path () {
    local p=${PWD/#$HOME/\~} depth=$CC_PATH_DEPTH
    local -a parts=()
    local IFS=/
    IFS=/ read -r -a parts <<< "$p"
    local n=${#parts[@]}
    if ((n <= depth))
    then
        printf '%s' "$p"
        return 0
    fi
    local out='' i
    for ((i = n - depth; i < n; i++))
    do
        out+=/${parts[i]}
    done
    printf '…%s' "$out"
}

# Environment badges: Guix shell, Nix shell, Python venv.
__cc_env_badge () {
    if [[ -n ${GUIX_ENVIRONMENT:-} ]]
    then
        printf ' %s[guix env]%s' "$CC_DIM_SEQ" "$CC_RESET_SEQ"
    elif [[ -n ${IN_NIX_SHELL:-} ]]
    then
        printf ' %s[nix]%s' "$CC_DIM_SEQ" "$CC_RESET_SEQ"
    elif [[ -n ${VIRTUAL_ENV:-} ]]
    then
        printf ' %s[venv]%s' "$CC_DIM_SEQ" "$CC_RESET_SEQ"
    fi
}

# One fork per prompt: porcelain v2 gives branch, upstream divergence and the
# dirty state in a single call. Untracked files are ignored (they are noise).
#
# The output is a list of records, and four of them are read here:
#
#   # branch.head <name>          `(detached)' when HEAD is not on a branch
#   # branch.oid <sha>            shortened to seven characters when detached
#   # branch.ab +<ahead> -<behind>
#   u <xy> …                      one conflict entry
#   <1|2> <xy> …                  one changed entry
#
# Stashes are counted from .git/logs/refs/stash, which is a plain text log, so
# the count costs no second fork.  Nothing is printed: the result is left in
# CC_GIT_SEG for __cc_prompt, and a directory that is not in a work tree simply
# leaves it empty.
__cc_git_sync () {
    CC_GIT_SEG=''
    local dir=$PWD gd=''
    while :
    do
        if [[ -e $dir/.git ]]
        then
            gd=$dir
            break
        fi
        [[ $dir == / ]] && return 0
        dir=${dir%/*}
        [[ -z $dir ]] && dir=/
    done
    local out
    out=$(GIT_OPTIONAL_LOCKS=0 git -C "$gd" status --porcelain=v2 --branch \
        --ignore-submodules=dirty --untracked-files=no 2> /dev/null) || return 0
    local branch='' oid='' ahead=0 behind=0 changed=0 conflicts=0 stash=0
    local line ab
    while IFS= read -r line
    do
        case $line in
            '# branch.head '*)
                branch=${line#'# branch.head '}
                ;;
            '# branch.oid '*)
                oid=${line#'# branch.oid '}
                ;;
            '# branch.ab '*)
                ab=${line#'# branch.ab '}
                ahead=${ab%% *}
                ahead=${ahead#+}
                behind=${ab##* }
                behind=${behind#-}
                ;;
            'u '*)
                conflicts=$((conflicts + 1))
                ;;
            [12]' '*)
                changed=$((changed + 1))
                ;;
        esac
    done <<< "$out"
    [[ -z $branch ]] && return 0
    [[ $branch == '(detached)' ]] && branch=@${oid:0:7}
    # Stash entries are small plain-text logs; counting them costs no fork.
    if [[ -f $gd/.git/logs/refs/stash ]]
    then
        while read -r _
        do
            stash=$((stash + 1))
        done < "$gd/.git/logs/refs/stash"
    fi
    # Branch names are the other untrusted half of the prompt.
    __cc_esc "$branch"
    CC_GIT_SEG=" ${CC_BRANCH_SEQ}${CC_ESC}${CC_RESET_SEQ}"
    if ((conflicts))
    then
        CC_GIT_SEG+=" ${CC_BAD_SEQ}✖${conflicts}${CC_RESET_SEQ}"
    elif ((changed))
    then
        CC_GIT_SEG+=" ${CC_DIRTY_SEQ}✚${changed}${CC_RESET_SEQ}"
    else
        CC_GIT_SEG+=" ${CC_GOOD_SEQ}✓${CC_RESET_SEQ}"
    fi
    ((ahead)) && CC_GIT_SEG+=" ${CC_AB_SEQ}↑${ahead}${CC_RESET_SEQ}"
    ((behind)) && CC_GIT_SEG+=" ${CC_AB_SEQ}↓${behind}${CC_RESET_SEQ}"
    ((stash)) && CC_GIT_SEG+=" ${CC_DIM_SEQ}⚑${stash}${CC_RESET_SEQ}"
    return 0
}

# Two lines everywhere, identical on every machine:
#   ╭─ user@host <sigil> <kind>  ~/some/where [guix env]
#   ╰─ main ✚2 ↑1  <sigil>
__cc_prompt () {
    local cwd badge
    cwd=$(__cc_trim_path)
    __cc_esc "$cwd"
    cwd=$CC_ESC
    badge=$(__cc_env_badge)
    __cc_git_sync
    PS1="${CC_DIM_SEQ}╭─ ${CC_RESET_SEQ}${CC_BOLD_SEQ}\u${CC_RESET_SEQ}"
    PS1+="${CC_DIM_SEQ}@${CC_RESET_SEQ}\h "
    PS1+="${CC_ACCENT_SEQ}${CC_SIGIL} ${CC_HOST_KIND}${CC_RESET_SEQ} "
    PS1+="${CC_PATH_SEQ}${cwd}${CC_RESET_SEQ}${badge}"$'\n'
    PS1+="${CC_DIM_SEQ}╰─${CC_RESET_SEQ}${CC_GIT_SEG} "
    PS1+="${CC_ACCENT_SEQ}${CC_SIGIL}${CC_RESET_SEQ} "
    history -a 2> /dev/null
    return 0
}

# ---- greeting ---------------------------------------------------------------
# The pool of sayings (CC_GREETINGS) is data and lives in bash.scm
# (`bash-greetings'); it is emitted into the rc before this runs.

# Print one saying from the pool, under the machine badge.  The pool is
# data in bash.scm (`bash-greetings'), rendered as CC_GREETINGS.
shell-greeting () {
    local q=${CC_GREETINGS[RANDOM % ${#CC_GREETINGS[@]}]}
    printf '%s%s%s %s%s%s  %s%s%s\n\n' \
        "$CC_ACCENT_OUT" "$CC_SIGIL" "$CC_RESET_OUT" \
        "$CC_BOLD_OUT" "$CC_FLAVOR" "$CC_RESET_OUT" \
        "$CC_DIM_OUT" "$q" "$CC_RESET_OUT"
}

# ---- self knowledge ---------------------------------------------------------
# Everything this configuration can say about itself in one answer: identity,
# version, shell and git versions, prompt settings, and where the pager keymap
# lives.  The first thing to run on an unfamiliar machine - or after a change,
# to see what it took.  Colour-free when CC_PLAIN is set, like the prompt.
about () {
    local shell_name="bash $BASH_VERSION"
    printf '%s%s%s %s%s%s\n' \
        "$CC_ACCENT_OUT" "$CC_SIGIL" "$CC_RESET_OUT" \
        "$CC_BOLD_OUT" "$CC_FLAVOR" "$CC_RESET_OUT"
    printf '  %sversion%s %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "${CC_VERSION:-unknown}"
    printf '  %skind%s    %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "$CC_HOST_KIND"
    printf '  %shost%s    %s@%s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "${USER:-$(id -un)}" "$(uname -n)"
    printf '  %ssystem%s  %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "$(uname -srm)"
    printf '  %sshell%s   %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "$shell_name"
    printf '  %sconfig%s  %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "$CC_RC_FILE"
    printf '  %sgit%s     %s\n' "$CC_DIM_OUT" "$CC_RESET_OUT" "$(git --version 2> /dev/null | cut -d' ' -f3)"
    printf '  %sprompt%s  accent %s · sigil %s · depth %s · %s\n' \
        "$CC_DIM_OUT" "$CC_RESET_OUT" "$CC_ACCENT" "$CC_SIGIL" "$CC_PATH_DEPTH" \
        "$([[ ${CC_PLAIN:-0} != 0 || -n ${NO_COLOR:-} ]] && echo plain || echo colour)"
    printf '  %spager%s   less · Emacs keys · %s\n' \
        "$CC_DIM_OUT" "$CC_RESET_OUT" "$CC_LESSKEY"
    printf '  %shelpers%s about · pager-keys · tools · hist-top · paths · extract · mkcd · up · serve · bak · calc · json · notify\n' \
        "$CC_DIM_OUT" "$CC_RESET_OUT"
}

# -----------------------------------------------------------------------------
# Helper functions (vanilla: coreutils + git only)
# -----------------------------------------------------------------------------
# Is PROGRAM on PATH?  The one presence check every helper and tool probe
# goes through, so 'absent' means the same thing everywhere.
__cc_has () { command -v "$1" > /dev/null 2>&1; }

# mkdir -p, then cd, in one call: a cd that fails fails the command, so
# a typo cannot leave you in the wrong directory silently.
mkcd () {
    if [[ -z ${1:-} ]]
    then
        printf 'usage: mkcd <dir>\n' >&2
        return 2
    fi
    mkdir -p -- "$1" && cd -- "$1" || return
}

# Go up N directories (default 1) and print where you landed.
up () {
    local n=${1:-1} p=''
    while ((n-- > 0))
    do
        p+=../
    done
    cd "$p" || return
    pwd
}

# Unpack an archive by its extension.  An unknown extension is an error
# rather than a no-op, because a command that does nothing looks like a
# file that unpacked.
extract () {
    local f=${1:-}
    if [[ ! -f $f ]]
    then
        printf 'extract: not a file: %s\n' "${f:-<none>}" >&2
        return 1
    fi
    case $f in
        *.tar.bz2 | *.tbz2) tar xjf "$f" ;;
        *.tar.gz | *.tgz) tar xzf "$f" ;;
        *.tar.xz | *.txz) tar xJf "$f" ;;
        *.tar.zst) tar --zstd -xf "$f" ;;
        *.tar) tar xf "$f" ;;
        *.zip) unzip -q "$f" ;;
        *.7z) 7z x "$f" ;;
        *.rar) unrar x "$f" ;;
        *.gz) gzip -dc "$f" > "${f%.gz}" ;;
        *.bz2) bzip2 -dc "$f" > "${f%.bz2}" ;;
        *.xz) xz -dc "$f" > "${f%.xz}" ;;
        *.zst) zstd -dc "$f" > "${f%.zst}" ;;
        *)
            printf 'extract: unknown archive type: %s\n' "$f" >&2
            return 1
            ;;
    esac
}

# Grep the process list without matching the grep itself: the first
# character of the pattern sits in a bracket expression, which cannot
# match the literal command line of this grep.
psg () {
    if [[ -z ${1:-} ]]
    then
        printf 'usage: psg <pattern>\n' >&2
        return 2
    fi
    ps aux | grep -i -- "[${1:0:1}]${1:1}"
}

# Kill whatever listens on a TCP port.  lsof where it exists, ss
# otherwise; both produce one pid per line, and `mapfile' keeps one pid
# per array element so `kill' gets several arguments and no word
# splitting.
kport () {
    local p=${1:-} one='' pids=()
    if [[ -z $p ]]
    then
        printf 'usage: kport <port>\n' >&2
        return 2
    fi
    if __cc_has lsof
    then
        mapfile -t pids < <(lsof -ti "tcp:$p" 2> /dev/null)
    elif __cc_has ss
    then
        mapfile -t pids < <(ss -tlnpH "sport = :$p" 2> /dev/null \
            | grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -u)
    fi
    if ((${#pids[@]} == 0))
    then
        printf 'kport: nothing listening on %s\n' "$p" >&2
        return 1
    fi
    # One pid per array element: the list is newline separated, and splitting
    # it into words on purpose is how `kill' gets several arguments.
    if kill "${pids[@]}"
    then
        for one in "${pids[@]}"
        do
            printf 'kport: sent TERM to %s\n' "$one"
        done
    fi
}

# Throwaway HTTP server in the current directory, over python3 where it
# exists.  Prints the URL first, so the port is in the scrollback.
serve () {
    local p=${1:-8000}
    printf 'serving %s on http://localhost:%s\n' "$PWD" "$p"
    if __cc_has python3
    then
        python3 -m http.server "$p"
    else
        python -m SimpleHTTPServer "$p"
    fi
}

# Desktop notification: notify-send where available, otherwise the terminal
# bell on the controlling TTY (so it is harmless in scripts and over SSH).
notify () {
    local msg=${1:-done} title=${2:-$(hostname -s)}
    if __cc_has notify-send
    then
        notify-send "$title" "$msg"
    elif [[ -t 1 ]]
    then
        printf '\a%s: %s\n' "$title" "$msg"
    else
        printf '%s: %s\n' "$title" "$msg"
    fi
}

# Listening sockets: ss on Linux, lsof on macOS/BSD.
ports () {
    if __cc_has ss
    then
        ss -tulpn
    else
        lsof -iTCP -sTCP:LISTEN -P -n
    fi
}

# A timestamped copy of a file next to it, and the copy's name on stdout
# so it can be captured: `bak notes.org' then edit without fear.
bak () {
    local f=${1:-}
    if [[ -z $f ]]
    then
        printf 'usage: bak <file>\n' >&2
        return 2
    fi
    local d
    d=$f.$(date +%Y%m%d-%H%M%S).bak
    cp -p -- "$f" "$d" && printf '→ %s\n' "$d"
}

# Floating point maths through awk: the shell has no floats, and awk is
# everywhere.  LC_ALL=C so the decimal separator is a dot.
calc () {
    if (($# == 0))
    then
        printf 'usage: calc <expression>\n' >&2
        return 2
    fi
    LC_ALL=C awk "BEGIN { printf \"%.10g\\n\", $* }"
}

# Pretty-print JSON with python3, or pass it through unchanged when
# python3 is not installed.
json () {
    if __cc_has python3
    then
        python3 -m json.tool "$@"
    else
        cat "$@"
    fi
}

# The PATH, numbered, one entry per line: `paths | grep python' answers
# 'which python am I actually getting' without a loop.
paths () {
    local IFS=: i=0 p
    for p in $PATH
    do
        printf '%2d  %s\n' "$i" "$p"
        i=$((i + 1))
    done
}

# The pager keymap (installed as $XDG_CONFIG_HOME/lesskey) in one screen.  The
# rows come from CC_PAGER_KEYS_* , which the rc renders from the same Scheme
# list the lesskey file is rendered from.
pager-keys () {
    local b=${CC_BOLD_OUT:-} d=${CC_DIM_OUT:-} r=${CC_RESET_OUT:-}
    local a=${CC_ACCENT_OUT:-} entry label keys
    printf '%s%spager%s less · Emacs keys · %s\n\n' \
        "$b" "$a" "$r$d" "$CC_LESSKEY"
    for entry in "${CC_PAGER_KEYS_COMMAND[@]}"
    do
        IFS=$'\t' read -r label keys <<< "$entry"
        printf '  %s%-22s%s %s\n' "$b" "$keys" "$r" "$label"
    done
    printf '\n  %sin prompts (:e, /, ?, ...)%s\n' "$d" "$r"
    for entry in "${CC_PAGER_KEYS_LINE_EDIT[@]}"
    do
        IFS=$'\t' read -r label keys <<< "$entry"
        printf '  %s%-22s%s %s\n' "$b" "$keys" "$r" "$label"
    done
    printf '\n  %sstill plain less%s: space b · g G · / ? · n N · m '\'' · ! · | · q%s\n' \
        "$d" "$r" "$r"
}

# Is TOOL there?  KIND says how to look: a command on PATH, or a file, whose
# name may start with ~ because the rc renders these probes for the home it
# installs into.
__cc_tool_present () {
    case $2 in
        file) [[ -e ${1/#\~/$HOME} ]] ;;
        *) __cc_has "$1" ;;
    esac
}

# The install hint for TOOL, from the one table that names the dependencies.
__cc_tool_hint () {
    local entry
    for entry in "${CC_TOOLS[@]}"
    do
        case $entry in
            "$1"$'\t'*) printf '%s' "${entry##*$'\t'}" ; return 0 ;;
        esac
    done
    return 1
}

# What this configuration leans on, what each piece is for, and what is
# missing.  Reporting is not a failure, so it always returns 0.
tools () {
    local entry name probe kind purpose hint missing
    printf '%s%stools%s the runtime dependencies\n\n' \
        "${CC_BOLD_OUT:-}" "${CC_ACCENT_OUT:-}" "${CC_RESET_OUT:-}"
    for entry in "${CC_TOOLS[@]}"
    do
        IFS=$'\t' read -r name probe kind purpose hint <<< "$entry"
        if __cc_tool_present "$probe" "$kind"
        then
            printf '  %-10s %s%-8s%s %s\n' "$name" \
                "${CC_GOOD_OUT:-}" 'ok' "${CC_RESET_OUT:-}" "$purpose"
        else
            printf '  %-10s %s%-8s%s %s\n' "$name" \
                "${CC_BAD_OUT:-}" 'missing' "${CC_RESET_OUT:-}" "$purpose"
            [[ -n $hint ]] && printf '             %s%s%s\n' \
                "${CC_DIM_OUT:-}" "$hint" "${CC_RESET_OUT:-}"
        fi
    done
    return 0
}

# Re-source the rc.  CC_RELOAD tells `cc_boot' that this is a reload, so
# the greeting stays quiet the second time.
reload () {
    printf 'reloading %s\n' "$CC_RC_FILE"
    # shellcheck source=/dev/null
    CC_RELOAD=1 . "$CC_RC_FILE"
}

# Jump to the root of the current git work tree, walking up the same way
# the prompt's git segment does.
cdroot () {
    local d=$PWD
    while :
    do
        if [[ -e $d/.git ]]
        then
            cd "$d" || return 1
            return 0
        fi
        [[ $d == / ]] && break
        d=${d%/*}
        [[ -z $d ]] && d=/
    done
    printf 'cdroot: not inside a git work tree\n' >&2
    return 1
}

# The ECA chat (`eca-cli', installed by heks-linux) with the workspace set to
# the project this shell is in, so it starts from any subdirectory. Everything
# after `ai' is passed through: `ai -p "..."' prints one answer and exits, `ai
# -c' continues the workspace's last chat.
ai () {
    if ! __cc_has eca-cli
    then
        printf 'ai: eca-cli is not on PATH (%s)\n' "$(__cc_tool_hint eca-cli)" >&2
        return 127
    fi
    local root
    root=$(git rev-parse --show-toplevel 2> /dev/null) || root=$PWD
    command eca-cli --workspace "$root" "$@"
}

# Find by name fragment: case-insensitive, and .git and node_modules are
# skipped so the answer is the file you meant.
ff () {
    if [[ -z ${1:-} ]]
    then
        printf 'usage: ff <name-fragment>\n' >&2
        return 2
    fi
    find . -iname "*${1}*" -not -path './.git/*' -not -path './node_modules/*'
}

# Most frequently used commands, straight from the history file.
hist-top () {
    local n=${1:-10} f=${HISTFILE:-$HOME/.bash_history}
    [[ -r $f ]] || return 0
    awk '!/^#/ && NF { print $1 }' "$f" | sort | uniq -c | sort -rn | head -n "$n"
}

# Grep the command history.
hgrep () {
    history | grep -- "${1:-}"
}

# Decompress a .gz log and page through it.
gunlog () {
    if [[ -z ${1:-} ]]
    then
        printf 'usage: gunlog <file.gz>\n' >&2
        return 2
    fi
    gzip -dc -- "$1" | ${PAGER:-less}
}

# Startup cost of the shell itself, averaged over a few runs.
rc-time () {
    local n=${1:-5} t0 t1 i
    t0=${EPOCHREALTIME//,/.}   # EPOCHREALTIME honours LC_NUMERIC
    for ((i = 0; i < n; i++))
    do
        bash -i -c exit > /dev/null 2>&1
    done
    t1=${EPOCHREALTIME//,/.}
    LC_ALL=C awk -v a="$t0" -v b="$t1" -v n="$n" \
        'BEGIN { printf "%.1f ms per start (%d runs)\n", (b - a) * 1000 / n, n }'
}

# ---- git -------------------------------------------------------------------
# The one-line git shortcuts (gst, gd, gco, ...) are generated from
# `bash-git-shortcuts' in bash.scm; only the multi-line ones stay here.

# The graph log.  One-line git shortcuts are data in bash.scm; anything
# that needs more than one line stays here, where it reads as shell.
glog () {
    local n=${1:-20}
    git log --graph --abbrev-commit --decorate --date=short \
        --format='%C(auto)%h%C(reset) %C(auto)%d%C(reset) %s %C(dim)(%ar)%C(reset)' \
        -n "$n" --all
}


# -----------------------------------------------------------------------------
# Boot: colours, prompt hook, greeting. Called once at the end of the rc file.
# -----------------------------------------------------------------------------
# The last line of the rendered rc, and the only function in this file the
# generated file calls by name.  It keeps prompt expansion on, because the
# terminal's own hooks depend on it and heks-bash escapes what it interpolates
# (a directory called `$(cmd)' must not run anything), stops C-s from freezing
# the terminal, builds the palette, installs `__cc_prompt' as PROMPT_COMMAND
# exactly once - a reload must not stack it - draws the first prompt and greets.
cc_boot () {
    # Off, bash prints a hook's `$(cmd)' as text instead of running it: kitty
    # drops `$(_ksi_get_current_command)' into PS0 and it showed up before
    # every command.  __cc_esc is what keeps the prompt itself inert.
    shopt -s promptvars 2> /dev/null
    # No XOFF/XON: C-s is forward-search in readline and in the pager, not a
    # frozen terminal. Set per TTY, and only when there is one.
    [[ -t 0 ]] && stty -ixon 2> /dev/null
    __cc_palette
    case ${PROMPT_COMMAND:-} in
        *__cc_prompt*) ;;
        '') PROMPT_COMMAND=__cc_prompt ;;
        *) PROMPT_COMMAND="__cc_prompt;$PROMPT_COMMAND" ;;
    esac
    __cc_prompt
    [[ ${CC_RELOAD:-0} == 1 ]] || shell-greeting
    return 0
}
