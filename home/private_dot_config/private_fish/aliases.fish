abbr --add ardo --position command arduino-cli
abbr --add find --position command fd -IH
abbr --add g --position command git
abbr --add gco --position command git checkout
abbr --add glow --position command glow --pager
abbr --add grep --position command rg -uu # like grep -R
abbr --add jk --position command prevd
abbr --add kj --position command nextd
abbr --add mux --position command tmuxinator
abbr --add rm --position command trash # try to use trash pls
abbr --add sg --position command ast-grep
abbr --add tree --position command tree --gitignore

# persistent claude on desktop; creates cc if gone. $(terminal_theme) reads the
# client's target when cc runs, so the host's target follows the terminal you're on.
# The host's fish parses the string: escape the value so it arrives as one literal
# argument (quoted, or a bad target, which prints nothing, makes string escape read
# stdin). A bad target sends '', which only prints the host's target.
abbr --add cc --position command 'ssh -t blizzard-vjff9dr-wsl "terminal_theme $(string escape -- "$(terminal_theme)"); tmux new-session -A -s cc"'

# ai-job-search tmux session on desktop (tmuxinator starts or reattaches it), with
# pipeline-view forwarded to http://localhost:8766 here. Both ports must match:
# pipeline-view checks the request origin. Fails if 8766 is already taken here.
abbr --add jobs-blizzard --position command 'ssh -t -L 127.0.0.1:8766:127.0.0.1:8766 -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 blizzard-vjff9dr-wsl "terminal_theme $(string escape -- "$(terminal_theme)"); tmuxinator start ai-job-search"'

alias du 'du -h'
alias mkdir 'mkdir -p'
alias tmux 'TERM=xterm-256color command tmux'
alias glow 'glow --width 120'

if command -q git-branchless
    alias git 'git-branchless wrap -- '
end

function today --wraps=date
    date +%y%m%d
end

function mkcd --wraps=mkdir
    mkdir -p $argv[-1]
    cd $argv[-1]
end

# Prevents accidentally clobbering files.
alias cp 'cp -i'
alias mv 'mv -i'

# typos
abbr --add sl --position command ls

# utils
abbr .4dir --set-cursor="<+++>" "$(string join \n -- 'for dir in */' 'pushd $dir' '<+++>' 'popd' 'end')"

# tar is a monster
abbr --add targzip --position command 'tar --create --gzip --verbose --file'
abbr --add targunzip --position command 'tar --extract --verbose --file'
abbr --add tarshow --position command 'tar --list --file'
