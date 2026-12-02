// SPDX-License-Identifier: GPL-2.0
/*
 * nv_guard - keep the modem's irreplaceable NV blob from being clobbered.
 *
 * Background: on these Tensor/Exynos "Shannon" radios the per-stack working
 * state (nv_normal.bin) and the RF calibration + IMEI data (nv_protected.bin)
 * both live on the efs/vendor partition. nv_normal regenerates on its own if
 * it's ever wiped; nv_protected does not - lose it and the radio is dead. A
 * torn write to that blob during a bootloop is exactly how an efs ends up
 * bricked.
 *
 * So this guard does one narrow thing: deny write-open / unlink / rename of
 * the protected blob (default nv_protected.bin) unless someone deliberately
 * unlocks it. nv_normal.bin is left alone on purpose, so the modem can still
 * heal itself. It's a VFS-path guard, so it covers the usual case where the
 * efs is a mounted filesystem; it does not see a modem that DMAs straight to
 * the raw partition (Baseband-guard covers the block node for that).
 *
 * Off unless CONFIG_NV_WRITE_GUARD=y and 'nv_guard' is in the active LSM list.
 * Knobs: /sys/module/nv_guard/parameters/{enforce,unlocked,names}.
 *
 * @Dev_DcS
 */
#include <linux/init.h>
#include <linux/lsm_hooks.h>
#include <linux/fs.h>
#include <linux/fcntl.h>
#include <linux/dcache.h>
#include <linux/string.h>
#include <linux/moduleparam.h>
#include <linux/printk.h>
#include <linux/sched.h>
#include <linux/version.h>

struct mnt_idmap;

static int nvg_enforce = 1;
static bool nvg_unlocked;
static char nvg_names[256] = "nv_protected.bin";

module_param_named(enforce, nvg_enforce, int, 0644);
MODULE_PARM_DESC(enforce, "1 = guard the protected NV blob, 0 = stand down");
module_param_named(unlocked, nvg_unlocked, bool, 0644);
MODULE_PARM_DESC(unlocked, "1 = temporarily allow writes (for a real recalibration)");
module_param_string(names, nvg_names, sizeof(nvg_names), 0644);
MODULE_PARM_DESC(names, "comma-separated basenames to protect (default nv_protected.bin)");

/* cheap because these files are opened rarely; no allocation on the path */
static bool nvg_match(const char *base)
{
	const char *p = nvg_names;
	size_t blen;

	if (!base || !*base)
		return false;

	blen = strlen(base);
	while (*p) {
		size_t tlen = strcspn(p, ",\n");

		if (tlen == blen && !memcmp(p, base, blen))
			return true;
		p += tlen;
		if (*p)
			p++;
	}
	return false;
}

static bool nvg_match_dentry(struct dentry *dentry)
{
	struct name_snapshot snap;
	bool hit;

	take_dentry_name_snapshot(&snap, dentry);
	hit = nvg_match(snap.name.name);
	release_dentry_name_snapshot(&snap);
	return hit;
}

static inline bool nvg_passive(void)
{
	return !nvg_enforce || nvg_unlocked;
}

static int nvg_file_open(struct file *file)
{
	struct dentry *dentry = file->f_path.dentry;

	if (nvg_passive())
		return 0;
	if (!(file->f_mode & FMODE_WRITE) && !(file->f_flags & O_TRUNC))
		return 0;

	if (nvg_match_dentry(dentry)) {
		pr_warn_ratelimited("nv_guard: blocked write-open of '%pd' by %s(%d)\n",
				    dentry, current->comm, current->pid);
		return -EPERM;
	}
	return 0;
}

static int nvg_inode_unlink(struct inode *dir, struct dentry *dentry)
{
	if (nvg_passive())
		return 0;
	if (nvg_match(dentry->d_name.name)) {
		pr_warn_ratelimited("nv_guard: blocked unlink of '%s' by %s(%d)\n",
				    dentry->d_name.name, current->comm, current->pid);
		return -EPERM;
	}
	return 0;
}

static int nvg_inode_rename(struct inode *old_dir, struct dentry *old_dentry,
			    struct inode *new_dir, struct dentry *new_dentry)
{
	if (nvg_passive())
		return 0;
	if (nvg_match(old_dentry->d_name.name) ||
	    nvg_match(new_dentry->d_name.name)) {
		pr_warn_ratelimited("nv_guard: blocked rename touching protected NV by %s(%d)\n",
				    current->comm, current->pid);
		return -EPERM;
	}
	return 0;
}

static int nvg_inode_link(struct dentry *old_dentry, struct inode *dir,
			  struct dentry *new_dentry)
{
	if (nvg_passive())
		return 0;
	if (nvg_match_dentry(old_dentry) || nvg_match(new_dentry->d_name.name)) {
		pr_warn_ratelimited("nv_guard: blocked hard link touching protected NV by %s(%d)\n",
				    current->comm, current->pid);
		return -EPERM;
	}
	return 0;
}

static int nvg_setattr(struct dentry *dentry, struct iattr *attr)
{
	if (nvg_passive() || !(attr->ia_valid & ATTR_SIZE))
		return 0;
	if (nvg_match_dentry(dentry)) {
		pr_warn_ratelimited("nv_guard: blocked truncate of '%pd' by %s(%d)\n",
				    dentry, current->comm, current->pid);
		return -EPERM;
	}
	return 0;
}

static int nvg_inode_setattr(struct dentry *dentry, struct iattr *attr)
{
	return nvg_setattr(dentry, attr);
}

static int nvg_inode_setattr_idmap(struct mnt_idmap *idmap, struct dentry *dentry,
				   struct iattr *attr)
{
	return nvg_setattr(dentry, attr);
}

#define NVG_INODE_SETATTR						\
	__builtin_choose_expr(						\
		__same_type(((union security_list_options *)0)->inode_setattr, \
			    &nvg_inode_setattr_idmap),			\
		nvg_inode_setattr_idmap, nvg_inode_setattr)

static struct security_hook_list nvg_hooks[] __ro_after_init = {
	LSM_HOOK_INIT(file_open, nvg_file_open),
	LSM_HOOK_INIT(inode_unlink, nvg_inode_unlink),
	LSM_HOOK_INIT(inode_rename, nvg_inode_rename),
	LSM_HOOK_INIT(inode_link, nvg_inode_link),
	LSM_HOOK_INIT(inode_setattr, NVG_INODE_SETATTR),
};

/*
 * 6.8 swapped the name string in security_add_hooks() for a struct lsm_id.
 * The id only has to be unique among the LSMs built into this image:
 * upstream ones sit in the low hundreds and Baseband-guard took 995.
 */
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 8, 0)
static const struct lsm_id nvg_lsmid = {
	.name = "nv_guard",
	.id = 994,
};
#endif

static int __init nvg_init(void)
{
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 8, 0)
	security_add_hooks(nvg_hooks, ARRAY_SIZE(nvg_hooks), &nvg_lsmid);
#else
	security_add_hooks(nvg_hooks, ARRAY_SIZE(nvg_hooks), "nv_guard");
#endif
	pr_info("nv_guard: watching [%s] (enforce=%d unlocked=%d)\n",
		nvg_names, nvg_enforce, nvg_unlocked);
	return 0;
}

DEFINE_LSM(nv_guard) = {
	.name = "nv_guard",
	.init = nvg_init,
};
