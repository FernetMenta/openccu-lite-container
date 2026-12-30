/* runas ROOT UID GID COMMAND [ARG...]: chroot into ROOT, drop to UID:GID with no supplementary groups, exec COMMAND. */
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(int c, char **v)
{
    if (c < 5) {
        fprintf(stderr, "usage: runas ROOT UID GID COMMAND [ARG...]\n");
        return 2;
    }
    if (chroot(v[1]) || chdir("/")) {
        perror("chroot");
        return 126;
    }
    if (setgroups(0, NULL) || setgid(atoi(v[3])) || setuid(atoi(v[2]))) {
        perror("setuid");
        return 126;
    }
    execvp(v[4], v + 4);
    perror(v[4]);
    return 127;
}
