TARGET = rgss-probe
OBJS = probe.o
CFLAGS = -O2 -G0 -Wall -Wextra -Werror
LIBS = -lz
BUILD_PRX = 1
EXTRA_TARGETS = EBOOT.PBP
PSP_EBOOT_TITLE = RGSS Script Probe

ifdef MRUBY_DIR
TARGET = rgss-ruby-probe
OBJS = probe-ruby.o
INCDIR = $(MRUBY_DIR)/include $(MRUBY_DIR)/build/playstationportable/include
LIBDIR = $(MRUBY_DIR)/build/playstationportable/lib
LIBS += -lmruby -lm
PSP_EBOOT = RubyProbe.PBP
PSP_EBOOT_SFO = RubyProbe.SFO
EXTRA_TARGETS = $(PSP_EBOOT)
PSP_EBOOT_TITLE = RGSS Ruby Probe
endif

PSPSDK := $(shell psp-config --pspsdk-path)
include $(PSPSDK)/lib/build.mak

ifdef MRUBY_DIR
probe-ruby.o: probe.c
	$(CC) $(CFLAGS) -DWITH_MRUBY -c -o $@ $<
endif
