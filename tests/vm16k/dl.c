#include <dlfcn.h>
#include <stdio.h>
int main(int c, char **v)
{
    void *h;
    if (c < 2)
        return 2;
    h = dlopen(v[1], RTLD_NOW);
    printf("%s: %s\n", v[1], h ? "dlopen OK" : dlerror());
    return !h;
}
