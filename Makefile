.PHONY: test-orchestration test-integration test-unit test-container test-smoke test-deps

SMOKE_IMAGE := chezmoi-smoke
SMOKE_SRC   := /home/testuser/.local/share/chezmoi

test-orchestration:
	bash tests/orchestration.sh

test-integration:
	bash tests/integration.sh

# Read-only against the live home and source: safe to run on the host.
test-unit:
	fish -c 'fishtape tests/fish/chezmoi_nudge_test.fish \
	         tests/fish/fisher_chezmoi_test.fish \
	         tests/fish/fisher_cold_install_test.fish \
	         tests/fish/terminal_theme_test.fish \
	         tests/fish/terminal_theme_poll_test.fish \
	         tests/fish/terminal_theme_state_test.fish \
	         tests/fish/terminal_theme_seed_test.fish \
	         tests/fish/tmux_theme_test.fish \
	         tests/fish/cc_host_test.fish \
	         tests/fish/keyd_test.fish \
	         tests/fish/wsl_keepalive_test.fish \
	         tests/fish/scratch_test.fish \
	         tests/fish/chezmoi_data_test.fish \
	         tests/fish/data_edit_test.fish \
	         tests/fish/mise_tasks_test.fish \
	         tests/fish/fish_universal_test.fish \
	         tests/fish/zoxide_test.fish \
	         tests/fish/fish_paths_test.fish \
	         tests/fish/startup_test.fish \
	         tests/fish/scratch_completion_test.fish \
	         tests/fish/brew_taps_test.fish \
	         tests/fish/ssh_config_test.fish \
	         tests/fish/history_ignore_test.fish \
	         tests/fish/tmux_host_marker_test.fish \
	         tests/fish/inline_script_guard_test.fish'

# Writes to the source and ~/.config: each test file refuses to run outside the smoke container.
test-container:
	fish -c 'fishtape tests/fish/container/*.fish tests/fish/fisher_cold_install_test.fish'

# External dependency behavior (starts claude, which updates ~/.claude.json counters): run by hand.
test-deps:
	fish -c 'fishtape tests/fish/deps/*.fish'

test-smoke:
	DOCKER_BUILDKIT=1 docker build --target smoke -t $(SMOKE_IMAGE) .
	docker run --rm $(SMOKE_IMAGE) make -C $(SMOKE_SRC) test-orchestration test-integration test-container
