#!/usr/bin/env bash
# @description Builds the bootloader container for the NetworkTermination S905W box. BL33 (U-Boot) comes from this build. BL2, BL30 and BL31 come from the container the board shipped with.
# SPDX-License-Identifier: GPL-2.0-only

# The input is bootloader.PARTITION: a bootloader partition without its 0x200
# byte header. Search userpatches/networktermination first: a git fetch in
# cache/sources cleans that tree, and the dump is not tracked.
function networktermination_bootloader_container() {
	local container="${SRC}/userpatches/networktermination/bootloader.PARTITION"
	[[ -f "${container}" ]] || container="${SRC}/cache/sources/amlogic-fip-blobs/networktermination/bootloader.PARTITION"
	[[ -f "${container}" ]] || return 1
	printf '%s\n' "${container}"
}

# Keep the vendor segments: the bl2 signature area, bl30 and bl31. Every
# segment carries its own digest, checked while copying.
function networktermination_bootloader_unpack() {
	local -r container="$1" out="$2"

	run_host_command_logged rm -rf "${out}"
	run_host_command_logged mkdir -p "${out}"
	python3 - "${container}" "${out}" <<- 'PY'
	import hashlib
	import struct
	import sys

	data = open(sys.argv[1], "rb").read()
	out = sys.argv[2]

	for base in (0, 0x200):
	    if data[base + 0xC00C:base + 0xC010] == b"AMLC" and \
	       data[base + 0xC0FC:base + 0xC100] == b"AMLC":
	        break
	else:
	    sys.exit("no bootloader container in " + sys.argv[1])

	open(out + "/bl2.sig", "wb").write(data[base:base + 0xC000])

	off = 0x4000
	for name in ("bl30.enc", "bl31.enc"):
	    start = base + 0xC000 + off
	    if data[start + 0x0C:start + 0x10] != b"AMLC":
	        sys.exit("no item header at 0x%x" % (0xC000 + off))
	    end = start + struct.unpack_from("<I", data, start + 0x10)[0] + 0x200
	    blob = data[start:end]
	    cipher = blob[-0x200:] + blob[0x200:-0x200]
	    if hashlib.sha256(cipher).digest() != blob[0x20:0x40]:
	        sys.exit("item digest mismatch at 0x%x" % (0xC000 + off))
	    open(out + "/" + name, "wb").write(blob)
	    off = (off + len(blob) + 0x3FFF) & ~0x3FFF
	PY
}

# The vendor tree builds BL33 (U-Boot) as plain u-boot.bin.
function networktermination_bootloader_encrypt_bl33() {
	run_host_command_logged mv -v u-boot.bin bl33.bin
	run_host_x86_binary_logged "$1" --bl3enc --input bl33.bin
}

# The vendor makefile names the container u-boot.bin. UBOOT_TARGET_MAP
# packages that file.
function networktermination_bootloader_make_container() {
	run_host_x86_binary_logged "$1" --bootmk --output u-boot.bin \
		--bl2 "$2/bl2.sig" --bl30 "$2/bl30.enc" \
		--bl31 "$2/bl31.enc" --bl33 bl33.bin.enc
}

# The family config is sourced after this extension and defines both functions
# for every board, so the overrides happen here.
function post_family_config__networktermination_bootloader() {
	# The image keeps its own partition table; the burn package writes the
	# container.
	# shellcheck disable=SC2329 # called by the family build path
	function write_uboot_platform() {
		display_alert "${BOARD}" "Leaving the image partition table alone" "info"
	}

	# BL2, BL30 and BL31 come from the board container. BL33 comes from this
	# build.
	# shellcheck disable=SC2329 # called by the family build path
	function uboot_custom_postprocess() {
		local -r tool="${SRC}/cache/sources/amlogic-boot-fip/p212/aml_encrypt_gxl"
		local -r blobs="${WORKDIR}/bootloader-blobs"
		local container

		container="$(networktermination_bootloader_container)" ||
			exit_with_error "Missing bootloader.PARTITION in userpatches/networktermination or cache/sources/amlogic-fip-blobs/networktermination"

		networktermination_bootloader_unpack "${container}" "${blobs}"

		# The vendor makefile builds out-of-tree in build/, so pack there.
		(cd build && {
			networktermination_bootloader_encrypt_bl33 "${tool}"
			networktermination_bootloader_make_container "${tool}" "${blobs}"
		})
	}
}
