// What a program sees of files, directories, links and its terminal: stat <path>...
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

static void show(const char *what, int result, const struct stat *s) {
    if (result != 0) {
        printf("%s: missing\n", what);
        return;
    }
    printf("%s: dev %lx ino %lu mode %o links %u owner %u:%u size %ld time %ld.%09ld %ld.%09ld\n", what,
           (unsigned long)s->st_dev, (unsigned long)s->st_ino, s->st_mode, (unsigned)s->st_nlink, s->st_uid,
           s->st_gid, (long)s->st_size, (long)s->st_mtim.tv_sec, s->st_mtim.tv_nsec, (long)s->st_ctim.tv_sec,
           s->st_ctim.tv_nsec);
}

static void list(const char *path) {
    char buffer[2048];
    int directory = open(path, O_RDONLY | O_DIRECTORY);
    long size;
    unsigned long sum = 0; // the order differs
    if (directory < 0)
        return;
    while ((size = syscall(SYS_getdents64, directory, buffer, sizeof buffer)) > 0)
        for (long at = 0; at < size;) {
            struct dirent64 *entry = (struct dirent64 *)(buffer + at);
            sum += entry->d_ino * (entry->d_type + 1);
            at += entry->d_reclen;
        }
    printf("entries: %lu\n", sum);
    close(directory);
}

int main(int count, char **args) {
    for (int i = 1; i < count; i++) {
        struct stat s;
        char target[256];
        show(args[i], stat(args[i], &s), &s);
        show("itself", lstat(args[i], &s), &s);
        ssize_t length = readlink(args[i], target, sizeof target);
        printf("link: %.*s\n", length < 0 ? 0 : (int)length, target);
        int file = open(args[i], O_RDONLY);
        if (file >= 0) {
            show("open", fstat(file, &s), &s);
            close(file);
        }
        list(args[i]);
    }
    int signal = 1;
    prctl(PR_GET_PDEATHSIG, &signal);
    printf("signal %d group %d\n", signal, getpgid(0) == getpgid(getpid()));
    for (int i = 0; i < 3; i++) {
        struct winsize size = {0};
        if (isatty(i) && ioctl(i, TIOCGWINSZ, &size) == 0)
            printf("terminal %d: %d x %d, foreground %d\n", i, size.ws_col, size.ws_row, tcgetpgrp(i) == getpgid(0));
    }
    return 0;
}
