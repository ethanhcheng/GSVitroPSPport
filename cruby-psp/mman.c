#include "sys/mman.h"

#include <errno.h>
#include <malloc.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

typedef struct Mapping {
    void *address;
    size_t length;
    struct Mapping *next;
} Mapping;

static Mapping *mappings;
static pthread_mutex_t mappings_lock = PTHREAD_MUTEX_INITIALIZER;

void *mmap(void *address, size_t length, int protection, int flags, int fd, off_t offset)
{
    if (!length) {
        errno = EINVAL;
        return MAP_FAILED;
    }
    if (address || protection != (PROT_READ | PROT_WRITE) ||
        flags != (MAP_PRIVATE | MAP_ANONYMOUS) || fd != -1 || offset != 0) {
        errno = ENOTSUP;
        return MAP_FAILED;
    }

    Mapping *mapping = malloc(sizeof(*mapping));
    if (!mapping) {
        errno = ENOMEM;
        return MAP_FAILED;
    }
    void *memory = memalign(PSP_MAPPING_ALIGNMENT, length);
    if (!memory) {
        free(mapping);
        errno = ENOMEM;
        return MAP_FAILED;
    }
    memset(memory, 0, length);
    mapping->address = memory;
    mapping->length = length;

    pthread_mutex_lock(&mappings_lock);
    mapping->next = mappings;
    mappings = mapping;
    pthread_mutex_unlock(&mappings_lock);
    return memory;
}

int munmap(void *address, size_t length)
{
    pthread_mutex_lock(&mappings_lock);
    Mapping **entry = &mappings;
    while (*entry && (*entry)->address != address)
        entry = &(*entry)->next;

    Mapping *mapping = *entry;
    if (!mapping || mapping->length != length) {
        pthread_mutex_unlock(&mappings_lock);
        errno = EINVAL;
        return -1;
    }

    *entry = mapping->next;
    pthread_mutex_unlock(&mappings_lock);
    free(mapping->address);
    free(mapping);
    return 0;
}

int mprotect(void *address, size_t length, int protection)
{
    (void)address;
    (void)length;
    (void)protection;
    errno = ENOTSUP;
    return -1;
}
