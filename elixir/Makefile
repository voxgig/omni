.PHONY: build test clean inspect

build:
	mkdir -p build
	elixirc -o build lib/*.ex

test: build
	elixir -pa build test/run.exs && elixir -pa build test/ext.exs && elixir -pa build test/live.exs

clean:
	rm -rf build

inspect:
	@elixir --version | tail -1
