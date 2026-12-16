#!/bin/bash -e

if [ "$(id -u)" != "0" ]; then
  echo "Log: (post-build) need to be root"
  exit 1
fi

target_dir="fs"
root_fs="fs/fs-rootfs"
boot_fs="fs/fs-bootfs"
fdt=""

# these are supplied by the project config file
rfs_username=""
rfs_password=""
rfs_hostname=""
config_path="./image-builder.project"

# load build configuration
# exit if not present
if [ ! -f image-builder.project ]; then
  echo "ERROR: (post-build) missing .project configuration"
  exit 1
fi

# shellcheck disable=SC1090
. "${config_path}"

# enable nullglob
shopt -s nullglob

mkdir -p "${target_dir}"

if [ ! -f "MLO" ]; then
  echo "ERROR: (post-build) MLO missing"
  exit 1
fi

cp -v MLO "${target_dir}"

if [ ! -f "u-boot-dtb.img" ]; then
  echo "ERROR: (post-build) u-boot-dtb.img missing"
  exit 1
fi

cp -v u-boot-dtb.img "${target_dir}"

echo "Log: (post-build) building root fs"
mkdir -p "${root_fs}"
tar xf armhf-rootfs-debian-*.tar -C "${root_fs}"

###################################################################################################
# set up rootfs

dir_check="${root_fs}/boot"
kernel_select() {
  echo "debug: kernel_select: picking the first available kernel..."
  check=("${dir_check}"/vmlinuz*)
  if [ "${check[0]}" != "" ]; then
    kernel_version=$(basename "${check[0]}")
    kernel_version="${kernel_version#vmlinuz-}"
    echo "debug: kernel_select: found: [${kernel_version}]"
  else
    echo "ERROR: no installed kernel"
    exit
  fi
}

# get the first available kernel
kernel_select

# set up uenv
echo "Log: (post-build) building boot fs"
echo "uname_r=${kernel_version}" >>"${root_fs}/boot/uEnv.txt"
echo "cmdline=fsck.repair=yes earlycon net.ifnames=0" >>"${root_fs}/boot/uEnv.txt"

###################################################################################################
# set up bootfs
mkdir -p "${boot_fs}"
cat <<__EOF__ >"${boot_fs}/sysconf.txt"
user_name="${rfs_username}"
user_password="${rfs_password}"
hostname="${rfs_hostname}"
__EOF__

cp -v "${root_fs}/boot/vmlinuz-${kernel_version}" "${boot_fs}"
cp -v "${root_fs}/boot/initrd.img-${kernel_version}" "${boot_fs}"

echo "Log: (post-build) copying fdt"
mkdir -p "${boot_fs}/dtbs/${kernel_version}"

if [ "${rfs_hostname}" != "oresat-dev" ]; then
  dtbs=("${root_fs}/boot/dtbs/${kernel_version}/${rfs_hostname}"-*.dtb)

  # select the latest dtb, strip directory and suffix
  fdt=$(basename "${dtbs[-1]}")
else
  fdt="am335x-pocketbeagle.dtb"
fi

echo "Log: (post-build) configuring extlinux"
cp -v "${root_fs}/boot/dtbs/${kernel_version}/${fdt}" "${boot_fs}/dtbs/${kernel_version}"

mkdir -p "${boot_fs}/extlinux"
cat <<__EOF__ >"${boot_fs}/extlinux/extlinux.conf"
TIMEOUT 1
DEFAULT linux

LABEL linux
KERNEL /vmlinuz-${kernel_version}
INITRD /initrd.img-${kernel_version}
FDT /dtbs/${kernel_version}/${fdt}
APPEND console=ttyS0,115200 root=/dev/mmcblk0p2 rw rootwait
__EOF__

# add device tree overlays listed in the board config
fdtoverlays=""
for overlay in ${oresat_boot_overlays}; do
  overlay_src="${root_fs}/lib/firmware/${overlay}"
  if [ ! -f "${overlay_src}" ]; then
    echo "ERROR: (post-build) overlay ${overlay} missing from rootfs /lib/firmware"
    exit 1
  fi
  mkdir -p "${boot_fs}/overlays/${kernel_version}"
  cp -v "${overlay_src}" "${boot_fs}/overlays/${kernel_version}/"
  fdtoverlays="${fdtoverlays} /overlays/${kernel_version}/${overlay}"
done

if [ -n "${fdtoverlays}" ]; then
  sed -i "/^FDT /i FDTOVERLAYS${fdtoverlays}" "${boot_fs}/extlinux/extlinux.conf"
fi

if [ ! -f ./genimage.cfg ]; then
  echo "ERROR: (post-build) genimage configuration missing"
  exit 1
fi

genimage --rootpath "${target_dir}" --inputpath "${target_dir}" --config genimage.cfg
