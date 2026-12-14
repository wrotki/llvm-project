//===-- tsan_interceptors_libdispatch.h -------------------------*- C++ -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file is a part of ThreadSanitizer (TSan), a race detector.
//
// Synchronization helpers for libdispatch queues.
//===----------------------------------------------------------------------===//
#ifndef TSAN_INTERCEPTORS_LIBDISPATCH_H
#define TSAN_INTERCEPTORS_LIBDISPATCH_H

#include "tsan_defs.h"

namespace __tsan {

// Models a callback running on queue and its target queues. Call with
// acquire=true before and acquire=false after the callback, with the same
// queue and is_barrier both times.
void DispatchSyncQueue(ThreadState* thr, uptr pc, void* queue, bool acquire,
                       bool is_barrier = false);

}  // namespace __tsan

#endif  // TSAN_INTERCEPTORS_LIBDISPATCH_H
