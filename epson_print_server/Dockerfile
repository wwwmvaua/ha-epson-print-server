ARG BUILD_FROM
FROM $BUILD_FROM

# CUPS + Epson ESC/P-R driver + Avahi (mDNS) for discovery by phones.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        cups \
        cups-client \
        cups-filters \
        printer-driver-escpr \
        ghostscript \
        avahi-daemon \
        dbus \
        mosquitto-clients \
        jq \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/avahi/services/*.service

COPY rootfs /

RUN chmod a+x \
        /etc/cont-init.d/*.sh \
        /etc/services.d/*/run \
        /etc/services.d/*/finish \
        /usr/local/bin/*.sh
