#!/bin/bash -e
# this script is run in the target context

rfs_hostname=""
qemu_command=""
# source project configuration passed
# into target by image-builder/scripts/chroot.sh
if [ -f /etc/rcn-ee.conf ]; then
  # shellcheck disable=SC1091
  . /etc/rcn-ee.conf
fi

if [ -f /etc/oib.project ]; then
  # shellcheck disable=SC1091
  . /etc/oib.project
fi

is_this_qemu() {
  unset warn_qemu_will_fail
  if [ -f /usr/bin/qemu-arm-static ]; then
    warn_qemu_will_fail=1
  fi
}

qemu_warning() {
  if [ "${warn_qemu_will_fail}" ]; then
    echo "Log: (chroot) Warning, qemu can fail here... (run on real armv7l hardware for production images)"
    echo "Log: (chroot): [${qemu_command}]"
  fi
}

##############################################################################
is_this_qemu
qemu_warning

echo "Log: (chroot) disable root login"

echo "PermitRootLogin prohibit-password" >>/etc/ssh/sshd_config

##############################################################################
echo " Log: (chroot) enable g_ether (ethernet over usb)"

mac_addr_base="60:64:05:f9:0d"
case "${rfs_hostname}" in
"oresat-c3")
  dev_mac_addr="${mac_addr_base}:10"
  host_mac_addr="${mac_addr_base}:01"
  ;;

"oresat-cfc")
  dev_mac_addr="${mac_addr_base}:20"
  host_mac_addr="${mac_addr_base}:02"
  ;;

"oresat-dxwifi")
  dev_mac_addr="${mac_addr_base}:30"
  host_mac_addr="${mac_addr_base}:03"
  ;;

"oresat-gps")
  dev_mac_addr="${mac_addr_base}:40"
  host_mac_addr="${mac_addr_base}:04"
  ;;

"oresat-star-tracker")
  dev_mac_addr="${mac_addr_base}:50"
  host_mac_addr="${mac_addr_base}:05"
  ;;

*)
  dev_mac_addr="${mac_addr_base}:f0"
  host_mac_addr="${mac_addr_base}:0f"
  ;;
esac

# TODO:
# replace g_ether with libcomposite, since it's deprecated

# NOTE:
# set Hardware (MAC) address for USB gadget ethernet (RNDIS)
# host address applies to the USB host
# device address applies to the card
# For more details see https://elixir.bootlin.com/linux/v6.12.34/source/drivers/usb/gadget/legacy/ether.c#L360-L363
echo "g_ether" >/etc/modules-load.d/g_ether.conf
cat <<__EOF__ >"/etc/modprobe.d/g_ether.conf"
options g_ether host_addr="${host_mac_addr}" dev_addr="${dev_mac_addr}"
__EOF__

cat <<__EOF__ >"/etc/modprobe.d/optimizations.conf"
# Disable EFI persistent storage (not needed with U-Boot direct boot)
blacklist efi_pstore

# Disable Graphics/Display subsystem for headless operation
blacklist drm
blacklist drm_kms_helper
__EOF__

sudo systemctl mask modprobe@efi_pstore.service
sudo systemctl mask modprobe@drm.service

##############################################################################
echo "Log: (chroot) add OreSat OLAF app daemon"

# add config
cat <<__EOF__ >"/etc/systemd/system/${rfs_hostname}d.service"
[Unit]
Description=OreSat Linux App
Requires=sys-subsystem-net-devices-can0.device
After=sys-subsystem-net-devices-can0.device

[Service]
Type=simple
ExecStart=/usr/local/bin/${rfs_hostname} -b can0 -l
Restart=always
User=root
Group=root
CPUQuota=100%
CPUWeight=1000

[Install]
WantedBy=multi-user.target
Alias=oresatd.service
__EOF__

# enable daemon
systemctl daemon-reload
if [ "${rfs_hostname}" != "oresat-dev" ] && [ "${rfs_hostname}" != "oresat-generic" ]; then
  systemctl enable "${rfs_hostname}d.service"
fi

##############################################################################
echo "Log: (chroot) setup and configure nginx for OreSat OLAF app"

cat <<__EOF__ >"/etc/nginx/nginx.conf"
events {
  worker_connections 768;
}

http {
  server {
	  listen 80;
	  server_name _;

    location / {
      proxy_pass http://127.0.0.1:8000/;
      proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
      proxy_set_header X-Forwarded-Proto \$scheme;
      proxy_set_header X-Forwarded-Host \$host;
      proxy_set_header X-Forwarded-Prefix /;
    }
  }
}
__EOF__

systemctl enable nginx.service

##############################################################################
echo "Log: (chroot) enable SPIDEV kernel module at boot"

cat <<__EOF__ >"/etc/modules-load.d/spidev.conf"
spidev
__EOF__

##############################################################################
echo "Log: (chroot) setup udev rules"

cat <<__EOF__ >"/etc/udev/rules.d/10-gpiochip.rules"
SUBSYSTEM=="gpio", DEVPATH=="*/i2c-2/*/gpiochip*", PROGRAM="/usr/bin/basename %E{OF_FULLNAME}", SYMLINK+="opd/%c"

ENV{OF_FULLNAME}=="/ocp/interconnect@44c00000/segment@200000/target-module@7000/gpio@0", SYMLINK+="gpio/gpiochip0"
ENV{OF_FULLNAME}=="/ocp/interconnect@48000000/segment@0/target-module@4c000/gpio@0", SYMLINK+="gpio/gpiochip1"
ENV{OF_FULLNAME}=="/ocp/interconnect@48000000/segment@100000/target-module@ac000/gpio@0", SYMLINK+="gpio/gpiochip2"
ENV{OF_FULLNAME}=="/ocp/interconnect@48000000/segment@100000/target-module@ae000/gpio@0", SYMLINK+="gpio/gpiochip3"
__EOF__

##############################################################################
# TODO:
# Write heredoc for journald.conf

##############################################################################
# TODO:
# Write heredoc for fstab

##############################################################################
echo "Log: (chroot) add systemd-networkd configs"

cat <<__EOF__ >"/etc/systemd/network/10-usb0.link"
[Match]
OriginalName=usb0
__EOF__

cat <<__EOF__ >"/etc/systemd/network/10-usb0.network"
[Match]
Name=usb0

[Network]
DHCP=yes
MulticastDNS=yes
RequiredForOnline=no
__EOF__

cat <<__EOF__ >"/etc/systemd/network/10-eth0.link"
[Match]
OriginalName=eth0
__EOF__

cat <<__EOF__ >"/etc/systemd/network/10-eth0.network"
[Match]
Name=eth0

[Network]
DHCP=yes
RequiredForOnline=no
__EOF__

cat <<__EOF__ >"/etc/systemd/network/10-can.network"
[Match]
Name=can*

[Link]
RequiredForOnline=carrier

[CAN]
BitRate=1M
__EOF__

# make sure these are enabled
systemctl enable systemd-networkd.service
# systemctl enable systemd-resolved.service

##############################################################################
#echo "Log: (chroot) rebuild pyyaml"

python3 -m pip install --break-system-packages \
  --force-reinstall --no-cache-dir --no-binary pyyaml pyyaml

##############################################################################
#Maybe temporary until PyPi oresat-star-tracker becomes available
if [ "${rfs_hostname}" == "oresat-star-tracker" ]; then
  echo "Log: (chroot) Install star-tracker-software from repository..."
  python3 -m pip install --break-system-packages --no-cache-dir --prefer-binary \
    "oresat-star-tracker @ git+https://github.com/oresat/oresat-star-tracker-software@master"

  #Maybe keep this in anyways to build prucam deb...
  echo "Log: (chroot) build and install prucam-ar013x"

  prucam_dir="/tmp/oresat-prucam-ar013x"
  git clone https://github.com/oresat/oresat-prucam-ar013x "${prucam_dir}"

  (cd "${prucam_dir}" && bash -e ./makedeb.sh)
  apt-get install -y "${prucam_dir}"/prucam-ar013x_*_armhf.deb

  if ! dkms status -m prucam-ar013x | grep -q installed; then
    echo "ERROR: (chroot) prucam kernel module failed to build"
    exit 1
  fi

  rm -rf "${prucam_dir}"
  echo "prucam" >/etc/modules-load.d/prucam.conf
fi

##############################################################################
#Get AT86RF215 UHF stuff for ESI
#echo "Log: (chroot) Install oresat-at86rf215-driver for ESI..."

#at86_dir="/tmp/oresat-at86rf215-driver"
#git clone https://github.com/oresat/oresat-at86rf215-driver@esi "{oresat-at86rf215-driver}"


##############################################################################
echo "Log: (chroot) add oresat device trees to /boot"
dtb_dirs=(/boot/dtbs/*)

# get first available dtb dir
dtb_dir="${dtb_dirs[0]}"
mv /tmp/*.dtb "${dtb_dir}"
chmod 755 "${dtb_dir}"/oresat*

##############################################################################
systemctl set-default multi-user.target
