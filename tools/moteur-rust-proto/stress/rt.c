// Le pont entre l'hôte et RealtimeSanitizer : un fil dans le rôle 1 (le moteur, hors plugins) est en temps réel. Même contrat que ../spy.c. Compilé par tsan.py --rt.
#include <dlfcn.h>
static __thread int in; static void (*enter) (void), (*leave) (void);
void spy_role (int r) {
    if (! enter) { leave = (void (*) (void)) dlsym (RTLD_DEFAULT, "__rtsan_realtime_exit"); enter = (void (*) (void)) dlsym (RTLD_DEFAULT, "__rtsan_realtime_enter"); }
    if (r == 1 && ! in) { in = 1; enter(); } else if (r != 1 && in) { in = 0; leave(); }
}
