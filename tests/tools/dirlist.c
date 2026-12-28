/* SPDX-License-Identifier: MPL-2.0 */
/* P2: /dev/input directory listing. */
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    DIR *d = opendir("/dev/input");
    if (!d) {
        perror("opendir");
        return 1;
    }
    int found = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        printf("%s type=%d\n", e->d_name, e->d_type);
        if (strcmp(e->d_name, "event1000") == 0) found = 1;
    }
    closedir(d);

    struct dirent **list = NULL;
    int n = scandir("/dev/input", &list, NULL, alphasort);
    if (n < 0) {
        perror("scandir");
        return 1;
    }
    printf("scandir=%d\n", n);
    for (int i = 0; i < n; i++) {
        printf("s %s\n", list[i]->d_name);
        free(list[i]);
    }
    free(list);
    if (!found) {
        fprintf(stderr, "event1000 missing\n");
        return 1;
    }
    printf("dirlist ok\n");
    return 0;
}