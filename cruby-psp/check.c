#include "sys/mman.h"

#include <errno.h>
#include <pspdebug.h>
#include <pspkernel.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

PSP_MODULE_INFO("PSP Mapping Probe", PSP_MODULE_USER, 1, 0);
PSP_MAIN_THREAD_ATTR(PSP_THREAD_ATTR_USER);

static const char *check_mappings(void)
{
    const size_t length = 2 * PSP_MAPPING_ALIGNMENT;
    unsigned char *memory = mmap(NULL, length, PROT_READ | PROT_WRITE,
                                 MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (memory == MAP_FAILED)
        return "FAIL: allocation";
    if ((uintptr_t)memory % PSP_MAPPING_ALIGNMENT)
        return "FAIL: alignment";
    for (size_t i = 0; i < length; i++) {
        if (memory[i] != 0)
            return "FAIL: zero initialization";
    }

    memset(memory, 0x5a, length);
    if (munmap(memory + PSP_MAPPING_ALIGNMENT, PSP_MAPPING_ALIGNMENT) != -1 ||
        errno != EINVAL || memory[length - 1] != 0x5a)
        return "FAIL: rejecting partial unmap";
    if (munmap(memory, length) != 0)
        return "FAIL: complete unmap";
    if (mmap(NULL, length, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0) != MAP_FAILED ||
        errno != ENOTSUP)
        return "FAIL: rejecting unsupported protection";
    return "PASS: anonymous allocation, alignment, zeroing and complete release";
}

int main(void)
{
    const char *result = check_mappings();
    FILE *log = fopen("ms0:/PSP/GAME/MMAPPROBE/result.txt", "w");
    if (log) {
        fprintf(log, "%s\n", result);
        fclose(log);
    }
    pspDebugScreenInit();
    pspDebugScreenPrintf("%s\n", result);
    sceKernelDelayThread(1000000);
    sceKernelExitGame();
    return 0;
}
