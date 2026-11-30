#!/usr/bin/env fish
# Shell and REPL history never enters the public repo: chezmoi refuses to add it and git ignores it.
# Read-only: uses a temp destination, `chezmoi add --dry-run` writes nothing.
# Run: fishtape tests/fish/history_ignore_test.fish

set -g _repo_root (path resolve (status dirname)/../..)
set -g _dest (mktemp -d)
set -g _paths .local/share/fish/fish_history .local/share/fish/fish_history_x .bash_history .zsh_history .python_history .lesshst .viminfo

for p in $_paths
    mkdir -p (path dirname $_dest/$p)
    echo 'sample' > $_dest/$p
end

for p in $_paths
    @test "chezmoi add skips $p" \
        (chezmoi --source $_repo_root/home --destination $_dest add --dry-run --verbose --no-pager $_dest/$p </dev/null 2>&1 | string match -q "*ignoring*"; and echo yes; or echo no) = yes

    @test "git ignores $p" (git -C $_repo_root check-ignore -q -- home/$p; and echo yes; or echo no) = yes
end

trash $_dest
