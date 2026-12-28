#pragma once
#include <sys/types.h>
#include <stdint.h>
// Private, unregistered group IDs. No account and no system group is created.
// Blocks are installed as non-inheriting directory deny entries for those IDs.
static inline gid_t mg_tag(uid_t uid, int app) { return (gid_t)(0x3d700000u + 2u*uid + (unsigned)app); }
int mg_member(pid_t pid, int app);
int mg_acl(const char *directory,int app,int change);
int mg_own_responsibility(pid_t pid);
pid_t mg_launch_app(int app, const char *work, char *const argv[], char *const envp[]);
