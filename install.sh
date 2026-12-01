#!/usr/bin/env ksh

# Install packages and the OpenBSD system configuration files.
# Restart services and reboot the system as necessary according to the changed files.
# Note that packages and system files are not deleted by this configuration.
# Any packages or files removed from the configuration must be manually removed from the system.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)

if [ ! -f "$dir/etc/snmpd.conf" ]; then
    echo "The file '$dir/etc/snmpd.conf' does not exist." 1>&2
    echo "Copy '$dir/etc/snmpd.conf.template' to '$dir/etc/snmpd.conf' and edit the file appropriately before running this script." 1>&2
    echo "Run the following commands to copy this file and set its ownership correctly."
    echo "cp '$dir/etc/snmpd.conf.template' '$dir/etc/snmpd.conf'"
    echo "doas chown root:_snmpd '$dir/etc/snmpd.conf'"
    echo "doas chown 0640 '$dir/etc/snmpd.conf'"
    exit 1
fi

# Both fish 4 (shells/fish/main) and fish 3 (shells/fish/v3) share the package name "fish", so select the branch to avoid an interactive prompt.
# "vim--" selects the flavorless vim package, which is built without X11 since the X11 flavors are named "gtk3".
# Only install packages that are missing, so that a problem with the package mirror doesn't block installing the configuration.
# Installed packages are updated by update.sh.
missing_packages=
for package in fish%main git tailscale vim--; do
    stem=${package%%[%-]*}
    if ! pkg_info -e "$stem-*" > /dev/null; then
        missing_packages="$missing_packages $package"
    fi
done
if [ -n "$missing_packages" ]; then
    pkg_add $missing_packages || exit 1
fi

cmp -s "$dir/etc/defaultdomain" /etc/defaultdomain
defaultdomain_changed=$?

cmp -s "$dir/etc/dhcp6leased.conf" /etc/dhcp6leased.conf
dhcp6leased_conf_changed=$?

cmp -s "$dir/etc/dhcpd.conf" /etc/dhcpd.conf
dhcpd_conf_changed=$?

hostnames=$(find "$dir"/etc/hostname.* | sed 's#.*/##' | awk -F"." '{print $2}')
i=0
for hostname in $hostnames; do
    cmp -s "$dir/etc/hostname.$hostname" "/etc/hostname.$hostname"
    hostname_changed[i]=$?
    i=$((i+1))
done

cmp -s "$dir/etc/mrouted.conf" /etc/mrouted.conf
mrouted_conf_changed=$?

cmp -s "$dir/etc/myname" /etc/myname
myname_changed=$?

cmp -s "$dir/etc/pf.conf" /etc/pf.conf
pf_conf_changed=$?

# Verify pf.conf before installing it.
# todo On a fresh install, this was failing due to the interfaces not being updated.
if [ $pf_conf_changed -ne 0 ]; then
    if ! pfctl -f "$dir/etc/pf.conf"; then
        echo "Failed to load updated pf.conf." 1>&2
        exit 1
    fi
fi

cmp -s "$dir/etc/rc.conf.local" /etc/rc.conf.local
rc_conf_local_changed=$?

cmp -s "$dir/etc/rad.conf" /etc/rad.conf
rad_conf_changed=$?

# Verify the rad configuration before installing it.
if [ $rad_conf_changed -ne 0 ]; then
    if ! rad -f "$dir/etc/rad.conf" -n; then
        echo "Failed to validate the rad config file: $dir/etc/rad.conf" 1>&2
        exit 1
    fi
fi

sshd_conf_changed=0
sshd_config_d_conf_files=$(cd "$dir/etc/ssh/sshd_config.d/" && ls -1 ./*.conf)
if ! cmp -s "$dir/etc/ssh/sshd_config" /etc/ssh/sshd_config; then
    sshd_conf_changed=1
else
    for sshd_config_d_conf_file in $sshd_config_d_conf_files; do
        if ! cmp -s "$dir/etc/ssh/sshd_config.d/$sshd_config_d_conf_file" "/etc/ssh/sshd_config.d/$sshd_config_d_conf_file"; then
            sshd_conf_changed=1
            break
        fi
    done
fi

# Find sshd_config.d files that were removed from this repository, since sshd still includes them while they're installed.
stale_sshd_config_d_conf_files=
for installed_sshd_config_d_conf_file in /etc/ssh/sshd_config.d/*.conf; do
    if [ -f "$installed_sshd_config_d_conf_file" ] && [ ! -f "$dir/etc/ssh/sshd_config.d/${installed_sshd_config_d_conf_file##*/}" ]; then
        stale_sshd_config_d_conf_files="$stale_sshd_config_d_conf_files $installed_sshd_config_d_conf_file"
        sshd_conf_changed=1
    fi
done

if [ $sshd_conf_changed -ne 0 ]; then
    # Combine the sshd_config file with all of the sshd_config.d/*.conf files for validation.
    # The sshd_config will always include the *.conf files from the /etc/ssh/sshd_config.d/ directory.
    tmp_sshd_config=$(mktemp)
    cat "$dir/etc/ssh/sshd_config" "$dir"/etc/ssh/sshd_config.d/*.conf | awk '!/Include \/etc\/ssh\/sshd_config.d\/\*.conf/' - > "$tmp_sshd_config"
    if ! sshd -f "$tmp_sshd_config" -G > /dev/null; then
        echo "Failed to validate the sshd config file: $tmp_sshd_config" 1>&2
        exit 1
    else
        rm -f "$tmp_sshd_config"
    fi
fi

if [ "$dir/etc/snmpd.conf.template" -nt "$dir/etc/snmpd.conf" ]; then
    echo "The file '$dir/etc/snmpd.conf.template' appears to have changed after '$dir/etc/snmpd.conf' was last modified." 1>&2
    echo "Please update '$dir/etc/snmpd.conf' according to the template file." 1>&2
    echo "To ignore this check, run 'touch \"$dir/etc/snmpd.conf\"'." 1>&2
    exit 1
fi

snmpd_conf_changed=0
if ! cmp -s "$dir/etc/snmpd.conf" /etc/snmpd.conf; then
    snmpd_conf_changed=1
fi

# Verify the snmpd configuration before installing it.
if [ $snmpd_conf_changed -ne 0 ]; then
    if ! snmpd -f "$dir/etc/snmpd.conf"; then
        echo "Failed to validate the snmpd config file: $dir/etc/snmpd.conf" 1>&2
        exit 1
    fi
fi

cmp -s "$dir/etc/sysctl.conf" /etc/sysctl.conf
sysctl_conf_changed=$?

unbound_conf_changed=0
if ! cmp -s "$dir/var/unbound/etc/unbound.conf" /var/unbound/etc/unbound.conf; then
    unbound_conf_changed=1
fi

# Verify the unbound configuration before installing it.
if [ $unbound_conf_changed -ne 0 ]; then
    if ! unbound-checkconf "$dir/var/unbound/etc/unbound.conf"; then
        echo "Failed to validate the unbound config file: $dir/var/unbound/etc/unbound.conf" 1>&2
        exit 1
    fi
fi

install -d -g wheel -m 0755 -o root /etc || exit 1
install -d -g wheel -m 0755 -o root /etc/ssh || exit 1
install -d -g wheel -m 0755 -o root /etc/ssh/ssh_config.d || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/ssh/ssh_config" /etc/ssh/ssh_config || exit 1
install -C -g wheel -m 0644 -o root "$dir"/etc/ssh/ssh_config.d/*.conf /etc/ssh/ssh_config.d/ || exit 1
install -d -g wheel -m 0755 -o root /etc/ssh/sshd_config.d || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/ssh/sshd_config" /etc/ssh/sshd_config || exit 1
install -C -g wheel -m 0644 -o root "$dir"/etc/ssh/sshd_config.d/*.conf /etc/ssh/sshd_config.d/ || exit 1
if [ -n "$stale_sshd_config_d_conf_files" ]; then
    rm -f $stale_sshd_config_d_conf_files || exit 1
fi
install -C -g wheel -m 0644 -o root "$dir/etc/defaultdomain" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/dhcp6leased.conf" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/dhcpd.conf" /etc/ || exit 1
install -C -g wheel -m 0600 -o root "$dir/etc/doas.conf" /etc/ || exit 1
install -C -g wheel -m 0640 -o root "$dir"/etc/hostname.* /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/hosts" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/mrouted.conf" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/myname" /etc/ || exit 1
install -C -g wheel -m 0600 -o root "$dir/etc/pf.conf" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/rad.conf" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/rc.conf.local" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/rc.local" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/resolv.conf.tail" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/shells" /etc/ || exit 1
install -C -g _snmpd -m 0640 -o root "$dir/etc/snmpd.conf" /etc/ || exit 1
install -C -g wheel -m 0644 -o root "$dir/etc/sysctl.conf" /etc/ || exit 1

install -d -g wheel -m 0755 -o root /var || exit 1
install -d -g wheel -m 0755 -o root /var/unbound || exit 1
install -d -g wheel -m 0755 -o root /var/unbound/etc || exit 1
install -C -g wheel -m 0644 -o root "$dir"/var/unbound/etc/*.conf /var/unbound/etc/ || exit 1

i=0
for hostname in $hostnames; do
    if [ "${hostname_changed[$i]}" -ne 0 ]; then
        if ! sh /etc/netstart "$hostname"; then
            echo "Failed to reload network interface $hostname." 1>&2
            exit 1
        fi
    fi
    i=$((i+1))
done

if [ $pf_conf_changed -ne 0 ]; then
    if ! pfctl -f /etc/pf.conf; then
        echo "Failed to reload pf with updated /etc/pf.conf file." 1>&2
        exit 1
    fi
fi

if [ $dhcp6leased_conf_changed -ne 0 ]; then
    if ! rcctl restart dhcp6leased; then
        echo "Failed to restart the dhcp6leased service." 1>&2
        exit 1
    fi
fi

if [ $dhcpd_conf_changed -ne 0 ]; then
    if ! rcctl restart dhcpd; then
        echo "Failed to restart the dhcpd service." 1>&2
        exit 1
    fi
fi

if [ $mrouted_conf_changed -ne 0 ]; then
    if ! rcctl restart mrouted; then
        echo "Failed to restart the mrouted service." 1>&2
        exit 1
    fi
fi

if [ $rad_conf_changed -ne 0 ]; then
    if ! rad -f "/etc/rad.conf" -n; then
        echo "Failed to validate the rad config file: /etc/rad.conf" 1>&2
        exit 1
    fi
    if ! rcctl restart rad; then
        echo "Failed to restart the rad service." 1>&2
        exit 1
    fi
fi

if [ $sshd_conf_changed -ne 0 ]; then
    if ! sshd -f "/etc/ssh/sshd_config" -t; then
        echo "Failed to validate the sshd config file: /etc/ssh/sshd_config" 1>&2
        exit 1
    fi
    if ! rcctl restart sshd; then
        echo "Failed to restart the sshd service." 1>&2
        exit 1
    fi
fi

if [ $snmpd_conf_changed -ne 0 ]; then
    if ! snmpd -f /etc/snmpd.conf; then
        echo "Failed to validate the snmpd config file: /etc/snmpd.conf" 1>&2
        exit 1
    fi
    if ! rcctl restart snmpd; then
        echo "Failed to restart the snmpd service." 1>&2
        exit 1
    fi
fi

if [ $unbound_conf_changed -ne 0 ]; then
    if ! unbound-checkconf "/var/unbound/etc/unbound.conf"; then
        echo "Failed to validate the unbound config file: /var/unbound/etc/unbound.conf" 1>&2
        exit 1
    fi
    if ! rcctl restart unbound; then
        echo "Failed to restart the unbound service." 1>&2
        exit 1
    fi
fi

if [ $defaultdomain_changed -ne 0 ] || [ $myname_changed -ne 0 ] || [ $rc_conf_local_changed -ne 0 ] || [ $sysctl_conf_changed -ne 0 ]; then
    echo "The system will reboot now to complete installation." 1>&2
    reboot
fi
