#!/usr/bin/env bash
# @description Provides the boot scripts, the environment that starts them, the dtb and kernel copies the burn image and the installer read, and the armbian-config entry for `armbian-install-emmc`.
# SPDX-License-Identifier: GPL-2.0-only

# Board-only options: the eMMC MAC driver and the DTB partition table.
function custom_kernel_config__networktermination() {
	opts_y+=(NVMEM_MESON_EMMC_MAC PARTITION_ADVANCED OF_PARTITION)
	# p11 is 32 MiB; Image with BTF does not fit.
	kernel_config_force_n DEBUG_INFO_BTF
}

# The burn image reads /boot.img and /dtb.img from the root filesystem.
function post_install_kernel_debs__networktermination_boot_dtb() {
	declare dtb="${SDCARD}/boot/dtb/amlogic/meson-gxl-s905w-networktermination.dtb"
	[[ -f "${dtb}" ]] || exit_with_error "Missing ${dtb}"
	run_host_command_logged cp -L "${dtb}" "${SDCARD}/boot/dtb.img"
	run_host_command_logged cp -L "${dtb}" "${SDCARD}/dtb.img"
	run_host_command_logged cp "${SDCARD}/boot/Image" "${SDCARD}/boot.img"
}

function networktermination_bootscript() {
	local -r out="$1" name="$2"
	run_host_command_logged mkimage -A arm -O linux -T script -C none \
		-d "${SRC}/config/optional/boards/networktermination/bootscripts/${name}.cmd" "${out}/${name}"
}

# The burning tool overwrites the environment after every burn, so the
# installer writes this copy instead. The scripts set their own addresses and
# command line; the environment picks the device and supplies the variables the
# vendor boot path reads.
function networktermination_boot_make_env() {
	local -r out="$1"

	python3 - "${out}" <<- 'PY'
	import struct
	import sys
	import zlib

	env = {
	    "bootdelay": "1",
	    # The factory environment tries the burning handshake on a cold boot.
	    "preboot": "run nt_burn",
	    "nt_burn": "get_rebootmode; if itest.s ${reboot_mode} == cold_boot; then update 700 750; fi",
	    "bootcmd": "run nt_boot",
	    "nt_boot": "run nt_usb; if fatload mmc 1:a 1020000 emmc_autoscript; then autoscr 1020000; fi",
	    "nt_usb": "if usb start; then for usbdev in 0 1 2 3; do "
	              "if fatload usb ${usbdev} 1020000 s905_autoscript; then autoscr 1020000; fi; "
	              "if fatload usb ${usbdev}:1 1020000 s905_autoscript; then autoscr 1020000; fi; done; fi",
	    # The vendor boot path reads these before it starts the kernel.
	    "active_slot": "normal",
	    "avb2": "0",
	    "upgrade_step": "2",
	    "lock": "10001000",
	}
	body = b"".join(("%s=%s\0" % item).encode() for item in env.items())
	body = body.ljust(0x10000 - 4, b"\0")

	with open(sys.argv[1], "wb") as out:
	    out.write(struct.pack("<I", zlib.crc32(body) & 0xffffffff))
	    out.write(body)
	PY
}

# /boot is FAT, so dpkg cannot replace the uImage scripts.
function post_family_tweaks_bsp__networktermination() {
	: "${destination:?destination is not set}"
	local name

	mkdir -p "${destination}/boot"
	for name in aml_autoscript emmc_autoscript s905_autoscript; do
		networktermination_bootscript "${destination}/boot" "${name}"
	done
	networktermination_boot_make_env "${destination}/boot/env.bin"

	preinst_functions+=(networktermination-bsp-cli-preinst)

	rm -f "${destination}/usr/bin/armbian-install"
	[[ ! -e "${destination}/usr/bin/armbian-install" ]] ||
		exit_with_error "The stock armbian-install is still in the package"
}

# Copied inline into the bsp-cli preinst, so no return or local.
function networktermination-bsp-cli-preinst() {
	rm -f /boot/aml_autoscript /boot/emmc_autoscript /boot/s905_autoscript /boot/env.bin
}

# armbian-config runs module_partitioner, which writes an MBR.
function post_armbian_repo_customize_image__600_networktermination_installer_menu() {
	declare jobs="${SDCARD}/usr/lib/armbian-config/config.jobs.json"
	declare filter
	filter='(.menu[] | .. | objects | select(.command? == ["module_partitioner run"])) |= (del(.module) | .command = ["armbian-install-emmc"] | .help = "Copies the running system to the factory eMMC partitions.")'

	[[ -f "${jobs}" ]] || exit_with_error "Missing ${jobs}"
	jq "${filter}" "${jobs}" > "${jobs}.new" || exit_with_error "Failed to patch ${jobs}"
	run_host_command_logged mv "${jobs}.new" "${jobs}"
	[[ "$(jq -r '[.menu[] | .. | objects | select(.command? == ["armbian-install-emmc"])] | length' "${jobs}")" != 0 ]] ||
		exit_with_error "No armbian-config menu entry runs armbian-install-emmc"
	[[ "$(jq -r '[.menu[] | .. | objects | select(.command? == ["module_partitioner run"])] | length' "${jobs}")" == 0 ]] ||
		exit_with_error "An armbian-config menu entry still runs module_partitioner"
}
