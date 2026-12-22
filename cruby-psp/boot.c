#include <errno.h>
#include <malloc.h>
#include <pspctrl.h>
#include <pspdebug.h>
#include <pspkernel.h>
#include <psppower.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#include "ruby.h"
#include "ruby/encoding.h"
#include "psp_rgss.inc"

void Init_zlib(void);

PSP_MODULE_INFO("GS Vitro PSP Test", PSP_MODULE_USER, 1, 0);
PSP_MAIN_THREAD_ATTR(PSP_THREAD_ATTR_USER);
PSP_MAIN_THREAD_STACK_SIZE_KB(512);

/* Avoid quietly redirecting to an incorrect PSP file descriptor. */
int dup2(int old_descriptor, int new_descriptor)
{
    (void)old_descriptor;
    (void)new_descriptor;
    errno = ENOSYS;
    return -1;
}

#define GAME_DIR "ms0:/PSP/GAME/CRUBYBOOT/"

static int drawing_game;

static void checkpoint(const char *message)
{
    FILE *log = fopen(GAME_DIR "result.txt", "a");
    if (log) {
        fprintf(log, "%s\n", message);
        fclose(log);
    }
    if (!drawing_game)
        pspDebugScreenPrintf("%s\n", message);
}


#include "psp_graphics.inc"
#include "psp_audio.inc"

static VALUE run_archive(VALUE packed)
{
    VALUE entries = rb_marshal_load(packed);
    rb_str_resize(packed, 0);
    Check_Type(entries, T_ARRAY);
    VALUE binding = rb_const_get(rb_cObject, rb_intern("TOPLEVEL_BINDING"));
    ID evaluate = rb_intern("eval");
    ID normalize = rb_intern("normalize_source");
    VALUE compatibility = rb_const_get(rb_cObject, rb_intern("PSPArchive"));
    const uLongf capacity = 1024 * 1024;
    VALUE scratch = rb_str_new(NULL, capacity);
    char message[192];

    snprintf(message, sizeof(message), "Loaded %ld GS Vitro script entries", RARRAY_LEN(entries));
    checkpoint(message);

    for (long i = 0; i < RARRAY_LEN(entries); i++) {
        VALUE entry = rb_ary_entry(entries, i);
        Check_Type(entry, T_ARRAY);
        VALUE name = rb_ary_entry(entry, 1);
        VALUE compressed = rb_ary_entry(entry, 2);
        Check_Type(name, T_STRING);
        Check_Type(compressed, T_STRING);
        int compiler = RSTRING_LEN(name) == 8 && memcmp(RSTRING_PTR(name), "Compiler", 8) == 0;
        if (i % 16 == 0 || i == 226 || compiler || i + 1 == RARRAY_LEN(entries)) {
            snprintf(message, sizeof(message), "Script %ld of %ld: %.*s", i + 1, RARRAY_LEN(entries),
                     (int)(RSTRING_LEN(name) < 100 ? RSTRING_LEN(name) : 100), RSTRING_PTR(name));
            checkpoint(message);
            if (drawing_game && i >= 226) {
                clear_frame(Qnil);
                pspDebugScreenSetOffset((int)((uintptr_t)back_buffer - video_memory));
                pspDebugScreenSetXY(2, 13);
                pspDebugScreenPrintf("Loading GS Vitro... %ld / %ld", i + 1, RARRAY_LEN(entries));
                present_frame(Qnil);
                pspDebugScreenSetOffset(0);
            }
        }
        if (i % 32 == 0) {
            struct mallinfo memory = mallinfo();
            snprintf(message, sizeof(message), "Heap: %lu KiB used, %lu KiB allocator free",
                     (unsigned long)(memory.uordblks / 1024),
                     (unsigned long)(memory.fordblks / 1024));
            checkpoint(message);
        }

        uLongf length = capacity;
        if (uncompress((Bytef *)RSTRING_PTR(scratch), &length,
                       (const Bytef *)RSTRING_PTR(compressed), RSTRING_LEN(compressed)) != Z_OK)
            rb_raise(rb_eRuntimeError, "Unable to decompress script within the probe's 1 MiB limit");

        VALUE source = rb_utf8_str_new(RSTRING_PTR(scratch), length);
        source = rb_funcall(compatibility, normalize, 2, name, source);
        rb_ary_store(entries, i, Qnil);
        if (i + 1 == RARRAY_LEN(entries)) {
            rb_str_resize(scratch, 0);
            rb_gc_start();
        }
        if (compiler)
            checkpoint("Compiler: evaluating Ruby source");
        rb_funcall(binding, evaluate, 2, source, name);
        if (compiler)
            checkpoint("Compiler: evaluation finished");
    }

    checkpoint("PASS: evaluated all GS Vitro script entries");
    return Qnil;
}

static VALUE report_archive_error(VALUE error)
{
    checkpoint(rb_obj_classname(error));
    VALUE message = rb_obj_as_string(error);
    checkpoint(StringValueCStr(message));
    VALUE trace = rb_funcall(error, rb_intern("backtrace"), 0);
    if (RB_TYPE_P(trace, T_ARRAY)) {
        long length = RARRAY_LEN(trace);
        for (long i = 0; i < length && i < 12; ++i) {
            VALUE frame = rb_ary_entry(trace, i);
            checkpoint(StringValueCStr(frame));
        }
    }
    return Qnil;
}

static int probe_archive(void)
{
    FILE *file = fopen(GAME_DIR "Scripts.rxdata", "rb");
    if (!file)
        file = fopen(GAME_DIR "Data/Scripts.rxdata", "rb");
    if (!file)
        return 1;

    const size_t limit = 4 * 1024 * 1024;
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        checkpoint("FAIL: seeking script archive");
        return 0;
    }
    long size = ftell(file);
    if (size <= 0 || (unsigned long)size > limit || fseek(file, 0, SEEK_SET) != 0) {
        fclose(file);
        checkpoint("FAIL: script archive size outside probe limits");
        return 0;
    }

    VALUE packed = rb_str_new(NULL, size);
    size_t bytes = fread(RSTRING_PTR(packed), 1, (size_t)size, file);
    fclose(file);
    if (bytes != (size_t)size) {
        checkpoint("FAIL: reading script archive");
        return 0;
    }

    int state = 0;
    rb_protect(run_archive, packed, &state);
    if (state) {
        char status[80];
        snprintf(status, sizeof(status), "Archive stopped with Ruby state %d", state);
        checkpoint(status);
        VALUE error = rb_errinfo();
        if (!RB_SPECIAL_CONST_P(error) && RBASIC_CLASS(error)) {
            int report_state = 0;
            rb_protect(report_archive_error, error, &report_state);
            if (report_state)
                checkpoint("Archive error details unavailable");
        }
        checkpoint("FAIL: script archive startup stopped");
    }
    return state == 0;
}

static int exit_requested(int arg1, int arg2, void *context)
{
    (void)arg1;
    (void)arg2;
    (void)context;
    sceKernelExitGame();
    return 0;
}

static int home_callback_thread(SceSize size, void *argument)
{
    (void)size;
    (void)argument;
    SceUID cb = sceKernelCreateCallback("Vitro exit", exit_requested, NULL);
    if (cb < 0 || sceKernelRegisterExitCallback(cb) < 0) {
        checkpoint("WARN: HOME callback registration failed");
        return -1;
    }
    sceKernelSleepThreadCB();
    return 0;
}

int main(int argc, char **argv)
{
    pspDebugScreenInit();
    FILE *log = fopen(GAME_DIR "result.txt", "w");
    if (log)
        fclose(log);
    checkpoint("CRuby EBOOT entered main");
    SceUID callbacks = sceKernelCreateThread("Vitro HOME", home_callback_thread, 0x11,
                                             4096, PSP_THREAD_ATTR_USER, NULL);
    if (callbacks < 0 || sceKernelStartThread(callbacks, 0, NULL) < 0)
        checkpoint("WARN: HOME callback thread unavailable");
    scePowerSetClockFrequency(333, 333, 166);
    char clocks[96];
    snprintf(clocks, sizeof(clocks), "Clock: CPU %d MHz, bus %d MHz",
             scePowerGetCpuClockFrequencyInt(), scePowerGetBusClockFrequencyInt());
    checkpoint(clocks);
    ruby_sysinit(&argc, &argv);
    setenv("RUBY_GC_HEAP_FREE_SLOTS", "512", 0);
    setenv("RUBY_GC_HEAP_FREE_SLOTS_MIN_RATIO", "0.05", 0);
    setenv("RUBY_GC_HEAP_FREE_SLOTS_GOAL_RATIO", "0.12", 0);
    setenv("RUBY_GC_HEAP_GROWTH_FACTOR", "1.2", 0);
    setenv("RUBY_GC_MALLOC_LIMIT", "1048576", 0);
    setenv("RUBY_GC_MALLOC_LIMIT_MAX", "4194304", 0);
    RUBY_INIT_STACK;
    if (ruby_setup()) {
        checkpoint("FAIL: ruby_setup");
        return 1;
    }
    checkpoint("CRuby VM initialized");

    /* ruby_setup alone leaves Ruby's builtin methods and prelude unloaded. */
    char *options[] = {"ruby", "--disable=gems,did_you_mean,error_highlight", "-e", "nil", NULL};
    void *node = ruby_options(4, options);
    int option_status = 0;
    if (!ruby_executable_node(node, &option_status) || ruby_exec_node(node)) {
        checkpoint("FAIL: initializing Ruby builtins");
        return 1;
    }
    Init_zlib();
    rb_provide("zlib.so");
    checkpoint("CRuby builtins initialized");

    int state = 0;
    VALUE answer = rb_eval_string_protect("6 * 7", &state);
    if (state || answer != INT2FIX(42)) {
        checkpoint("FAIL: Ruby evaluation");
        return 1;
    }
    checkpoint("PASS: CRuby evaluated 6 * 7 = 42");
    const char *settings_path = GAME_DIR "Settings.rb";
    if (access(settings_path, R_OK) == 0) {
        /* PSP device paths go through newlib, outside Ruby's Unix load-path logic. */
        FILE *settings = fopen(settings_path, "rb");
        if (!settings) {
            checkpoint("FAIL: opening GS Vitro Settings");
            return 1;
        }
        const size_t capacity = 64 * 1024;
        char *source = malloc(capacity);
        if (!source) {
            fclose(settings);
            checkpoint("FAIL: allocating Settings buffer");
            return 1;
        }
        size_t length = fread(source, 1, capacity, settings);
        int complete = feof(settings) && !ferror(settings);
        fclose(settings);
        if (length == 0 || !complete) {
            free(source);
            checkpoint("FAIL: reading GS Vitro Settings");
            return 1;
        }
        source[length] = '\0';
        rb_eval_string_protect(source, &state);
        free(source);
        if (state) {
            VALUE error = rb_errinfo();
            checkpoint(rb_obj_classname(error));
            checkpoint("FAIL: GS Vitro Settings execution");
            return 1;
        }
        answer = rb_eval_string_protect("[DEFAULTSCREENWIDTH, DEFAULTSCREENHEIGHT] == [512, 384]",
                                        &state);
        if (state || answer != Qtrue) {
            checkpoint("FAIL: GS Vitro Settings dimensions");
            return 1;
        }
        checkpoint("PASS: GS Vitro Settings executed under CRuby (512x384)");
    }
    init_graphics();
    init_audio();
    rb_eval_string_protect(rgss_startup, &state);
    if (state) {
        checkpoint("FAIL: initializing RGSS bindings");
        return 1;
    }

    if (access(GAME_DIR "test-sprite.png", R_OK) == 0) {
        pspDebugScreenClear();
        pspDebugScreenSetXY(0, 0);
        checkpoint("GS Vitro PSP sprite test");
        answer = rb_eval_string_protect(
            "sprite = Sprite.new; sprite.bitmap = Bitmap.new('" GAME_DIR "test-sprite.png'); "
            "sprite.x = 192; sprite.y = 100; sprite.draw == 96 * 64", &state);
        if (state || answer != Qtrue) {
            if (state) {
                VALUE message = rb_obj_as_string(rb_errinfo());
                checkpoint(StringValueCStr(message));
            }
            checkpoint("FAIL: RGSS sprite display");
            sceKernelDelayThread(5000000);
            return 1;
        }
        checkpoint("PASS: RGSS Sprite drew 6144 pixels from PNG");
        answer = rb_eval_string_protect(
            "sprite = Sprite.new(Viewport.new(0, 0, 48, 32)); "
            "sprite.bitmap = Bitmap.new('" GAME_DIR "test-sprite.png'); sprite.y = 64; "
            "sprite.viewport.oy = 64; sprite.draw == 48 * 32", &state);
        if (state || answer != Qtrue) {
            if (state) {
                VALUE message = rb_obj_as_string(rb_errinfo());
                checkpoint(StringValueCStr(message));
            }
            checkpoint("FAIL: RGSS viewport clipping");
            return 1;
        }
        checkpoint("PASS: RGSS viewport clipped bitmap to 1536 pixels");
        pspDebugScreenPrintf("Press X to test startup scripts, or wait 10 seconds.\n");
        for (int frame = 0; frame < 600; frame++) {
            SceCtrlData pad = {0};
            sceCtrlPeekBufferPositive(&pad, 1);
            if (pad.Buttons & PSP_CTRL_CROSS)
                break;
            sceDisplayWaitVblankStart();
        }
        pspDebugScreenClear();
        pspDebugScreenSetXY(0, 0);
    }

    if (chdir(GAME_DIR) != 0)
        checkpoint("WARN: could not set game data directory");
    mkdir(GAME_DIR "Temp", 0777);
    setenv("TEMP", GAME_DIR "Temp", 1);
    int started = probe_archive();
    if (!started)
        sceKernelDelayThread(5000000);

    sceKernelDelayThread(1000000);
    sceKernelExitGame();
    return started ? 0 : 1;
}
