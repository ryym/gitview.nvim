.PHONY: test bench

test:
	nvim --headless --clean -l tests/run.lua $(FILES)

bench:
	nvim --headless --clean -l bench/run.lua $(SCENARIOS)
