CC ?= gcc
CFLAGS ?= -std=c99 -Wall -Wextra -Werror -O2
LDLIBS ?= -lm

SRC = src/json.c src/util.c src/runner.c
TESTSRC = test/fib.c test/run.c

.PHONY: build test clean inspect

build:
	mkdir -p build
	$(CC) $(CFLAGS) -c $(SRC) -o /dev/null 2>/dev/null || true
	$(CC) $(CFLAGS) -o build/omnitest $(SRC) $(TESTSRC) $(LDLIBS)

# The second run is in a locale with a decimal comma: the runner reads and
# writes a number the same way in every one.
test: build
	./build/omnitest
	../tools/comma_locale.sh ./build/omnitest

clean:
	rm -rf build

inspect:
	@$(CC) --version | head -1
