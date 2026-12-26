// Compte les verrous et les entrées-sorties fichier pris par le code du moteur dans un fil audio (rôle 1).
// Chargé par DYLD_INSERT_LIBRARIES ; l'hôte règle le rôle du fil et ouvre le comptage.
#include <execinfo.h>
#include <stdlib.h>
#include <pthread.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/uio.h>
static __thread int role; static atomic_int on; static atomic_long locks, io;
void spy_role (int r) { role = r; }
void spy_on (int v) { atomic_store (&on, v); }
void spy_counts (long* o) { o[0] = atomic_load (&locks); o[1] = atomic_load (&io); }
// OP_ALLOC_TRACE : d'où vient chaque prise.
static void hit (atomic_long* c) {
    if (role != 1 || ! atomic_load_explicit (&on, memory_order_relaxed)) return;
    atomic_fetch_add_explicit (c, 1, memory_order_relaxed);
    if (getenv ("OP_ALLOC_TRACE")) { role = 0; void* pc[12]; const int n = backtrace (pc, 12); backtrace_symbols_fd (pc + 1, n - 1, 2); role = 1; }
}
#define SPY(ret, name, args, call, c) static ret my_##name args { hit (c); return name call; } \
    __attribute__ ((used, section ("__DATA,__interpose"))) static struct { const void *a, *b; } i_##name = { (const void*) my_##name, (const void*) name };
SPY (int, pthread_mutex_lock, (pthread_mutex_t* m), (m), &locks)
SPY (int, pthread_mutex_trylock, (pthread_mutex_t* m), (m), &locks)
SPY (int, pthread_rwlock_rdlock, (pthread_rwlock_t* m), (m), &locks)
SPY (int, pthread_rwlock_wrlock, (pthread_rwlock_t* m), (m), &locks)
SPY (int, pthread_cond_wait, (pthread_cond_t* c, pthread_mutex_t* m), (c, m), &locks)
SPY (void, os_unfair_lock_lock, (os_unfair_lock_t m), (m), &locks)
SPY (ssize_t, write, (int f, const void* b, size_t n), (f, b, n), &io)
SPY (ssize_t, pwrite, (int f, const void* b, size_t n, off_t o), (f, b, n, o), &io)
SPY (ssize_t, read, (int f, void* b, size_t n), (f, b, n), &io)
