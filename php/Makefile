.PHONY: build test clean inspect

build:

test:
	php test/run.php && php test/ext.php && php -d memory_limit=256M test/live.php
	../tools/comma_locale.sh php test/run.php

clean:

inspect:
	@php --version | head -1
