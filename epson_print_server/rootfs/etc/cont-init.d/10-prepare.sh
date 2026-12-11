#!/usr/bin/with-contenv bashio
# Prepare runtime folders; configuration itself comes with the image.
set -e

mkdir -p /run/dbus /run/avahi-daemon /run/cups /var/spool/cups/tmp /var/cache/cups
rm -f /run/dbus/pid /run/avahi-daemon/pid /run/cups/cupsd.pid
chown avahi:avahi /run/avahi-daemon 2>/dev/null || true

bashio::log.info "Epson Print Server: printer '$(bashio::config 'printer_name')' (USB), web UI on port 631"
