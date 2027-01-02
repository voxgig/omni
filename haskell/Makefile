.PHONY: build test clean inspect

build:
	mkdir -p build
	ghc -isrc -itest -outputdir build -o build/omnitest test/Run.hs -v0

test: build
	./build/omnitest
	LC_ALL=C ./build/omnitest

clean:
	rm -rf build

inspect:
	@ghc --version
