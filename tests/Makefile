LRC_APP ?= /Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app
TEST_BIN := tests/TestImageTool/heic-test-tool
TEST_FIXTURES_DIR := tests/fixtures
TEST_FIXTURES_STAMP := $(TEST_FIXTURES_DIR)/.stamp
STAMPS_DIR := tests/.stamps
LUA_HOST_DIR := tests/lua
LUA_HOST_BIN := $(LUA_HOST_DIR)/Contents/MacOS/lrc-lua-host
LUA_WORK_DIR := $(LUA_HOST_DIR)/work

CONVERTER_TEST_INPUTS := \
	Package.swift \
	Package.resolved \
	$(wildcard ConvertToHeic/*.swift HEIFEncoding/*.swift ConvertToHeicTests/*.swift)
SCRIPTS_TEST_INPUTS := \
	$(LRPLUGIN_FILES) \
	$(wildcard scripts/*.lua scripts/*.sh)
LUA_TEST_INPUTS := \
	$(LRPLUGIN_FILES) \
	$(wildcard tests/lua/*.lua)

define RUN_LUA_HOST_SUITE
	@test -d "$(LRC_APP)" || (echo "Missing LrC at $(LRC_APP)" >&2; exit 1)
	mkdir -p $(LUA_WORK_DIR) $(LUA_HOST_DIR)/Contents/PlugIns
	ln -sfn "$(LRC_APP)/Contents/Frameworks" $(LUA_HOST_DIR)/Contents/Frameworks
	ln -sfn "$(LRC_APP)/Contents/PlugIns/Export.lrmodule" \
		$(LUA_HOST_DIR)/Contents/PlugIns/Export.lrmodule
	"$(CURDIR)/$(LUA_HOST_BIN)" "$(CURDIR)/tests/lua/runner.lua" \
		"$(CURDIR)/build-debug/ExportHEIC.lrdevplugin" \
		"$(CURDIR)/$(TEST_FIXTURES_DIR)/lua" \
		"$(CURDIR)/$(TEST_BIN)" "$(CURDIR)/$(LUA_WORK_DIR)" \
		"$(LRC_APP)" "$(1)" "$(FILTER)"
endef

$(TEST_BIN): $(wildcard tests/TestImageTool/*.swift HEIFEncoding/*.swift)
	xcrun swiftc -O $^ -o $@

$(TEST_FIXTURES_STAMP): $(TEST_BIN)
	rm -rf $(TEST_FIXTURES_DIR) && mkdir -p $(TEST_FIXTURES_DIR)
	$(TEST_BIN) generate-fixtures $(TEST_FIXTURES_DIR)
	@touch $@

$(LUA_HOST_BIN): tests/lua/host.m tests/lua/inspector.h tests/lua/Contents/Info.plist
	@test -d "$(LRC_APP)" || (echo "Missing LrC at $(LRC_APP)" >&2; exit 1)
	mkdir -p $(@D) $(LUA_HOST_DIR)/Contents/PlugIns
	ln -sfn "$(LRC_APP)/Contents/Frameworks" $(LUA_HOST_DIR)/Contents/Frameworks
	ln -sfn "$(LRC_APP)/Contents/PlugIns/Export.lrmodule" \
		$(LUA_HOST_DIR)/Contents/PlugIns/Export.lrmodule
	clang -Wall -Wextra -O2 -g -fobjc-arc $< -framework AppKit \
		-framework Foundation -F"$(LRC_APP)/Contents/Frameworks" \
		-framework AgKernel -framework AgSubstrate -framework AgUI \
		-framework LightroomSDK -o $@

$(STAMPS_DIR)/test-converter.passed: $(CONVERTER_TEST_INPUTS)
	swift test
	@mkdir -p $(@D) && touch $@

$(STAMPS_DIR)/test-scripts.passed: $(SCRIPTS_TEST_INPUTS)
	scripts/localization_test.sh
	scripts/update_version_test.sh
	@mkdir -p $(@D) && touch $@

$(STAMPS_DIR)/test-lua.passed: build-debug/ExportHEIC.lrdevplugin $(LUA_HOST_BIN) $(TEST_FIXTURES_STAMP) $(LUA_TEST_INPUTS)
	$(call RUN_LUA_HOST_SUITE,lua)
	@mkdir -p $(@D) && touch $@

$(STAMPS_DIR)/test-bridge.passed: build-debug/ExportHEIC.lrdevplugin $(LUA_HOST_BIN) $(TEST_BIN) $(TEST_FIXTURES_STAMP) $(LUA_TEST_INPUTS)
	$(call RUN_LUA_HOST_SUITE,bridge)
	@mkdir -p $(@D) && touch $@

define RUN_OFFSCREEN_UI_SUITE
	@test -d "$(LRC_APP)" || (echo "Missing LrC at $(LRC_APP)" >&2; exit 1)
	mkdir -p $(LUA_WORK_DIR) $(LUA_HOST_DIR)/Contents/PlugIns
	ln -sfn "$(LRC_APP)/Contents/Frameworks" $(LUA_HOST_DIR)/Contents/Frameworks
	ln -sfn "$(LRC_APP)/Contents/PlugIns/Export.lrmodule" \
		$(LUA_HOST_DIR)/Contents/PlugIns/Export.lrmodule
	for lang in en zh_cn; do \
		"$(CURDIR)/$(LUA_HOST_BIN)" "$(CURDIR)/tests/lua/offscreen.lua" \
			"$(CURDIR)/LRPlugin" "" "" "$(CURDIR)/$(LUA_WORK_DIR)" \
			"$(LRC_APP)" "$$lang" "" || exit 1; \
	done
endef

$(STAMPS_DIR)/test-ui.passed: $(LUA_HOST_BIN) $(LUA_TEST_INPUTS)
	$(RUN_OFFSCREEN_UI_SUITE)
	@mkdir -p $(@D) && touch $@

define RUN_E2E_SUITE
	KEEP_E2E_ARTIFACTS="$(KEEP_E2E_ARTIFACTS)" \
		KEEP_LRC_E2E_ARTIFACTS="$(KEEP_LRC_E2E_ARTIFACTS)" \
		LRC_APP="$(LRC_APP)" tests/e2e/run.sh
endef

$(STAMPS_DIR)/test-e2e.passed: build-debug/ExportHEIC.lrdevplugin $(TEST_BIN) $(TEST_FIXTURES_STAMP) $(LRPLUGIN_FILES) $(wildcard tests/e2e/*.sh tests/e2e/*.lua)
	$(RUN_E2E_SUITE)
	@mkdir -p $(@D) && touch $@

test-converter: $(STAMPS_DIR)/test-converter.passed

test-lite: test-converter $(STAMPS_DIR)/test-scripts.passed

ifeq ($(strip $(FILTER)),)
test-lua: $(STAMPS_DIR)/test-lua.passed
test-bridge: $(STAMPS_DIR)/test-bridge.passed
else
.PHONY: test-lua test-bridge
test-lua: build-debug/ExportHEIC.lrdevplugin $(LUA_HOST_BIN) $(TEST_FIXTURES_STAMP)
	$(call RUN_LUA_HOST_SUITE,lua)
test-bridge: build-debug/ExportHEIC.lrdevplugin $(LUA_HOST_BIN) $(TEST_BIN) $(TEST_FIXTURES_STAMP)
	$(call RUN_LUA_HOST_SUITE,bridge)
endif

ifeq ($(strip $(KEEP_E2E_ARTIFACTS)$(KEEP_LRC_E2E_ARTIFACTS)),)
test-e2e: $(STAMPS_DIR)/test-e2e.passed
else
test-e2e: build-debug/ExportHEIC.lrdevplugin $(TEST_BIN) $(TEST_FIXTURES_STAMP)
	$(RUN_E2E_SUITE)
endif

test-ui: $(STAMPS_DIR)/test-ui.passed

.PHONY: ui-screenshots
ui-screenshots: $(LUA_HOST_BIN)
	$(RUN_OFFSCREEN_UI_SUITE)
	@echo "Screenshots written to $(LUA_WORK_DIR)/screenshots/"

test-lrc-lite: test-lite test-lua test-bridge test-ui

test-all: test-lrc-lite test-e2e

clean-test-stamps:
	rm -rf $(STAMPS_DIR)

clean-tests: clean-test-stamps
	rm -rf $(TEST_BIN) $(TEST_FIXTURES_DIR) $(LUA_WORK_DIR) \
		$(LUA_HOST_DIR)/Contents/MacOS \
		$(LUA_HOST_DIR)/Contents/Frameworks \
		$(LUA_HOST_DIR)/Contents/PlugIns

.PHONY: test-converter test-lite test-ui test-e2e test-lrc-lite test-all \
	clean-test-stamps clean-tests
