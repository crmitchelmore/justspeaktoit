#ifndef JSTI_DESKTOP_CONFIGURATION_CAPACITY_H
#define JSTI_DESKTOP_CONFIGURATION_CAPACITY_H

#include <stddef.h>

#define JSTI_MAXIMUM_CONFIGURATION_FIELDS 96

static inline int jsti_configuration_count_valid(size_t count) {
    return count > 0 && count <= JSTI_MAXIMUM_CONFIGURATION_FIELDS;
}

#endif
