// RUN: %clangxx_tsan %s -o %t
// RUN: %run %t 2>&1 | FileCheck %s --implicit-check-not='ThreadSanitizer'

// UNSUPPORTED: ios

#include <Block.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <unistd.h>
#include <xpc/xpc.h>

struct XpcPair {
  xpc_connection_t listener;
  xpc_connection_t client;
};

static XpcPair make_pair(dispatch_queue_t listener_q, dispatch_queue_t peer_q,
                         bool target_after_handler,
                         xpc_handler_t peer_handler) {
  xpc_connection_t listener = xpc_connection_create(NULL, listener_q);
  xpc_handler_t ph = Block_copy(peer_handler);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION)
      return;
    if (target_after_handler) {
      xpc_connection_set_event_handler(peer, ph);
      if (peer_q)
        xpc_connection_set_target_queue(peer, peer_q);
    } else {
      if (peer_q)
        xpc_connection_set_target_queue(peer, peer_q);
      xpc_connection_set_event_handler(peer, ph);
    }
    xpc_connection_activate(peer);
  });
  Block_release(ph);
  xpc_connection_activate(listener);

  xpc_endpoint_t ep = xpc_endpoint_create(listener);
  xpc_connection_t client = xpc_connection_create_from_endpoint(ep);
  xpc_release(ep);
  xpc_connection_set_event_handler(client, ^(xpc_object_t e) {
    (void)e;
  });
  xpc_connection_activate(client);
  return {listener, client};
}

static void destroy_pair(XpcPair pair) {
  xpc_connection_cancel(pair.client);
  xpc_connection_cancel(pair.listener);
  xpc_release(pair.client);
  xpc_release(pair.listener);
}

static void send_msg(xpc_connection_t client, int64_t val) {
  xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_int64(m, "k", val);
  xpc_connection_send_message(client, m);
  xpc_release(m);
}

static void wait_relaxed(int *flag, int target) {
  while (__atomic_load_n(flag, __ATOMIC_RELAXED) < target)
    usleep(1000);
}

static void test_queue_ordering(bool use_workloop, bool target_after_handler) {
  static long val;
  static int ran;
  val = 0;
  __atomic_store_n(&ran, 0, __ATOMIC_RELAXED);

  dispatch_queue_t q =
      use_workloop
          ? (dispatch_queue_t)dispatch_workloop_create("xpc.test.wl")
          : dispatch_queue_create("xpc.test.serial", DISPATCH_QUEUE_SERIAL);

  XpcPair pair = make_pair(q, q, target_after_handler, ^(xpc_object_t msg) {
    if (xpc_get_type(msg) == XPC_TYPE_DICTIONARY) {
      val += 5;
      __atomic_store_n(&ran, 1, __ATOMIC_RELAXED);
    }
  });

  dispatch_async_and_wait(q, ^{
    val = 10;
  });
  send_msg(pair.client, 1);

  wait_relaxed(&ran, 1);

  __block long seen = 0;
  dispatch_async_and_wait(q, ^{
    seen = val;
    val += 1;
  });
  if (!use_workloop) {
    dispatch_sync(q, ^{
      seen = val;
    });
  } else {
    dispatch_async_and_wait(q, ^{
      seen = val;
    });
  }

  destroy_pair(pair);
  dispatch_release(q);
  fprintf(stderr, "queue_ordering(wl=%d,after=%d): seen=%ld\n", use_workloop,
          target_after_handler, seen);
}

static void test_target_hierarchy() {
  static long hval;
  static int ran;
  hval = 0;
  __atomic_store_n(&ran, 0, __ATOMIC_RELAXED);

  dispatch_queue_t outer =
      dispatch_queue_create("xpc.test.outer", DISPATCH_QUEUE_SERIAL);
  dispatch_queue_t inner =
      dispatch_queue_create("xpc.test.inner", DISPATCH_QUEUE_CONCURRENT);
  dispatch_set_target_queue(inner, outer);

  XpcPair pair = make_pair(inner, inner, false, ^(xpc_object_t msg) {
    if (xpc_get_type(msg) == XPC_TYPE_DICTIONARY) {
      hval += 23;
      __atomic_store_n(&ran, 1, __ATOMIC_RELAXED);
    }
  });

  dispatch_sync(outer, ^{
    hval = 100;
  });
  send_msg(pair.client, 1);

  wait_relaxed(&ran, 1);

  __block long seen = 0;
  dispatch_async_and_wait(outer, ^{
    seen = hval;
  });

  destroy_pair(pair);
  dispatch_release(inner);
  dispatch_release(outer);
  fprintf(stderr, "target_hierarchy: seen=%ld\n", seen);
}

static void test_concurrent_queue_barrier() {
  static long bval;
  static int ran;
  bval = 0;
  __atomic_store_n(&ran, 0, __ATOMIC_RELAXED);

  dispatch_queue_t cq =
      dispatch_queue_create("xpc.test.cq.barrier", DISPATCH_QUEUE_CONCURRENT);

  XpcPair pair = make_pair(cq, cq, false, ^(xpc_object_t msg) {
    if (xpc_get_type(msg) == XPC_TYPE_DICTIONARY) {
      bval += 5;
      __atomic_store_n(&ran, 1, __ATOMIC_RELAXED);
    }
  });

  dispatch_barrier_sync(cq, ^{
    bval = 10;
  });
  send_msg(pair.client, 1);

  wait_relaxed(&ran, 1);

  __block long seen = 0;
  dispatch_barrier_sync(cq, ^{
    seen = bval;
  });

  destroy_pair(pair);
  dispatch_release(cq);
  fprintf(stderr, "concurrent_queue_barrier: seen=%ld\n", seen);
}

int main() {
  test_queue_ordering(/*use_workloop=*/false, /*target_after_handler=*/false);
  test_queue_ordering(/*use_workloop=*/true, /*target_after_handler=*/false);
  test_queue_ordering(/*use_workloop=*/false, /*target_after_handler=*/true);
  test_target_hierarchy();
  test_concurrent_queue_barrier();
  fprintf(stderr, "Done.\n");
  return 0;
}

// CHECK: queue_ordering(wl=0,after=0): seen=16
// CHECK: queue_ordering(wl=1,after=0): seen=16
// CHECK: queue_ordering(wl=0,after=1): seen=16
// CHECK: target_hierarchy: seen=123
// CHECK: concurrent_queue_barrier: seen=15
// CHECK: Done.
