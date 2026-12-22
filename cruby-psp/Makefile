TARGET = mmap-probe
OBJS = check.o mman.o
CFLAGS = -O2 -G0 -Wall -Wextra -Werror
LIBS = -lpthread
BUILD_PRX = 1
EXTRA_TARGETS = EBOOT.PBP
PSP_EBOOT_TITLE = PSP Anonymous Mapping Probe

PSPSDK := $(shell psp-config --pspsdk-path)
include $(PSPSDK)/lib/build.mak

check.o mman.o: sys/mman.h
