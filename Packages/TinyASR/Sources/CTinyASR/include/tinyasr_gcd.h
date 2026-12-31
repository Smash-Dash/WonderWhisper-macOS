#ifndef TINYASR_GCD_H
#define TINYASR_GCD_H

#include "tinyasr.h"

/// Has `models` share its bigger steps out over Grand Central Dispatch, as many at once as this Mac
/// has performance cores. Call it right after loading, before any session or file. Returns how many.
uint32_t tinyasr_use_gcd(tinyasr_models *models);

#endif
