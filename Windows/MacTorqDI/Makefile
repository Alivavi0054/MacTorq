# MacTorqDI — DirectInput 8 Force-Feedback Proxy DLL for CrossOver / Wine
# Builds x64 (64-bit) and x86 (32-bit) dinput8.dll using MinGW-w64.

CC_X64 ?= /opt/homebrew/bin/x86_64-w64-mingw32-gcc
CC_X86 ?= /opt/homebrew/bin/i686-w64-mingw32-gcc

CFLAGS  := -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter -DWIN32_LEAN_AND_MEAN -D_WIN32_WINNT=0x0601
LDFLAGS := -shared -Wl,--kill-at -Wl,--enable-stdcall-fixup -static-libgcc
LIBS    := -lws2_32 -lole32 -luuid

BUILD_DIR := build
X64_DIR   := $(BUILD_DIR)/x64
X86_DIR   := $(BUILD_DIR)/x86

X64_DLL := $(X64_DIR)/dinput8.dll
X86_DLL := $(X86_DIR)/dinput8.dll

SRCS := mactorq_di.c
HDRS := mactorq_bridge.h
DEF  := dinput8.def

.PHONY: all x64 x86 clean

all: x64 x86

x64: $(X64_DLL)

x86: $(X86_DLL)

$(X64_DLL): $(SRCS) $(HDRS) $(DEF)
	@mkdir -p $(X64_DIR)
	$(CC_X64) $(CFLAGS) $(SRCS) $(DEF) -o $(X64_DLL) $(LDFLAGS) $(LIBS)

$(X86_DLL): $(SRCS) $(HDRS) $(DEF)
	@mkdir -p $(X86_DIR)
	@if [ -x "$(CC_X86)" ]; then \
		$(CC_X86) $(CFLAGS) $(SRCS) $(DEF) -o $(X86_DLL) $(LDFLAGS) $(LIBS); \
	else \
		echo "Note: $(CC_X86) not found, skipping 32-bit dinput8.dll build"; \
	fi

clean:
	rm -rf $(BUILD_DIR)
