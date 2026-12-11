#!/usr/bin/with-contenv bashio
# Add (or refresh) the USB Epson printer in CUPS. Safe to run on every start.
# (no "set -u": bashio itself uses unset variables)

NAME="$(bashio::config 'printer_name')"
INFO="$(bashio::config 'printer_info')"
LOCATION="$(bashio::config 'location')"
PAGE="$(bashio::config 'page_size')"

# USB address of the printer (falls back to the model URI if it is switched off now;
# the CUPS usb backend then finds it by make/model when it comes back).
URI="$(lpinfo --include-schemes usb -v 2>/dev/null | awk '$2 ~ /^usb:\/\/EPSON\// {print $2; exit}')"
if [ -z "${URI}" ]; then
    URI="usb://EPSON/L3100%20Series"
    bashio::log.warning "Printer not detected on USB right now, using ${URI}"
fi

# Epson ESC/P-R driver: L3101 is driven as "L3110 Series" (same as before).
PPD=""
for model in "L3110" "L3100" "L3150" "L3160"; do
    PPD="$(lpinfo -m 2>/dev/null | awk -v m="${model}" 'index(tolower($0), tolower(m)) {print $1; exit}')"
    [ -n "${PPD}" ] && break
done
if [ -z "${PPD}" ]; then
    bashio::log.error "Epson ESC/P-R driver for L31xx not found (lpinfo -m)"
    exit 1
fi

bashio::log.info "Printer ${NAME}: ${URI} with ${PPD}"

lpadmin -p "${NAME}" -E \
    -v "${URI}" \
    -m "${PPD}" \
    -D "${INFO}" \
    -L "${LOCATION}" \
    -o printer-is-shared=true \
    -o printer-error-policy=retry-job \
    -o PageSize="${PAGE}" \
    -o media="${PAGE}"

lpadmin -d "${NAME}"
cupsenable "${NAME}"
cupsaccept "${NAME}"

bashio::log.info "Printer ${NAME} is ready and shared"
