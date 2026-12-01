#pragma once

#include <stddef.h>

// Runs a public CANN Kit depthwise-convolution probe. Returns zero only when
// synchronous execution succeeds and all 64 FP32 outputs match the reference.
// Writes bounded diagnostic text; hardware tracing is not part of this probe.
int RunCannSingleOpProbe(char *log, size_t capacity);
