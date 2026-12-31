#include "tinyasr_gcd.h"

#include <dispatch/dispatch.h>
#include <sys/sysctl.h>

static void gcd_parallel_for(void *user, size_t count, tinyasr_task task, void *ctx) {
  (void)user;
  dispatch_apply_f(count, DISPATCH_APPLY_AUTO, ctx, task);
}

uint32_t tinyasr_use_gcd(tinyasr_models *models) {
  int32_t cores = 0;
  size_t size = sizeof(cores);
  if (sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, NULL, 0) != 0 || cores < 1) {
    cores = 1;
  }
  tinyasr_set_parallel_for(models, gcd_parallel_for, NULL, (uint32_t)cores);
  return (uint32_t)cores;
}
