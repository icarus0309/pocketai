#pragma once
#include <stddef.h>

struct ProbeResult {
    int code;
    char *log;
    size_t length;
    size_t capacity;
};

// Run on a worker thread. Caller frees result->log using free().
void RunCapabilityProbe(bool runAdd, ProbeResult *result);
