/* Minimal process interfaces for the single-process CRuby boot probe. */
#include "sys/mman.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <unistd.h>

long sysconf(int name)
{
    switch (name) {
    case _SC_PAGESIZE:
        return PSP_MAPPING_ALIGNMENT;
    case _SC_NPROCESSORS_ONLN:
    case _SC_NPROCESSORS_CONF:
        return 1;
    default:
        errno = EINVAL;
        return -1;
    }
}

gid_t getgid(void)
{
    return 1000;
}

gid_t getegid(void)
{
    return getgid();
}

pid_t getppid(void)
{
    return 0;
}

pid_t waitpid(pid_t pid, int *status, int options)
{
    (void)pid;
    (void)status;
    (void)options;
    errno = ECHILD;
    return -1;
}

void endpwent(void)
{
}

int chown(const char *path, uid_t owner, gid_t group)
{
    (void)path;
    (void)owner;
    (void)group;
    errno = ENOSYS;
    return -1;
}

mode_t umask(mode_t mode)
{
    (void)mode;
    errno = ENOSYS;
    return (mode_t)-1;
}

int getrusage(int who, struct rusage *usage)
{
    (void)who;
    if (usage)
        *usage = (struct rusage){0};
    errno = ENOSYS;
    return -1;
}

ssize_t pread(int fd, void *buffer, size_t count, off_t offset)
{
    (void)fd;
    (void)buffer;
    (void)count;
    (void)offset;
    errno = ENOSYS;
    return -1;
}

ssize_t pwrite(int fd, const void *buffer, size_t count, off_t offset)
{
    (void)fd;
    (void)buffer;
    (void)count;
    (void)offset;
    errno = ENOSYS;
    return -1;
}

FILE *__wrap_popen(const char *command, const char *mode)
{
    (void)command;
    (void)mode;
    errno = ENOSYS;
    return NULL;
}

int __wrap_pclose(FILE *stream)
{
    (void)stream;
    errno = ENOSYS;
    return -1;
}
