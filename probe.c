#include <pspdebug.h>
#include <pspkernel.h>
#include <stdint.h>
#include <stdio.h>
#include <zlib.h>

#ifdef WITH_MRUBY
#include <stddef.h>
#include <stdlib.h>
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/compile.h>
#endif

PSP_MODULE_INFO("RGSS Script Probe", PSP_MODULE_USER, 1, 0);
PSP_MAIN_THREAD_ATTR(PSP_THREAD_ATTR_USER);

#define DATA_DIR "ms0:/PSP/GAME/RGSSPROBE/"
#define SCRIPT_CAPACITY (128 * 1024)

static unsigned char compressed[SCRIPT_CAPACITY];
static unsigned char source[SCRIPT_CAPACITY];

/* Ruby Marshal encodes small integers in a byte and larger ones little-endian. */
static int read_nonnegative(FILE *file, uint32_t *value)
{
    int tag = fgetc(file);
    *value = 0;
    if (tag < 0 || tag >= 128)
        return 0;
    if (tag >= 5) {
        *value = tag - 5;
        return 1;
    }
    for (int i = 0; i < tag; ++i) {
        int byte = fgetc(file);
        if (byte == EOF)
            return 0;
        *value |= (uint32_t)byte << (8 * i);
    }
    return 1;
}

static int read_first_script(FILE *file, char *name, size_t name_capacity,
                             uint32_t *entries, uLongf *source_size)
{
    uint32_t fields, id, name_size, size;
    if (fgetc(file) != 4 || fgetc(file) != 8 || fgetc(file) != '[' ||
        !read_nonnegative(file, entries) || *entries == 0 ||
        fgetc(file) != '[' || !read_nonnegative(file, &fields) || fields != 3 ||
        fgetc(file) != 'i' || !read_nonnegative(file, &id) ||
        fgetc(file) != '"' || !read_nonnegative(file, &name_size) ||
        name_size >= name_capacity || fread(name, 1, name_size, file) != name_size ||
        fgetc(file) != '"' || !read_nonnegative(file, &size) ||
        size > sizeof(compressed) || fread(compressed, 1, size, file) != size)
        return 0;

    name[name_size] = '\0';
    *source_size = sizeof(source);
    return uncompress(source, source_size, compressed, size) == Z_OK;
}

#ifdef WITH_MRUBY
typedef union {
    max_align_t alignment;
    size_t size;
} AllocationHeader;

typedef struct {
    size_t live;
    size_t peak;
} RubyMemory;

static void *ruby_alloc(mrb_state *ruby, void *pointer, size_t size, void *context)
{
    (void)ruby;
    RubyMemory *memory = context;
    AllocationHeader *header = pointer ? (AllocationHeader *)pointer - 1 : NULL;
    size_t old_size = header ? header->size : 0;
    if (!size) {
        free(header);
        memory->live -= old_size;
        return NULL;
    }
    if (size > SIZE_MAX - sizeof(*header))
        return NULL;

    AllocationHeader *replacement = realloc(header, sizeof(*header) + size);
    if (!replacement)
        return NULL;
    replacement->size = size;
    memory->live = memory->live - old_size + size;
    if (memory->live > memory->peak)
        memory->peak = memory->live;
    return replacement + 1;
}

static int execute_script(uLongf source_size, char *result, size_t result_size)
{
    RubyMemory memory = {0};
    mrb_state *ruby = mrb_open_allocf(ruby_alloc, &memory);
    if (!ruby) {
        snprintf(result, result_size, "FAIL: mruby initialization");
        return 0;
    }

    mrb_load_nstring(ruby, (const char *)source, source_size);
    mrb_value dimensions = mrb_nil_value();
    if (!ruby->exc)
        dimensions = mrb_load_string(ruby, "[DEFAULTSCREENWIDTH, DEFAULTSCREENHEIGHT]");

    int passed = 0;
    if (!ruby->exc && mrb_array_p(dimensions)) {
        mrb_value width = mrb_ary_ref(ruby, dimensions, 0);
        mrb_value height = mrb_ary_ref(ruby, dimensions, 1);
        if (mrb_integer_p(width) && mrb_integer_p(height)) {
            snprintf(result, result_size,
                     "PASS: Settings executed; display %ldx%ld; mruby peak %lu bytes",
                     (long)mrb_integer(width), (long)mrb_integer(height),
                     (unsigned long)memory.peak);
            passed = 1;
        }
    }
    if (!passed) {
        snprintf(result, result_size, "FAIL: Settings evaluation (%s)",
                 ruby->exc ? mrb_obj_classname(ruby, mrb_obj_value(ruby->exc))
                           : "missing display dimensions");
    }
    mrb_close(ruby);
    return passed;
}
#endif

int main(void)
{
    char name[128];
    char result[256];
    uint32_t entries;
    uLongf source_size;
    FILE *scripts = fopen(DATA_DIR "Scripts.rxdata", "rb");
    int passed = scripts && read_first_script(scripts, name, sizeof(name), &entries, &source_size);
    if (passed) {
        unsigned long checksum = crc32(0, source, source_size);
        snprintf(result, sizeof(result),
                 "PASS: %lu script entries; first section '%s', %lu bytes, CRC32 %08lx",
                 (unsigned long)entries, name, (unsigned long)source_size, checksum);
    } else {
        snprintf(result, sizeof(result), "FAIL: %s",
                 scripts ? "invalid or unsupported RGSS script data" : "Scripts.rxdata missing");
    }
    if (scripts)
        fclose(scripts);
#ifdef WITH_MRUBY
    if (passed)
        passed = execute_script(source_size, result, sizeof(result));
#endif

    FILE *log = fopen(DATA_DIR "result.txt", "w");
    if (log) {
        fprintf(log, "%s\n", result);
        fclose(log);
    }
    pspDebugScreenInit();
    pspDebugScreenPrintf("%s\n", result);
    sceKernelDelayThread(2000000);
    sceKernelExitGame();
    return passed ? 0 : 1;
}
