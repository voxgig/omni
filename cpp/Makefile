CXX ?= g++
CXXFLAGS ?= -std=c++17 -Wall -Wextra -Werror -O2

.PHONY: build test clean inspect

build:
	mkdir -p build
	$(CXX) $(CXXFLAGS) -o build/omnitest test/run.cpp

# The second run is in a locale with a decimal comma: the runner reads and
# writes a number the same way in every one.
test: build
	./build/omnitest
	../tools/comma_locale.sh ./build/omnitest

clean:
	rm -rf build

inspect:
	@$(CXX) --version | head -1
