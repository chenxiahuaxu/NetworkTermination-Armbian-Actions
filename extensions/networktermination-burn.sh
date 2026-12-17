#!/usr/bin/env bash
# @description Builds an Amlogic USB Burning Tool package for the NetworkTermination S905W box. The package restores the vendor bootloader, the partition layout and the environment, and puts the built root filesystem on the system partition. The bootloader is the u-boot package this build produced. The environment offers the USB burn handshake on every cold boot.
#
# The container comes from the u-boot deb in DEB_STORAGE:
#   bootloader.PARTITION  the signed U-Boot container, that deb's u-boot.bin
#   (UBOOT.USB is derived from it here, so both come from one image)
# The packer comes from jethome-iot/jethome-tools at bf2bd0a722f47127d8c05f3ecd303671b1a160d5,
# tools/aml_image_v2_packer_new
# Generated here, no vendor ROM involved:
#   platform.conf, the merged dtb, the partition table, the misc BCB and the
#   environment
# The layout comes from the board dtb, /dtb.img in the root filesystem: the
# kernel build produces it from the board dts, so the layout has one source.
# USB stage 1 blobs:
#   UBOOT.USB  the bootloader image after its first 48 KiB
#   DDR.USB    the GXL reference bl2, built from amlogic-boot-fip
# The tool splits this way too: the first 48 KiB run at DDRRun, the rest at UbootLoad.

# The tool reads the DDR and the stage u-boot addresses from here. The values
# are the factory ones, the stage 1 blobs are loaded by the BootROM before any
# partition exists.
function networktermination_burn_make_platform_conf() {
	local -r out="$1"

	cat > "${out}" <<- 'EOF'
	Platform:0x0811
	DDRLoad:0xd9000000
	DDRRun:0xd9000000
	UbootLoad:0x200c000
	UbootRun:0xd9000000
	Control0=0xd9000000:0x000000b1
	Control1=0xd9000000:0x00005183
	Encrypt_reg:0xc8100228
	bl2ParaAddr=0xd900c000

	EOF
}

# The board dtb describes the eMMC layout as fixed-partitions under the eMMC
# controller. The vendor u-boot reads the same layout from a root /partitions
# node in its own schema, so read the board node once and build both from it.
function networktermination_burn_board_partitions() {
	local -r board="$1"
	local -r node="/soc/apb@d0000000/mmc@74000/card@0/partitions"

	fdtget -l "${board}" "${node}" > /dev/null 2>&1 ||
		exit_with_error "The board dtb has no ${node}"
	echo "${node}"
}

# The mask marks the fixed partitions and the size all entry. Values are the
# factory ones; the burning tool compares them with its own table.
function networktermination_burn_partition_mask() {
	case "$1" in
		cache) echo 2 ;;
		system) echo 4 ;;
		bootloader | reserved | env) echo 0 ;;
		*) echo 1 ;;
	esac
}

# name offset size mask, in table order
function networktermination_burn_read_layout() {
	local -r board="$1" out="$2"
	local -r node="$(networktermination_burn_board_partitions "${board}")"
	local name label offset size
	local -a reg

	: > "${out}"
	for name in $(fdtget -l "${board}" "${node}"); do
		label=$(fdtget -t s "${board}" "${node}/${name}" label)
		mapfile -t reg < <(fdtget -t x "${board}" "${node}/${name}" reg | tr ' ' '\n')
		offset=$(((16#${reg[0]} << 32) | 16#${reg[1]}))
		size=$(((16#${reg[2]} << 32) | 16#${reg[3]}))
		printf '%s 0x%x 0x%x %s\n' "${label}" "${offset}" "${size}" \
			"$(networktermination_burn_partition_mask "${label}")" >> "${out}"
	done
}

# The vendor u-boot refuses writes that touch the storage key area of the
# reserved partition, so the package carries the 16 KiB table only. The first
# entry words times the count are the v1 crc.
function networktermination_burn_make_mpt() {
	local -r out="$1" layout="$2"

	python3 - "${out}" "${layout}" <<- 'PY'
	import struct
	import sys

	entries = []
	for line in open(sys.argv[2]):
	    line = line.split("#")[0].split()
	    if not line:
	        continue
	    name, offset, size, mask = line
	    entries.append((name, int(offset, 0), int(size, 0), int(mask)))

	image = bytearray(16 * 1024)
	image[0:4] = b"MPT\0"
	image[4:12] = b"01.00.00"
	struct.pack_into("<I", image, 0x10, len(entries))
	for index, (name, offset, size, mask) in enumerate(entries):
	    entry = 0x18 + index * 0x28
	    image[entry:entry + len(name)] = name.encode()
	    struct.pack_into("<QQI", image, entry + 0x10, size, offset, mask)
	check = sum(struct.unpack_from("<10I", image, 0x18)) & 0xffffffff
	struct.pack_into("<I", image, 0x14, (check * len(entries)) & 0xffffffff)
	open(sys.argv[1], "wb").write(image)
	PY
}

# The vendor schema: pname, size, mask and part-N phandles on a root
# /partitions node. system is the size all entry, so it takes the tail of the
# eMMC. bootloader is not in the node, u-boot knows it from its own table.
function networktermination_burn_make_dtb() {
	local -r board="$1" layout="$2" out="$3"
	local -i index=0 phandle=0x1000
	local name offset size mask

	cp "${board}" "${out}"
	fdtput -c "${out}" /partitions
	while read -r name offset size mask; do
		[[ -n "${name}" && "${name}" != "#"* ]] || continue
		[[ "${name}" == bootloader ]] && continue

		phandle=$((phandle + 1))
		fdtput -c "${out}" "/partitions/${name}"
		fdtput -t s "${out}" "/partitions/${name}" pname "${name}"
		if ((mask == 4)); then
			fdtput -t x "${out}" "/partitions/${name}" size 0xffffffff 0xffffffff
		else
			fdtput -t x "${out}" "/partitions/${name}" size 0 "${size}"
		fi
		fdtput -t x "${out}" "/partitions/${name}" mask "${mask}"
		fdtput -t x "${out}" "/partitions/${name}" phandle "$(printf '0x%x' "${phandle}")"
		fdtput -t x "${out}" /partitions "part-${index}" "$(printf '0x%x' "${phandle}")"
		index=$((index + 1))
	done < "${layout}"
	fdtput -t x "${out}" /partitions parts "$(printf '0x%x' "${index}")"
	fdtput -t s "${out}" / amlogic-dt-id "gxl_p212_1g"
}

# Amlogic multi-dtb container: 16-byte fields are space padded and each 4-byte
# word is byte swapped, then the dtb follows at a 2 KiB aligned offset. The
# vendor u-boot matches its aml_dt against the entry ids, so list both the
# p212 and p281 ids for the same layout.
function networktermination_burn_make_dtb_container() {
	local -r dtb="$1" out="$2"

	python3 - "${dtb}" "${out}" <<- 'PY'
	import struct
	import sys

	dtb = open(sys.argv[1], "rb").read()
	ids = [("gxl", "p212", "1g"), ("gxl", "p281", "1g")]

	def field(value):
	    raw = value.encode().ljust(16, b" ")
	    return b"".join(raw[i:i + 4][::-1] for i in range(0, 16, 4))

	page = 0x800
	size = (len(dtb) + page - 1) // page * page
	header = b"AML_" + struct.pack("<II", 2, len(ids))
	for soc, plat, variant in ids:
	    header += field(soc) + field(plat) + field(variant)
	    header += struct.pack("<II", page, size)

	with open(sys.argv[2], "wb") as out:
	    out.write(header.ljust(page, b"\0"))
	    out.write(dtb.ljust(size, b"\0"))
	PY
}

# A FAT16 filesystem that the vendor u-boot can read, with the given files in
# the root directory.
function networktermination_burn_make_fat16() {
	local -r out="$1" size="$2" serial="$3"
	shift 3

	python3 - "${out}" "${size}" "${serial}" "$@" <<- 'PY'
	import struct
	import sys

	bs, spc, reserved, nfats, root_entries = 512, 8, 4, 2, 512
	root_sectors = root_entries * 32 // bs
	out, total, serial = sys.argv[1], int(sys.argv[2], 0), int(sys.argv[3], 0)
	sectors = total // bs

	fat_sectors = 1
	while True:
	    clusters = (sectors - reserved - nfats * fat_sectors - root_sectors) // spc
	    need = ((clusters + 2) * 2 + bs - 1) // bs
	    if need == fat_sectors:
	        break
	    fat_sectors = need
	if not 4085 <= clusters < 65525:
	    raise SystemExit("boot partition is not FAT16 sized")

	fat = [0] * (fat_sectors * bs // 2)
	fat[0], fat[1] = 0xFFF8, 0xFFFF

	# The vendor u-boot matches the requested name against the 8.3 name or the
	# long name. Write a long name entry when the 8.3 name differs.
	def checksum(name):
	    value = 0
	    for byte in name.encode():
	        value = (((value & 1) << 7) + (value >> 1) + byte) & 0xFF
	    return value

	def slots(long, short):
	    units = long.encode("utf-16-le")
	    count = (len(units) // 2 + 1 + 12) // 13
	    field = units + b"\0\0"
	    field += b"\xff" * (count * 26 - len(field))
	    check = checksum(short)
	    out = []
	    for index in range(count, 0, -1):
	        part = field[(index - 1) * 26:index * 26]
	        head = bytes([index | (0x40 if index == count else 0)])
	        out.append(head + part[0:10] + bytes([0x0F, 0, check]) +
	                   part[10:22] + b"\0\0" + part[22:26])
	    return b"".join(out)

	entries, taken, nxt = [], set(), 2
	for arg in sys.argv[4:]:
	    name, path = arg.split("=", 1)
	    data = open(path, "rb").read()
	    count = max(1, (len(data) + spc * bs - 1) // (spc * bs))
	    if nxt + count > clusters + 2:
	        raise SystemExit("%s does not fit the %d byte boot partition" % (name, total))
	    for i in range(count):
	        fat[nxt + i] = nxt + i + 1 if i < count - 1 else 0xFFFF

	    base, _, ext = name.upper().partition(".")
	    clean = lambda text: "".join(
	        c if c.isalnum() or c in "$%'-_@~`!(){}^#&" else "_" for c in text)
	    base, ext = clean(base), clean(ext)[:3]
	    index = 1
	    while True:
	        stem = base if len(base) <= 8 else (base[:6] + "~%d" % index)[:8]
	        short = stem.ljust(8) + ext.ljust(3)
	        if short not in taken:
	            break
	        index += 1
	    taken.add(short)

	    entry = b""
	    if stem + ("." + ext if ext else "") != name.upper():
	        entry += slots(name, short)
	    entry += short.encode() + bytes([0x20, 0, 0]) + struct.pack("<HHH", 0, 0, 0)
	    entry += struct.pack("<HHHHI", nxt >> 16, 0, 0, nxt & 0xFFFF, len(data))
	    entries.append((entry, nxt, data))
	    nxt += count

	boot = bytearray(bs)
	boot[0:3] = b"\xeb\x3c\x90"
	boot[3:11] = b"NTBOOT  "
	struct.pack_into("<HBHBHHBHHHII", boot, 11, bs, spc, reserved, nfats,
	                 root_entries, sectors if sectors <= 0xFFFF else 0, 0xF8,
	                 fat_sectors, 63, 255, 0, sectors if sectors > 0xFFFF else 0)
	boot[36] = 0x80
	boot[38] = 0x29
	struct.pack_into("<I", boot, 39, serial)
	boot[43:54] = b"NO NAME    "
	boot[54:62] = b"FAT16   "
	boot[510:512] = b"\x55\xaa"

	fat_bytes = struct.pack("<%dH" % len(fat), *fat)
	root = (reserved + nfats * fat_sectors) * bs
	data_start = root + root_sectors * bs

	with open(out, "wb") as image:
	    image.truncate(total)
	    image.write(boot)
	    image.seek(reserved * bs)
	    image.write(fat_bytes)
	    image.seek((reserved + fat_sectors) * bs)
	    image.write(fat_bytes)
	    slot = 0
	    for entry, cluster, data in entries:
	        if slot + len(entry) // 32 > root_entries:
	            raise SystemExit("root directory overflow")
	        image.seek(root + slot * 32)
	        image.write(entry)
	        slot += len(entry) // 32
	        image.seek(data_start + (cluster - 2) * spc * bs)
	        image.write(data)
	PY
}

# The root filesystem keeps the kernel and the dtb as /boot.img and /dtb.img.
# The burning tool reads only the ext4 system partition, so both come from it.
function networktermination_burn_dump_boot_files() {
	local -r system="$1" dir="$2"

	run_host_command_logged debugfs -R "\"dump /boot.img ${dir}/Image\"" "${system}"
	run_host_command_logged debugfs -R "\"dump /dtb.img ${dir}/dtb.img\"" "${system}"
	[[ -f "${dir}/Image" && -f "${dir}/dtb.img" ]] ||
		exit_with_error "The root filesystem has no /boot.img or /dtb.img"
}

# The factory boot partition holds the mainline kernel, the board dtb and the
# autoscripts. /boot is the FAT partition, so the scripts come from the build,
# not from the root filesystem.
function networktermination_burn_make_boot_fat() {
	local -r out="$1" size="$2" dir="$3" serial="$4"
	local file

	for file in emmc_autoscript aml_autoscript; do
		[[ -f "${dir}/${file}" ]] || exit_with_error "${file} is missing"
	done

	networktermination_burn_make_fat16 "${out}" "${size}" "${serial}" \
		"Image=${dir}/Image" "dtb.img=${dir}/dtb.img" \
		"emmc_autoscript=${dir}/emmc_autoscript" "aml_autoscript=${dir}/aml_autoscript"
}

# The environment image starts the system and the burn handshake. The BCB is a
# fallback: the default environment runs `bcb uboot-command`, which loads
# aml_autoscript once if the environment image is rejected.
function networktermination_burn_make_misc() {
	local -r out="$1"

	python3 - "${out}" <<- 'PY'
	import sys

	command = b"uboot-command"
	script = b"fatload mmc 1:a 1020000 aml_autoscript; autoscr 1020000"
	image = bytearray(0x440)
	image[0x00:0x00 + len(command)] = command
	image[0x20:0x20 + 3] = b"N/A"
	image[0x40:0x40 + len(script)] = script
	open(sys.argv[1], "wb").write(image)
	PY
}

# The tool loads this 48 KiB bl2 for DDR init. The box bl2 is the bl2z
# generation and never answers the parameter read, so burning stops at 2%.
# Build the GXL reference bl2 instead.
function networktermination_burn_make_ddr_usb() {
	local -r out="$1" work="$2"
	local -r fip="${SRC}/cache/sources/amlogic-boot-fip/p212"

	[[ -f "${fip}/bl2.bin" && -f "${fip}/bl21.bin" ]] || exit_with_error \
		"Missing ${fip}, clone https://github.com/LibreELEC/amlogic-boot-fip to cache/sources/amlogic-boot-fip"

	run_host_command_logged "python3 ${fip}/acs_tool.py ${fip}/bl2.bin ${work}/bl2_acs.bin ${fip}/acs.bin 0"
	run_host_command_logged "bash ${fip}/blx_fix.sh ${work}/bl2_acs.bin ${work}/zero_tmp ${work}/bl2_zero.bin ${fip}/bl21.bin ${work}/bl21_zero.bin ${work}/bl2_new.bin bl2"
	run_host_x86_binary_logged "${fip}/aml_encrypt_gxl" --bl2sig --input "${work}/bl2_new.bin" --output "${out}"
	run_host_command_logged "rm -f ${work}/zero_tmp ${work}/bl2_acs.bin ${work}/bl2_zero.bin ${work}/bl21_zero.bin ${work}/bl2_new.bin"
}

function networktermination_burn_make_image() {
	local -r image="$1" bootloader="$2" dir="$3" packer="$4"

	local -a partitions=()
	mapfile -t partitions < <(sfdisk -d "${image}" 2> /dev/null | sed -n 's/.*start= *\([0-9]*\), *size= *\([0-9]*\).*/\1 \2/p')
	[[ ${#partitions[@]} -ge 2 ]] ||
		exit_with_error "Expected a boot and a root partition, found ${#partitions[@]}"

	# The board dtb gives system the space of the factory vendor, odm and data
	# partitions, and boot 32 MiB. The root filesystem goes to system, boot
	# carries the kernel and the dtb so the factory u-boot can start the eMMC
	# without a USB stick.
	local start size
	read -r start size <<< "${partitions[${#partitions[@]} - 1]}"
	local -ri rootfs_bytes=$((size * 512))
	local -ri boot_at=$(( ${partitions[0]%% *} * 512 ))
	# Only the filesystem the image carries goes in, the rest of the partition
	# is left alone by the tool.
	run_host_command_logged dd if="${image}" of="${dir}/system.PARTITION" bs=512 skip="${start}" count="${size}" status=none
	# The board dtb in the root filesystem is the only layout source: the table,
	# the sizes and the burn boot partition all read it.
	networktermination_burn_dump_boot_files "${dir}/system.PARTITION" "${dir}"
	networktermination_burn_read_layout "${dir}/dtb.img" "${dir}/layout"
	local -r system_size="$(awk '$1 == "system" { print $3 }' "${dir}/layout")"
	local -r boot_size="$(awk '$1 == "boot" { print $3 }' "${dir}/layout")"
	[[ -n "${system_size}" && -n "${boot_size}" ]] ||
		exit_with_error "The board dtb has no system or boot partition"
	if [[ ${rootfs_bytes} -gt $((system_size)) ]]; then
		exit_with_error "Root filesystem (${rootfs_bytes} bytes) does not fit the system partition (${system_size} bytes)"
	fi
	# /etc/fstab mounts /boot by the boot partition serial, so the burn boot
	# partition carries the serial of the image boot partition.
	local boot_serial boot_type
	boot_type=$(dd if="${image}" bs=1 skip=$((boot_at + 82)) count=8 status=none)
	if [[ "${boot_type}" == FAT32* ]]; then
		boot_serial=$(od -An -t x4 -j $((boot_at + 67)) -N 4 "${image}" | tr -d ' \n')
	else
		boot_serial=$(od -An -t x4 -j $((boot_at + 39)) -N 4 "${image}" | tr -d ' \n')
	fi
	[[ -n "${boot_serial}" ]] || exit_with_error "Cannot read the boot partition serial"
	networktermination_burn_make_boot_fat "${dir}/boot.PARTITION" "${boot_size}" "${dir}" \
		"0x${boot_serial}"

	cp "${bootloader}" "${dir}/bootloader.PARTITION"
	run_host_command_logged dd if="${dir}/bootloader.PARTITION" of="${dir}/UBOOT.USB" bs=49152 skip=1 status=none
	networktermination_burn_make_ddr_usb "${dir}/DDR.USB" "${dir}"
	networktermination_burn_make_platform_conf "${dir}/platform.conf"
	networktermination_burn_make_misc "${dir}/misc.PARTITION"
	networktermination_boot_make_env "${dir}/env.PARTITION"
	networktermination_burn_make_mpt "${dir}/reserved.PARTITION" "${dir}/layout"
	networktermination_burn_make_dtb "${dir}/dtb.img" "${dir}/layout" "${dir}/aml.dtb"
	networktermination_burn_make_dtb_container "${dir}/aml.dtb" "${dir}/_aml_dtb.PARTITION"

	cat > "${dir}/image.cfg" <<- EOF
	[LIST_NORMAL]
	file="DDR.USB"				main_type="USB"		sub_type="DDR"
	file="UBOOT.USB"			main_type="USB"		sub_type="UBOOT"
	file="_aml_dtb.PARTITION"		main_type="dtb"		sub_type="meson1"
	file="platform.conf"			main_type="conf"	sub_type="platform"

	[LIST_VERIFY]
	file="_aml_dtb.PARTITION"	main_type="PARTITION"	sub_type="_aml_dtb"
	file="bootloader.PARTITION"	main_type="PARTITION"	sub_type="bootloader"
	file="reserved.PARTITION"	main_type="PARTITION"	sub_type="reserved"
	file="env.PARTITION"		main_type="PARTITION"	sub_type="env"
	file="misc.PARTITION"		main_type="PARTITION"	sub_type="misc"
	file="boot.PARTITION"		main_type="PARTITION"	sub_type="boot"
	file="system.PARTITION"		main_type="PARTITION"	sub_type="system"
	EOF

	run_host_x86_binary_logged "${packer}" -r "${dir}/image.cfg" "${dir}" "${DESTIMG}/${version}.burn.img"
	[[ -f "${DESTIMG}/${version}.burn.img" ]] || exit_with_error "Burn image was not produced"

	# The packer writes itemAlginSize=8 but keeps the crc computed from offset 4.
	# Tools that take the crc offset from the header then see a bad crc, so put
	# back the vendor value and redo the crc.
	python3 - "${DESTIMG}/${version}.burn.img" <<- 'PY'
	import struct
	import sys
	import zlib

	with open(sys.argv[1], "r+b") as image:
	    image.seek(0x14)
	    image.write(struct.pack("<I", 4))
	    crc = 0
	    image.seek(4)
	    while chunk := image.read(1 << 20):
	        crc = zlib.crc32(chunk, crc)
	    image.seek(0)
	    image.write(struct.pack("<I", (~crc) & 0xffffffff))
	PY
}

function post_build_image__980_networktermination_burn() {
	[[ -n "${version}" ]] || exit_with_error "version is not set"

	# shellcheck disable=SC2154 # image_artifacts_debs_reversioned is filled by the build
	local -r uboot_deb="${DEB_STORAGE}/${image_artifacts_debs_reversioned[uboot]}"
	[[ -f "${uboot_deb}" ]] || exit_with_error "No u-boot package at ${uboot_deb}"

	# jethome-tools has the packer; build hosts are x86.
	fetch_from_repo "https://github.com/jethome-iot/jethome-tools" "jethome-tools" "commit:bf2bd0a722f47127d8c05f3ecd303671b1a160d5"
	local -r packer="${SRC}/cache/sources/jethome-tools/tools/aml_image_v2_packer_new"
	[[ -x "${packer}" ]] || exit_with_error "aml_image_v2_packer_new not found at ${packer}"

	local tmpdir
	tmpdir="$(mktemp -d)"
	add_cleanup_handler cleanup_networktermination_burn_tmpdir
	declare -g NETWORKTERMINATION_BURN_TMPDIR="${tmpdir}"

	# The deb holds the container the image itself carries.
	run_host_command_logged dpkg -x "${uboot_deb}" "${tmpdir}/u-boot"
	# shellcheck disable=SC2153 # BRANCH and BOARD are build globals
	local -r bootloader="${tmpdir}/u-boot/usr/lib/linux-u-boot-${BRANCH}-${BOARD}/u-boot.bin"
	[[ -f "${bootloader}" ]] || exit_with_error "No u-boot.bin in ${uboot_deb}"

	display_alert "networktermination-burn" "Building USB burn image" "info"
	networktermination_bootscript "${tmpdir}" emmc_autoscript
	networktermination_bootscript "${tmpdir}" aml_autoscript
	if networktermination_burn_make_image "${DESTIMG}/${version}.img" "${bootloader}" "${tmpdir}" "${packer}"; then
		display_alert "networktermination-burn" "Burn image created: ${version}.burn.img" "ok"
	else
		exit_with_error "Burn image not created"
	fi

	execute_and_remove_cleanup_handler cleanup_networktermination_burn_tmpdir
}

function cleanup_networktermination_burn_tmpdir() {
	[[ -d "${NETWORKTERMINATION_BURN_TMPDIR}" ]] && rm -rf "${NETWORKTERMINATION_BURN_TMPDIR}"
}
