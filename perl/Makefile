.PHONY: build test clean inspect

build:

test:
	prove -Ilib -It t/
	../tools/comma_locale.sh prove -Ilib -It t/fib.t

clean:

inspect:
	@perl --version | head -2 | tail -1
