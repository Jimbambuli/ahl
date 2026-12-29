#pragma once

#include <stdint.h>

/* SELinux decisions in user space from AOSP's compiled policy */

/* nonzero when AHL_SELINUX_POLICY configures them */
int ahl_policy_active(void);
/* selinux_check_access by the policy: 0 when allowed, else -1 with errno EACCES */
int ahl_policy_check_access(const char *scon, const char *tcon, const char *tclass, const char *perm);
/* getcon of the own process: the context its starter set in AHL_SELINUX_CONTEXT */
int ahl_policy_getcon(char **context);
/* string_to_security_class by the policy: its value of class NAME, 0 with errno EINVAL if it has none */
uint16_t ahl_policy_class(const char *name);
/* security_compute_create by the policy (its type transitions, no name-based ones): 0 and the new context, else -1 */
int ahl_policy_compute_create(const char *scon, const char *tcon, uint16_t tclass, char **newcon);
