"""Apply PSP boot-probe changes to a configured CRuby 3.4.9 cross-build."""
import pathlib
import sys

source, build = map(pathlib.Path, sys.argv[1:])

def replace(path, previous, updated):
    content = path.read_text()
    if updated in content:
        return
    if previous not in content:
        raise SystemExit(f"Expected configuration or source line missing in {path}")
    path.write_text(content.replace(previous, updated, 1))

config, = (build / ".ext/include").glob("*/ruby/config.h")
replace(config, '"thread_pthread.h"', '"thread_none.h"')
replace(config, '"thread_pthread.c"', '"thread_none.c"')
replace(config, '#define DEVT2NUM(v) SHORT2NUM(v)', '#define DEVT2NUM(v) INT2NUM(v)')
replace(source / "io.c", '#include "internal.h"',
        '#include "internal.h"\n#ifdef __psp__\n#include <sys/socket.h>\n#endif')
replace(source / "cont.c", '#else\n        if (mprotect(page,',
        '#elif !defined(__psp__)\n        if (mprotect(page,')
replace(source / "cont.c", '#ifdef COROUTINE_LIMITED_ADDRESS_SPACE',
        '#if defined(COROUTINE_LIMITED_ADDRESS_SPACE) || defined(__psp__)')
replace(source / "gc/default/default.c", "#if defined(__wasi__) /* WebAssembly doesn't support signals */",
        "#if defined(__wasi__) || defined(__psp__) /* No guard-page signal support. */")
replace(source / "thread_none.h", "#define RB_THREAD_LOCAL_SPECIFIER",
        "#undef RB_THREAD_LOCAL_SPECIFIER\n#define RB_THREAD_LOCAL_SPECIFIER")
replace(source / "thread_none.c",
        "(void)clock_nanosleep(CLOCK_REALTIME, 0, rb_hrtime2timespec(&ts, rel), NULL);",
        """#ifdef __psp__
    (void)nanosleep(rb_hrtime2timespec(&ts, rel), NULL);
#else
    (void)clock_nanosleep(CLOCK_REALTIME, 0, rb_hrtime2timespec(&ts, rel), NULL);
#endif""")
replace(source / "addr2line.c", '#include "ruby/internal/config.h"',
        '#include "ruby/internal/config.h"\n#ifdef __psp__\n#undef USE_ELF\n#endif')
replace(source / "thread.c", "#if defined(HAVE_WORKING_FORK)\n\nstatic void\nrb_thread_atfork_internal",
        "#if defined(HAVE_WORKING_FORK) && !defined(__psp__)\n\nstatic void\nrb_thread_atfork_internal")
replace(source / "addr2line.c", "#error not supported",
        "#ifndef __psp__\n#error not supported\n#endif")
replace(source / "compile.c",
        "ibf_dump_object_list(dump, &header.global_object_list_offset, &header.global_object_list_size);",
        """unsigned int global_object_list_size;
    ibf_dump_object_list(dump, &header.global_object_list_offset, &global_object_list_size);
    header.global_object_list_size = global_object_list_size;""")
replace(source / "process.c", '#include "ruby/internal/config.h"',
        '#include "ruby/internal/config.h"\n#ifdef __psp__\n#undef HAVE_FORK\n#undef HAVE_WORKING_FORK\n#endif')
for filename in ("io.c", "ruby.c"):
    replace(source / filename, '#include "ruby/internal/config.h"',
            '#include "ruby/internal/config.h"\n#ifdef __psp__\n#undef HAVE_WORKING_FORK\n#endif')
replace(source / "thread_none.c", "#include <time.h>",
        "#include <time.h>\n#ifdef __psp__\n#include <pspthreadman.h>\n#endif")
replace(source / "thread_none.c",
        "th->ec->machine.stack_start = (VALUE *)rb_wasm_stack_get_base();\n#endif",
        """th->ec->machine.stack_start = (VALUE *)rb_wasm_stack_get_base();
#elif defined(__psp__)
    int remaining = sceKernelGetThreadStackFreeSize(sceKernelGetThreadId());
    th->ec->machine.stack_start = local_in_parent_frame;
    th->ec->machine.stack_end = local_in_parent_frame;
    th->ec->machine.stack_maxsize = remaining > 0 ? (size_t)remaining : 128 * 1024;
#endif""")
replace(source / "io.c",
        "#if defined(HAVE_FCNTL) && defined(F_GETFD) && defined(F_SETFD) && defined(FD_CLOEXEC)\n    int flags, flags2, ret;",
        "#if defined(HAVE_FCNTL) && defined(F_GETFD) && defined(F_SETFD) && defined(FD_CLOEXEC) && !defined(__psp__)\n    int flags, flags2, ret;")
replace(source / "io.c", "#if defined(O_CLOEXEC) && defined(F_GETFD)\n    int flags",
        "#if defined(O_CLOEXEC) && defined(F_GETFD) && !defined(__psp__)\n    int flags")
