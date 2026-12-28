.PHONY: build test clean inspect

LUA ?= lua5.4

build:

test:
	$(LUA) test/run.lua && $(LUA) test/ext.lua && $(LUA) test/live.lua
	../tools/comma_locale.sh $(LUA) test/run.lua

clean:

inspect:
	@$(LUA) -v
