.PHONY: build test clean inspect

build:

test:
	php test/run.php && php test/ext.php && php -d memory_limit=256M test/live.php

clean:

inspect:
	@php --version | head -1
